import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Supplies the ElevenLabs key for one request (read from the Keychain each time). nil or empty means no key.
public typealias ElevenLabsKeyProvider = @Sendable () async throws -> String?

/// Thin client for `https://api.elevenlabs.io` (header `xi-api-key`). Ephemeral session, no cache or
/// cookies; never logs bodies, responses or the key, and the key never appears in an error message.
public final class ElevenLabsClient: Sendable {
    public static let baseURL = URL(string: "https://api.elevenlabs.io")!
    public static let defaultRetryDelays: [Duration] = [.milliseconds(1500), .seconds(4)]
    /// A `Retry-After` longer than this is ignored and the normal delay is used.
    public static let maxRetryAfter: Duration = .seconds(12)

    let session: URLSession
    /// The session settings, for streaming requests that need a session of their own.
    let configuration: URLSessionConfiguration
    let apiKey: ElevenLabsKeyProvider
    let retryDelays: [Duration]
    let sleep: @Sendable (Duration) async throws -> Void

    static let log = ClientLog(subsystem: "nuan.TranslateElevenLabs", category: "client")

    /// - Parameters:
    ///   - configuration: session configuration; defaults to `.ephemeral` (tests inject a stub protocol).
    ///   - retryDelays: delay before each retry; one retry per entry.
    ///   - sleep: how delays are waited for (tests record instead of sleeping).
    ///   - apiKey: called once per request.
    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        retryDelays: [Duration] = ElevenLabsClient.defaultRetryDelays,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        apiKey: @escaping ElevenLabsKeyProvider
    ) {
        let config = configuration.copy() as! URLSessionConfiguration
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        self.session = URLSession(configuration: config)
        self.configuration = config
        self.apiKey = apiKey
        self.retryDelays = retryDelays
        self.sleep = sleep
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// One API call that must succeed (2xx), retrying network errors, timeouts, 429 and 5xx.
    /// Other answers become a `ProviderError` with user-facing wording (`ElevenLabsMessages`).
    ///
    /// - Parameters:
    ///   - key: use this key instead of the stored one (checking a key before saving it).
    ///   - context: what the call was about, for clearer errors (the model id for speech).
    func request(
        _ method: String, path: String, query: [URLQueryItem] = [], json body: Data? = nil, accept: String = "application/json",
        timeout: Duration, label: String, key explicitKey: String? = nil, context: ErrorContext = ErrorContext(), retry: Bool = true,
        meter: CallMeter? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let key: String
        do {
            key = try await resolvedKey(explicitKey)
        } catch {
            meter?.fail("missing_key")
            throw error
        }
        let request = makeRequest(method, path: path, query: query, json: body, accept: accept, timeout: timeout, key: key)
        let delays = retry ? retryDelays : []
        for attempt in 0... {
            meter?.attempt()
            do {
                let (data, response) = try await send(request, timeout: timeout, label: label)
                guard (200..<300).contains(response.statusCode) else {
                    throw AttemptFailure.http(status: response.statusCode, body: data, response: response, key: key, context: context)
                }
                return (data, response)
            } catch let failure as AttemptFailure {
                meter?.fail(failure.logCode.lowercased().replacingOccurrences(of: " ", with: "_"))
                guard failure.error.retryable, attempt < delays.count else { throw failure.error }
                var delay = delays[attempt]
                if let retryAfter = failure.retryAfter, retryAfter <= Self.maxRetryAfter { delay = retryAfter }
                Self.log.retrying(label: label, attempt: attempt + 1, code: failure.logCode, delaySeconds: delay.seconds)
                try await sleep(delay)
            } catch {
                meter?.fail(error is CancellationError ? "cancelled" : "error")
                throw error
            }
        }
        fatalError("unreachable")
    }

    /// One exchange with no retries and no status mapping (the key check reads statuses itself).
    /// Throws `AttemptFailure` for transport errors.
    func raw(
        _ method: String, path: String, query: [URLQueryItem] = [], json body: Data? = nil, accept: String = "application/json",
        timeout: Duration, label: String, key: String
    ) async throws -> (Data, HTTPURLResponse) {
        let request = makeRequest(method, path: path, query: query, json: body, accept: accept, timeout: timeout, key: key)
        return try await send(request, timeout: timeout, label: label)
    }

    func resolvedKey(_ explicit: String?) async throws -> String {
        let key: String
        if let explicit {
            key = explicit.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            key = try await apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        guard !key.isEmpty else { throw ProviderError(ElevenLabsMessages.missingKey) }
        return key
    }

    func makeRequest(
        _ method: String, path: String, query: [URLQueryItem], json body: Data?, accept: String, timeout: Duration, key: String
    ) -> URLRequest {
        var components = URLComponents(url: Self.baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(key, forHTTPHeaderField: "xi-api-key")
        request.setValue(accept, forHTTPHeaderField: "accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = body
        }
        request.timeoutInterval = timeout.seconds
        return request
    }

    /// Runs one HTTP exchange with an overall deadline and maps transport errors.
    private func send(_ request: URLRequest, timeout: Duration, label: String) async throws -> (Data, HTTPURLResponse) {
        let session = self.session
        do {
            let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
                group.addTask { try await session.data(for: request) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            guard let http = response as? HTTPURLResponse else {
                throw AttemptFailure(ProviderError("Network error calling ElevenLabs (no HTTP response)", retryable: true), logCode: "no-http")
            }
            return (data, http)
        } catch let failure as AttemptFailure {
            throw failure
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw AttemptFailure.transport(error, label: label)
        }
    }
}

/// Extra facts for wording an error.
struct ErrorContext: Sendable {
    var model: String?
    /// The call addressed one voice (text to speech): a 404 means the voice is gone.
    var voiceCall = false
}

/// ElevenLabs error bodies: `{"detail": {"status"|"code": ..., "message": ...}}`, or for validation
/// errors `{"detail": [{"msg": ..., "loc": [...]}]}`, or `{"detail": "text"}`.
struct ElevenLabsErrorBody: Sendable, Equatable {
    var status: String?
    var code: String?
    var message: String?

    /// Lowercased status and code, for matching.
    var tokens: [String] { [status, code].compactMap { $0?.lowercased() } }

    static func decode(_ data: Data) -> ElevenLabsErrorBody? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        switch object["detail"] {
        case let detail as [String: Any]:
            return ElevenLabsErrorBody(
                status: detail["status"] as? String, code: detail["code"] as? String, message: detail["message"] as? String)
        case let list as [[String: Any]]:
            let msgs = list.compactMap { item -> String? in
                guard let msg = item["msg"] as? String else { return nil }
                let loc = (item["loc"] as? [Any])?.compactMap { $0 as? String }.filter { $0 != "body" }.joined(separator: ".")
                return loc.map { $0.isEmpty ? msg : "\($0): \(msg)" } ?? msg
            }
            return ElevenLabsErrorBody(status: "validation_error", message: msgs.joined(separator: "; "))
        case let text as String:
            return ElevenLabsErrorBody(message: text)
        default:
            return nil
        }
    }

    /// The permission named in "... is missing the permission text_to_speech to execute ...".
    var missingPermission: String? {
        guard let message else { return nil }
        let pattern = /missing the permission ([a-z_]+)/
        return (try? pattern.firstMatch(in: message)).map { String($0.output.1) }
    }

    var isMissingPermission: Bool { tokens.contains("missing_permissions") || missingPermission != nil }
    var isInvalidKey: Bool { tokens.contains { $0 == "invalid_api_key" || $0 == "api_key_invalid" } }
    var isOutOfCredits: Bool {
        tokens.contains { $0.contains("quota_exceeded") || $0.contains("insufficient_credits") || $0.contains("credit") }
    }
    var isVoiceNotFound: Bool { tokens.contains { $0.contains("voice_not_found") || $0 == "voice_does_not_exist" } }
    var isModelNotFound: Bool {
        tokens.contains { $0.contains("model_not_found") || $0 == "invalid_model_id" || $0 == "model_does_not_exist" }
    }
    var mentionsLanguage: Bool {
        tokens.contains { $0.contains("language") } || (message ?? "").lowercased().contains("language")
    }
}

/// One failed attempt: the error to surface plus what the retry loop needs.
struct AttemptFailure: Error {
    var error: ProviderError
    var retryAfter: Duration?
    /// Short, content-free description for the log.
    var logCode: String

    init(_ error: ProviderError, retryAfter: Duration? = nil, logCode: String) {
        self.error = error
        self.retryAfter = retryAfter
        self.logCode = logCode
    }

    static func transport(_ error: any Error, label: String) -> AttemptFailure {
        guard let urlError = error as? URLError else {
            return AttemptFailure(ProviderError("Network error calling ElevenLabs (\(type(of: error)))", retryable: true), logCode: "error")
        }
        if urlError.code == .timedOut {
            return AttemptFailure(ProviderError(ElevenLabsMessages.timedOut(label), retryable: true), logCode: "timeout")
        }
        if urlError.isOffline {
            return AttemptFailure(ProviderError(ElevenLabsMessages.offline, retryable: true), logCode: "offline")
        }
        return AttemptFailure(
            ProviderError("Network error calling ElevenLabs (URLError \(urlError.code.rawValue))", retryable: true),
            logCode: "URLError \(urlError.code.rawValue)")
    }

    /// Maps a non-2xx answer to user-facing wording.
    static func http(status: Int, body: Data, response: HTTPURLResponse, key: String, context: ErrorContext) -> AttemptFailure {
        let parsed = ElevenLabsErrorBody.decode(body)
        func fail(_ message: String, retryable: Bool = false) -> AttemptFailure {
            AttemptFailure(
                ProviderError(redact(message, key: key), retryable: retryable),
                retryAfter: retryable ? retryAfter(response) : nil, logCode: "HTTP \(status)")
        }
        if let parsed {
            if parsed.isInvalidKey { return fail(ElevenLabsMessages.rejectedKey) }
            if parsed.isMissingPermission {
                return fail(ElevenLabsMessages.missingPermission(parsed.missingPermission))
            }
            if parsed.isOutOfCredits { return fail(ElevenLabsMessages.outOfCredits) }
            if parsed.isVoiceNotFound { return fail(ElevenLabsMessages.voiceGone) }
            if parsed.isModelNotFound, let model = context.model { return fail(ElevenLabsMessages.unknownModel(model)) }
        }
        switch status {
        case 401: return fail(ElevenLabsMessages.rejectedKey)
        case 402: return fail(ElevenLabsMessages.outOfCredits)
        case 403: return fail(ElevenLabsMessages.missingPermission(nil))
        case 404 where context.voiceCall: return fail(ElevenLabsMessages.voiceGone)
        case 429: return fail(ElevenLabsMessages.busy, retryable: true)
        case 500...: return fail(ElevenLabsMessages.serverError(status), retryable: true)
        default:
            if (status == 400 || status == 422), let model = context.model, parsed?.mentionsLanguage == true {
                return fail(ElevenLabsMessages.unsupportedLanguage(model: model))
            }
            let detail = parsed?.message.map { String($0.prefix(200)) }.flatMap { $0.isEmpty ? nil : $0 }
            return fail("ElevenLabs error \(status)\(detail.map { ": \($0)" } ?? "").")
        }
    }

    /// `Retry-After` in delta-seconds.
    static func retryAfter(_ response: HTTPURLResponse) -> Duration? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
            let seconds = Double(value), seconds >= 0, seconds.isFinite
        else { return nil }
        return .milliseconds(Int(seconds * 1000))
    }
}

/// Removes the key from text that may echo request data (it never should, but error text is shown).
func redact(_ text: String, key: String) -> String {
    key.isEmpty ? text : text.replacingOccurrences(of: key, with: "[key]")
}

extension URLError {
    /// No usable network path, as opposed to a server or TLS failure.
    var isOffline: Bool {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
            .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .callIsActive:
            return true
        default:
            return false
        }
    }
}

extension Duration {
    var seconds: Double {
        let (s, atto) = components
        return Double(s) + Double(atto) / 1e18
    }
}
