import Foundation
import TranslateCore
import os

/// Supplies the API key for one request (read from the Keychain each time). nil or empty means no key.
public typealias GeminiKeyProvider = @Sendable () async throws -> String?

/// Thin client for the Interactions API (port of `GeminiClient` in server/src/providers/gemini.ts).
///
/// The request body is written to a temp file (audio base64-encoded in chunks) and sent with
/// `upload(for:fromFile:)`, so a 20 MB body is never held in memory. Never logs request bodies,
/// responses or the key, and the key never appears in an error message.
public final class GeminiClient: Sendable {
    public static let interactionsURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions")!
    /// Same limit as the server: 19.5 MB of JSON.
    public static let maxRequestBytes = Int(19.5 * 1024 * 1024)
    public static let defaultRetryDelays: [Duration] = [.milliseconds(1500), .seconds(4)]
    /// A `Retry-After` longer than this is ignored and the normal delay is used.
    public static let maxRetryAfter: Duration = .seconds(12)

    let session: URLSession
    let apiKey: GeminiKeyProvider
    let temporaryDirectory: URL
    let retryDelays: [Duration]
    let sleep: @Sendable (Duration) async throws -> Void

    private static let log = Logger(subsystem: "between.TranslateGemini", category: "client")

    /// - Parameters:
    ///   - configuration: session configuration; defaults to `.ephemeral` (tests inject a stub protocol).
    ///   - apiKey: called once per `interact` call.
    ///   - temporaryDirectory: where request bodies are staged; each file is removed after the call.
    ///   - retryDelays: delay before each retry; one retry per entry.
    ///   - sleep: how delays are waited for (tests record instead of sleeping).
    public init(
        configuration: URLSessionConfiguration = .ephemeral,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        retryDelays: [Duration] = GeminiClient.defaultRetryDelays,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        apiKey: @escaping GeminiKeyProvider
    ) {
        let config = configuration.copy() as! URLSessionConfiguration
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        self.session = URLSession(configuration: config)
        self.apiKey = apiKey
        self.temporaryDirectory = temporaryDirectory
        self.retryDelays = retryDelays
        self.sleep = sleep
    }

    deinit {
        session.finishTasksAndInvalidate()
    }

    /// Sends one interaction (`store: false` is always added) and returns the completed response,
    /// retrying network errors, timeouts, 429, 5xx and `status: "failed"`.
    func interact(_ body: JSONBody, timeout: Duration, label: String) async throws -> InteractionResponse {
        let key = try await resolvedKey()
        let payload: JSONBody
        if case .object(var members) = body {
            members.append(("store", .bool(false)))
            payload = .object(members)
        } else {
            payload = body
        }

        let tooLarge = ProviderError(GeminiMessages.tooLarge)
        if try payload.encodedSize() > Self.maxRequestBytes { throw tooLarge }

        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
        let file = temporaryDirectory.appending(path: "gemini-request-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        try payload.write(to: file)
        if try JSONBody.fileSize(file) > Self.maxRequestBytes { throw tooLarge }

        var request = URLRequest(url: Self.interactionsURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.timeoutInterval = timeout.seconds

        for attempt in 0... {
            do {
                return try await once(request, file: file, timeout: timeout, label: label, key: key)
            } catch let failure as AttemptFailure {
                guard failure.error.retryable, attempt < retryDelays.count else { throw failure.error }
                var delay = retryDelays[attempt]
                if let retryAfter = failure.retryAfter, retryAfter <= Self.maxRetryAfter { delay = retryAfter }
                Self.log.warning(
                    "\(label, privacy: .public): attempt \(attempt + 1) failed (\(failure.logCode, privacy: .public)); retrying in \(delay.seconds, privacy: .public)s"
                )
                try await sleep(delay)
            }
        }
        fatalError("unreachable")
    }

    private func resolvedKey() async throws -> String {
        let key = try await apiKey()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { throw ProviderError(GeminiMessages.missingKey) }
        return key
    }

    private func once(
        _ request: URLRequest, file: URL, timeout: Duration, label: String, key: String
    ) async throws -> InteractionResponse {
        let (raw, response) = try await send(timeout: timeout, label: label) {
            try await self.session.upload(for: request, fromFile: file)
        }
        let status = response.statusCode
        guard (200..<300).contains(status) else {
            throw AttemptFailure.http(status: status, body: raw, response: response, label: label, key: key)
        }
        guard let json = try? JSONDecoder().decode(InteractionResponse.self, from: raw) else {
            // A 200 that isn't JSON: the server's JSON.parse throws a non-ProviderError, which it retries.
            throw AttemptFailure(ProviderError("Model API returned an unreadable response (\(label))", retryable: true), logCode: "unreadable")
        }
        if let s = json.status, s != "completed" {
            let detail = (json.errors ?? []).compactMap { $0.message }.filter { !$0.isEmpty }.joined(separator: "; ")
            let message = "Model returned status \"\(s)\" (\(label))\(detail.isEmpty ? "" : ": \(detail)")"
            throw AttemptFailure(ProviderError(redact(message, key: key), retryable: s == "failed"), logCode: "status \(s)")
        }
        return json
    }

    /// Runs one HTTP exchange with an overall deadline and maps transport errors.
    /// Shared with `GeminiKeyValidator`.
    func send(
        timeout: Duration, label: String,
        _ perform: @escaping @Sendable () async throws -> (Data, URLResponse)
    ) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
                group.addTask { try await perform() }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw URLError(.timedOut)
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            guard let http = response as? HTTPURLResponse else {
                throw AttemptFailure(ProviderError("Network error calling the model (no HTTP response)", retryable: true), logCode: "no-http")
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
            return AttemptFailure(ProviderError("Network error calling the model (\(type(of: error)))", retryable: true), logCode: "error")
        }
        if urlError.code == .timedOut {
            return AttemptFailure(ProviderError("\(label) timed out", retryable: true), logCode: "timeout")
        }
        if urlError.isOffline {
            return AttemptFailure(ProviderError(GeminiMessages.offline, retryable: true), logCode: "offline")
        }
        return AttemptFailure(
            ProviderError("Network error calling the model (\(urlError.code.name))", retryable: true),
            logCode: "URLError \(urlError.code.rawValue)"
        )
    }

    static func http(status: Int, body: Data, response: HTTPURLResponse, label: String, key: String) -> AttemptFailure {
        let envelope = GoogleErrorEnvelope.decode(body)
        if status == 401 || ((status == 400 || status == 403) && envelope?.rejectsKey == true) {
            return AttemptFailure(ProviderError(GeminiMessages.rejectedKey), logCode: "HTTP \(status) key")
        }
        let raw = String(decoding: body, as: UTF8.self)
        var msg = String(raw.utf16.prefix(300)) ?? String(raw.prefix(300))
        if let envelope, let message = envelope.message, !message.isEmpty {
            msg = "\(envelope.status ?? String(status)): \(message)"
        }
        let retryable = status == 429 || status >= 500
        return AttemptFailure(
            ProviderError(redact("Model API error \(status) (\(label)): \(msg)", key: key), retryable: retryable),
            retryAfter: retryable ? retryAfter(response) : nil,
            logCode: "HTTP \(status)"
        )
    }

    /// `Retry-After` as delta-seconds or an HTTP date.
    static func retryAfter(_ response: HTTPURLResponse, now: Date = Date()) -> Duration? {
        guard let value = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
              !value.isEmpty
        else { return nil }
        if let seconds = Double(value), seconds >= 0, seconds.isFinite { return .milliseconds(Int(seconds * 1000)) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let date = formatter.date(from: value) else { return nil }
        return .milliseconds(max(0, Int(date.timeIntervalSince(now) * 1000)))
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

extension URLError.Code {
    /// A readable name for messages, like the server's `err.name`.
    var name: String {
        switch self {
        case .secureConnectionFailed: return "secure connection failed"
        case .badServerResponse: return "bad server response"
        case .cancelled: return "cancelled"
        case .cannotParseResponse: return "cannot parse response"
        default: return "URLError \(rawValue)"
        }
    }
}

extension Duration {
    var seconds: Double {
        let (s, atto) = components
        return Double(s) + Double(atto) / 1e18
    }
}
