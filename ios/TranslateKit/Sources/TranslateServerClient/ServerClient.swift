import CryptoKit
import Foundation
import Synchronization
import TranslateCore

/// What the app needs from Nuan's server (API.md). `ServerClient` is the real one; the pipeline's
/// `LocalNuanService` runs the same stages in process for tests, previews and `-UseFakeProviders`.
public protocol NuanService: Sendable {
    /// This device's id, registering it on first use.
    func deviceId() async throws -> String
    /// Plan, allowance and limits (`GET /v1/me`).
    func status() async throws -> DeviceStatus
    /// The voice catalog plus this device's own voices (`GET /v1/voices`).
    func voices() async throws -> VoiceCatalogResponse
    /// A pre-generated voice sample (WAV) at a path from `ServerVoice.samples`. Never generates one.
    func sample(path: String) async throws -> Data
    /// Creates a job, or returns the existing one with this id (idempotent).
    func createJob(_ request: JobRequest) async throws -> JobView
    /// The job's status, holding the answer up to `wait` seconds while it runs. Throws
    /// `ServerError` with code `not_found` when the server has no job with this id.
    func job(_ id: String, wait: Int) async throws -> JobView
    /// Deletes the stored result.
    func acknowledge(_ id: String) async throws
    /// Decrypts a finished job's result.
    func open(_ job: JobView) throws -> JobResult
}

/// Where the server is (from the build configuration).
public enum ServerConfiguration {
    /// Used when the build sets nothing: works in the Simulator with the server on the same Mac.
    public static let defaultURL = URL(string: "http://localhost:8080")!

    /// `NuanServerURL` from Info.plist (filled from the `NUAN_SERVER_URL` build setting), else the default.
    public static func url(from info: [String: Any]?) -> URL {
        guard let raw = (info?["NuanServerURL"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty, !raw.contains("$("), let url = URL(string: raw), url.scheme == "http" || url.scheme == "https",
            url.host() != nil
        else { return defaultURL }
        return url
    }
}

/// How long the client waits on Nuan's server before it gives up with `ServerError.unreachable`
/// ("Can't reach Nuan's server..."). Someone is usually watching a spinner, so an unreachable server
/// must show within seconds, while a server that is merely busy (a long poll on a slow job, a live
/// turn, an upload on a slow connection) must not be mistaken for an unreachable one.
public struct ServerTimeouts: Sendable, Equatable {
    /// Requests the server answers at once (signing in, status, voices, samples, a job's status
    /// without waiting, acknowledging, and the reachability check): the longest wait for the
    /// connection and the first byte, and for any later pause.
    public var request: TimeInterval
    /// Requests the server may hold (creating a job, a long poll, a live turn, the start of live
    /// speech) keep their own long limits, but once one has waited this long without an answer, and
    /// every `check` seconds after that, the client asks `GET /healthz` on a separate connection.
    /// When that gets no answer within `request`, the held request is given up as unreachable.
    public var check: TimeInterval

    public init(request: TimeInterval, check: TimeInterval) {
        self.request = request
        self.check = check
    }

    /// 10 s for a request the server answers at once (a few milliseconds of work; a slow mobile
    /// connection still sets up and answers in a second or two). A held request on an unreachable
    /// server fails after at most `check + request` = 15 s.
    public static let standard = ServerTimeouts(request: 10, check: 5)
}

/// The real client: signs in with the device keys, creates and polls jobs, opens their results.
/// Requests are retried once after a `401 unauthorized` (expired session) and the device registers
/// again when the server no longer knows it. `timeouts` decides when the server counts as
/// unreachable.
public final class ServerClient: NuanService {
    public let baseURL: URL
    let session: URLSession
    /// For the reachability check only: its own connections, so it never queues behind held requests.
    private let probeSession: URLSession
    public let timeouts: ServerTimeouts
    /// The session settings, for streamed answers that need a session of their own.
    let configuration: URLSessionConfiguration
    let identityStore: any DeviceIdentityStore
    let attestation: any DeviceAttesting
    let clock: @Sendable () -> Date
    private let auth = AuthState()
    private let cachedIdentity = Mutex<DeviceIdentity?>(nil)

    static let log = ClientLog(subsystem: "Nuan", category: "server")

    /// Long polls hold the answer up to this many seconds (the server caps it at 30).
    public static let defaultPollWait = 25

    /// Limits for held requests while the server keeps answering the reachability check (the
    /// check, not these, is what notices an unreachable server).
    static let createLimit: TimeInterval = 180
    static let longPollGrace: TimeInterval = 30
    static let liveTurnLimit: TimeInterval = 75
    static let liveSpeechLimit: TimeInterval = 30

    public init(
        baseURL: URL,
        identity: any DeviceIdentityStore,
        configuration: URLSessionConfiguration = .ephemeral,
        attestation: any DeviceAttesting = NoAttestation(),
        timeouts: ServerTimeouts = .standard,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.baseURL = baseURL
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: configuration)
        probeSession = URLSession(configuration: configuration)
        self.configuration = configuration
        self.timeouts = timeouts
        identityStore = identity
        self.attestation = attestation
        self.clock = clock
    }

    deinit {
        session.invalidateAndCancel()
        probeSession.invalidateAndCancel()
    }

    // MARK: NuanService

    public func deviceId() async throws -> String {
        let identity = try loadIdentity()
        if let id = identity.deviceId { return id }
        return try await register(identity)
    }

    public func status() async throws -> DeviceStatus {
        try decode(DeviceStatus.self, try await authorized("GET", "v1/me").0)
    }

    public func voices() async throws -> VoiceCatalogResponse {
        try decode(VoiceCatalogResponse.self, try await authorized("GET", "v1/voices").0)
    }

    public func sample(path: String) async throws -> Data {
        try await authorized("GET", path, accept: "audio/wav").0
    }

    public func createJob(_ request: JobRequest) async throws -> JobView {
        let body = try WireJSON.encoder().encode(request)
        return try decode(JobView.self, try await authorized("POST", "v1/jobs", body: body, held: Self.createLimit).0)
    }

    public func job(_ id: String, wait: Int) async throws -> JobView {
        let wait = max(0, wait)
        let path = "v1/jobs/\(id.lowercased())"
        guard wait > 0 else { return try decode(JobView.self, try await authorized("GET", path).0) }
        let query = [URLQueryItem(name: "wait", value: String(wait))]
        return try decode(
            JobView.self, try await authorized("GET", path, query: query, held: TimeInterval(wait) + Self.longPollGrace).0)
    }

    public func acknowledge(_ id: String) async throws {
        _ = try await authorized("POST", "v1/jobs/\(id.lowercased())/ack")
    }

    public func open(_ job: JobView) throws -> JobResult {
        guard let sealed = job.result else { throw ServerError.badResponse("no result") }
        let identity = try loadIdentity()
        let plaintext: Data
        do {
            plaintext = try DeviceCrypto.open(sealed, jobId: job.id, with: identity.encryptionKey)
        } catch {
            Self.log.warning("result did not open", code: "hpke")
            throw ServerError.badResponse("result did not open")
        }
        return try decode(JobResult.self, plaintext)
    }

    // MARK: Identity

    private func loadIdentity() throws -> DeviceIdentity {
        if let cached = cachedIdentity.withLock({ $0 }) { return cached }
        let identity = try identityStore.loadOrCreate()
        cachedIdentity.withLock { $0 = identity }
        return identity
    }

    private func remember(deviceId: String) throws {
        try identityStore.setDeviceId(deviceId)
        cachedIdentity.withLock { $0?.deviceId = deviceId }
    }

    @discardableResult
    func register(_ identity: DeviceIdentity) async throws -> String {
        let challenge = try await challenge()
        let message = DeviceCrypto.registrationMessage(
            nonce: challenge.nonce, signingKey: identity.signingPublicKey, encryptionKey: identity.encryptionPublicKey)
        let request = RegisterRequest(
            signingKey: identity.signingPublicKey, encryptionKey: identity.encryptionPublicKey, challengeId: challenge.challengeId,
            signature: try identity.signingKey.signature(for: message).rawRepresentation,
            attestation: await attestation.registrationEvidence(nonce: challenge.nonce))
        let (data, _) = try await send("POST", "v1/devices", body: try WireJSON.encoder().encode(request))
        let response = try decode(RegisterResponse.self, data)
        try remember(deviceId: response.deviceId)
        return response.deviceId
    }

    private func challenge() async throws -> ChallengeResponse {
        try decode(ChallengeResponse.self, try await send("POST", "v1/challenges").0)
    }

    /// Registers when needed, then opens a session. Registers again once when the server does
    /// not know the device (it lost its database).
    fileprivate func signIn() async throws -> (token: String, expiresAt: Date) {
        var identity = try loadIdentity()
        if identity.deviceId == nil { identity.deviceId = try await register(identity) }
        do {
            return try await openSession(identity)
        } catch let e as ServerError where e.code == "unknown_device" {
            identity.deviceId = try await register(identity)
            return try await openSession(identity)
        }
    }

    private func openSession(_ identity: DeviceIdentity) async throws -> (token: String, expiresAt: Date) {
        guard let deviceId = identity.deviceId else { throw ServerError(code: "unknown_device", status: 401) }
        let challenge = try await challenge()
        let message = DeviceCrypto.sessionMessage(nonce: challenge.nonce, deviceId: deviceId)
        let request = SessionRequest(
            deviceId: deviceId, challengeId: challenge.challengeId,
            signature: try identity.signingKey.signature(for: message).rawRepresentation,
            attestation: await attestation.sessionEvidence(nonce: challenge.nonce))
        let response = try decode(SessionResponse.self, try await send("POST", "v1/sessions", body: try WireJSON.encoder().encode(request)).0)
        return (response.token, response.expiresAt)
    }

    // MARK: HTTP

    /// A request with the session token; signs in first when needed and once more after a 401.
    /// The current session token, signing in first when needed.
    func sessionToken() async throws -> String {
        try await auth.token(now: clock()) { try await self.signIn() }
    }

    /// Forgets `token` after the server refused it.
    func invalidateSession(_ token: String) async {
        await auth.invalidate(token)
    }

    /// - Parameter held: nil for a request the server answers at once (`timeouts.request`);
    ///   otherwise the limit for a request the server may hold, watched by `whileReachable`.
    func authorized(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, accept: String = "application/json",
        held: TimeInterval? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard let held else { return try await authorizedOnce(method, path, query: query, body: body, accept: accept, timeout: nil) }
        return try await whileReachable {
            try await self.authorizedOnce(method, path, query: query, body: body, accept: accept, timeout: held)
        }
    }

    private func authorizedOnce(
        _ method: String, _ path: String, query: [URLQueryItem], body: Data?, accept: String, timeout: TimeInterval?
    ) async throws -> (Data, HTTPURLResponse) {
        var lastError: ServerError?
        for _ in 0..<2 {
            let token = try await auth.token(now: clock()) { try await self.signIn() }
            do {
                return try await send(method, path, query: query, body: body, accept: accept, token: token, timeout: timeout)
            } catch let e as ServerError where e.status == 401 && e.code == "unauthorized" {
                await auth.invalidate(token)
                lastError = e
            }
        }
        throw lastError ?? ServerError(code: "unauthorized", status: 401)
    }

    // MARK: Reachability

    /// Runs `operation` (a request the server may hold) while checking every `timeouts.check`
    /// seconds that the server still answers; throws `ServerError.unreachable` and cancels the
    /// operation when it does not.
    func whileReachable<T: Sendable>(_ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let interval = timeouts.check
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                while true {
                    try await Task.sleep(for: .seconds(interval))
                    try await self.checkReachable()
                }
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    /// `GET /healthz`: any HTTP answer means the server is there.
    func checkReachable() async throws {
        guard let url = url("healthz", query: []) else { throw ServerError.badResponse("bad URL") }
        var request = URLRequest(url: url, timeoutInterval: timeouts.request)
        request.httpMethod = "GET"
        do {
            _ = try await probeSession.data(for: request)
        } catch {
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            Self.log.warning("server does not answer", code: (error as? URLError).map { "check_\($0.code.rawValue)" } ?? "check")
            throw ServerError.unreachable("no answer to the reachability check")
        }
    }

    func url(_ path: String, query: [URLQueryItem]) -> URL? {
        guard var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        let base = comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path
        let rest = path.hasPrefix("/") ? String(path.dropFirst()) : path
        comps.path = base + "/" + rest
        comps.queryItems = query.isEmpty ? nil : query
        return comps.url
    }

    /// One request. `timeout` (the idle limit, connecting included) is `timeouts.request` when nil.
    private func send(
        _ method: String, _ path: String, query: [URLQueryItem] = [], body: Data? = nil, accept: String = "application/json",
        token: String? = nil, timeout: TimeInterval? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard let url = url(path, query: query) else { throw ServerError.badResponse("bad URL") }
        var request = URLRequest(url: url, timeoutInterval: timeout ?? timeouts.request)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let e as URLError {
            if e.code == .cancelled || Task.isCancelled { throw CancellationError() }
            Self.log.warning("request failed", code: "urlerror_\(e.code.rawValue)")
            throw ServerError.unreachable("URLError \(e.code.rawValue)")
        } catch {
            if Task.isCancelled { throw CancellationError() }
            throw ServerError.unreachable()
        }
        guard let http = response as? HTTPURLResponse else { throw ServerError.badResponse("not HTTP") }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(from: data, http) }
        return (data, http)
    }

    static func error(from data: Data, _ http: HTTPURLResponse) -> ServerError {
        let retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap { TimeInterval($0.trimmingCharacters(in: .whitespaces)) }
        if let body = try? JSONDecoder().decode(ErrorBody.self, from: data) {
            log.warning("server error", code: "\(http.statusCode)_\(body.error.code)")
            return ServerError(code: body.error.code, message: body.error.message, status: http.statusCode, retryAfter: retryAfter)
        }
        log.warning("server error", code: "\(http.statusCode)")
        let code = http.statusCode == 404 ? "not_found" : (http.statusCode >= 500 ? "internal_error" : "http_\(http.statusCode)")
        return ServerError(code: code, status: http.statusCode, retryAfter: retryAfter)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try WireJSON.decoder().decode(type, from: data)
        } catch {
            Self.log.warning("undecodable answer", code: String(describing: T.self))
            throw ServerError.badResponse("undecodable \(T.self)")
        }
    }
}

/// The session token, shared by concurrent requests; one sign-in at a time.
private actor AuthState {
    private var token: String?
    private var expiresAt: Date?
    private var pending: Task<(token: String, expiresAt: Date), any Error>?

    func token(now: Date, signIn: @escaping @Sendable () async throws -> (token: String, expiresAt: Date)) async throws -> String {
        if let token, let expiresAt, expiresAt.timeIntervalSince(now) > 60 { return token }
        if let pending { return try await pending.value.token }
        let task = Task { try await signIn() }
        pending = task
        defer { pending = nil }
        let fresh = try await task.value
        token = fresh.token
        expiresAt = fresh.expiresAt
        return fresh.token
    }

    func invalidate(_ used: String) {
        if token == used {
            token = nil
            expiresAt = nil
        }
    }
}
