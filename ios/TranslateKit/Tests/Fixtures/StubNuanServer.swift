import CryptoKit
import Foundation
import Synchronization
import TranslateCore
import TranslateServerClient

/// Nuan's server API (server/API.md) in process, behind a `URLProtocol`: it checks signatures and
/// tokens like the real one, seals results to the device's key with HPKE, holds long polls, and
/// can be told to refuse, lose or forget things. Each instance answers on its own host, so tests
/// can run in parallel.
public final class StubNuanServer: Sendable {
    /// What a created job does.
    public enum Outcome: Sendable {
        /// Finishes at once with this result (kind "error" makes it `failed`).
        case result(JobResult)
        /// Stays running until `finish(_:)` or `markLost(_:)`.
        case hold
    }

    public struct Job: Sendable {
        public var id: String
        public var device: String
        public var kind: JobKind
        public var status: JobStatus
        public var result: JobResult?
        public var request: JobRequest
    }

    struct Device {
        var signingKey: Data
        var encryptionKey: Data
    }

    struct State {
        var devices: [String: Device] = [:]
        var challenges: [String: Data] = [:]
        var tokens: [String: String] = [:]
        var jobs: [String: Job] = [:]
        var log: [String] = []
        var createBodies: [JobRequest] = []
        var acks: [String] = []
        var refusals: [(route: String, status: Int, code: String)] = []
        var offline = false
        var silent = false
        var outcome: @Sendable (JobRequest) -> Outcome = StubNuanServer.defaultOutcome
        var plan = "standard"
        var extraVoices: [ServerVoice] = []
        var liveTurns: [LiveTurnRequest] = []
        var liveSpeeches: [LiveSpeechRequest] = []
        var liveOutcome: @Sendable (LiveTurnRequest) -> LiveTurnResponse? = StubNuanServer.defaultLiveTurn
        var speechChunks: [Data] = StubNuanServer.defaultSpeechChunks
    }

    let state = Mutex(State())
    public let host: String

    public init() {
        host = "stub-\(UUID().uuidString.lowercased()).test"
        StubServerProtocol.register(self)
    }

    deinit { StubServerProtocol.unregister(host) }

    public var baseURL: URL { URL(string: "http://\(host)")! }

    /// A session configuration whose requests reach this stub.
    public func configuration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubServerProtocol.self]
        return c
    }

    // MARK: Controls

    /// "POST /v1/jobs", "GET /v1/jobs/<id>?wait=25", ... in order.
    public var requestLog: [String] { state.withLock { $0.log } }
    public func requests(_ prefix: String) -> [String] { requestLog.filter { $0.hasPrefix(prefix) } }
    /// Bodies of every `POST /v1/jobs`, repeats included.
    public var createBodies: [JobRequest] { state.withLock { $0.createBodies } }
    public var acknowledged: [String] { state.withLock { $0.acks } }
    public var jobs: [Job] { state.withLock { Array($0.jobs.values) } }
    public var deviceCount: Int { state.withLock { $0.devices.count } }

    public func job(_ id: String) -> Job? { state.withLock { $0.jobs[id.lowercased()] } }

    public func setOutcome(_ outcome: @escaping @Sendable (JobRequest) -> Outcome) {
        state.withLock { $0.outcome = outcome }
    }

    /// The next request to `route` ("POST /v1/jobs", "GET /v1/voices", ...) answers this error.
    public func refuseNext(_ route: String, status: Int, code: String) {
        state.withLock { $0.refusals.append((route, status, code)) }
    }

    /// Every request fails as if there were no connection.
    public var offline: Bool {
        get { state.withLock { $0.offline } }
        set { state.withLock { $0.offline = newValue } }
    }

    /// Every request is taken and never answered (until the client gives up), as when a firewall
    /// accepts connections and drops what follows, or the server hangs.
    public var silent: Bool {
        get { state.withLock { $0.silent } }
        set { state.withLock { $0.silent = newValue } }
    }

    public func setPlan(_ plan: String) { state.withLock { $0.plan = plan } }

    // MARK: Live controls

    /// Voices listed after the default two (Kore, and the granted "Alex").
    public func addVoices(_ voices: [ServerVoice]) { state.withLock { $0.extraVoices += voices } }
    /// Bodies of every `POST /v1/live/turns`.
    public var liveTurns: [LiveTurnRequest] { state.withLock { $0.liveTurns } }
    /// Bodies of every `POST /v1/live/speech` that was accepted.
    public var liveSpeeches: [LiveSpeechRequest] { state.withLock { $0.liveSpeeches } }
    /// How turns are answered; nil answers 502 invalid_output.
    public func setLiveOutcome(_ outcome: @escaping @Sendable (LiveTurnRequest) -> LiveTurnResponse?) {
        state.withLock { $0.liveOutcome = outcome }
    }
    /// The pieces speech arrives in.
    public func setSpeechChunks(_ chunks: [Data]) { state.withLock { $0.speechChunks = chunks } }

    /// The owner's turn: "Let's eat" in Thai; the other person's: "Hungry yet?".
    public static func defaultLiveTurn(_ r: LiveTurnRequest) -> LiveTurnResponse? {
        r.speaker == .owner
            ? LiveTurnResponse(heard: true, transcript: "Let's eat", translation: "ไปกินข้าวกันนะ", sourceLang: r.owner.lang, targetLang: r.other.lang)
            : LiveTurnResponse(heard: true, transcript: "หิวยัง", translation: "Hungry yet?", sourceLang: r.other.lang, targetLang: r.owner.lang)
    }

    /// 0.1 s of PCM in odd-sized pieces.
    public static let defaultSpeechChunks = [Data(repeating: 7, count: 1201), Data(repeating: 8, count: 2399), Data(repeating: 9, count: 1200)]

    /// All session tokens stop working (they expired).
    public func expireSessions() { state.withLock { $0.tokens = [:] } }

    /// The server lost its database: no devices, sessions or jobs.
    public func forgetEverything() {
        state.withLock {
            $0.devices = [:]
            $0.tokens = [:]
            $0.jobs = [:]
        }
    }

    /// A held job finishes now.
    public func finish(_ id: String, with result: JobResult? = nil) {
        state.withLock { s in
            guard var job = s.jobs[id.lowercased()], job.status == .running else { return }
            let r = result ?? Self.defaultResult(job.request)
            job.result = r
            job.status = r.kind == "error" ? .failed : .succeeded
            s.jobs[job.id] = job
        }
    }

    /// The server restarted while the job ran.
    public func markLost(_ id: String) {
        state.withLock { s in
            guard var job = s.jobs[id.lowercased()] else { return }
            job.status = .lost
            job.result = nil
            s.jobs[job.id] = job
        }
    }

    // MARK: Default results

    public static let sampleIntent = Intent(
        sourceLang: "th", transcript: "คิดถึงนะ", tokens: [Intent.Token(surface: "คิดถึง", romanization: "khít-thǔeng", gloss: "miss")],
        gist: "She misses you.", speechActs: [SpeechAct(type: .expressFeeling, content: "misses you", needsReply: false)],
        emotion: Intent.Emotion(primary: "affection", intensity: 2, evidence: "นะ softens"),
        stance: Intent.Stance(register: .casual, directness: .direct, sincerity: .literal), implied: [], culturalNotes: [],
        mustPreserve: [], ambiguities: [], literalTranslation: "Miss na", speakerGender: .female, suggestedTone: .warm,
        confidence: 0.9)

    public static func defaultOutcome(_ request: JobRequest) -> Outcome { .result(defaultResult(request)) }

    public static func defaultResult(_ request: JobRequest) -> JobResult {
        switch request.kind {
        case .understand:
            return JobResult(kind: "understand", intent: sampleIntent)
        case .render:
            let input = request.render
            let tone = (input?.tone ?? .auto).resolved(suggested: input?.intent.suggestedTone)
            let speech = input?.speech
            return JobResult(
                kind: "render",
                render: RenderResult(
                    targetLang: input?.targetLang ?? "th", tone: tone, toneAuto: (input?.tone ?? .auto) == .auto,
                    register: input?.register ?? .casual, text: "คิดถึงเหมือนกัน", textForSpeech: "คิดถึงเหมือนกันนะ",
                    romanization: "khít-thǔeng mǔean-gan", backTranslation: "I miss you too", driftNotes: [], choices: [],
                    alternates: [],
                    voice: speech.map { .init(provider: $0.provider, voiceId: $0.voiceId, label: "\($0.voiceId) · \($0.provider.displayName)") }),
                audio: speech == nil ? nil : AudioResult(mimeType: "audio/wav", seconds: 0.5, data: sampleWAV()))
        }
    }

    /// 0.5 s of a 300 Hz tone, 16-bit mono 24 kHz.
    public static func sampleWAV(seconds: Double = 0.5) -> Data {
        let rate = 24_000
        let frames = Int(seconds * Double(rate))
        var pcm = Data(capacity: frames * 2)
        for i in 0..<frames {
            let v = Int16(clamping: Int(0.4 * 32_767 * sin(2 * Double.pi * 300 * Double(i) / Double(rate))))
            withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
        }
        var out = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8))
        u32(36 + pcm.count)
        out.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        out.append(contentsOf: Array("data".utf8))
        u32(pcm.count)
        out.append(pcm)
        return out
    }

    // MARK: Handling

    struct Reply {
        var status: Int
        var body: Data
        var contentType = "application/json"
        var headers: [String: String] = [:]
        /// Delivered in these pieces instead of `body`.
        var chunks: [Data]?
    }

    static func json<T: Encodable>(_ status: Int, _ value: T) -> Reply {
        Reply(status: status, body: (try? WireJSON.encoder().encode(value)) ?? Data())
    }

    static func error(_ status: Int, _ code: String, _ message: String = "refused") -> Reply {
        Reply(status: status, body: Data(#"{"error":{"code":"\#(code)","message":"\#(message)"}}"#.utf8))
    }

    /// Handles one request; nil means "no connection".
    func handle(_ request: URLRequest, body: Data) async -> Reply? {
        guard let url = request.url else { return Self.error(400, "invalid_request") }
        let method = request.httpMethod ?? "GET"
        let path = url.path()
        let query = url.query().map { "?\($0)" } ?? ""
        let route = "\(method) \(path)"
        let (offline, silent, refusal) = state.withLock { s -> (Bool, Bool, (Int, String)?) in
            s.log.append(route + query)
            if s.offline { return (true, false, nil) }
            if s.silent { return (false, true, nil) }
            let routeKey = path.hasPrefix("/v1/jobs/") && method == "GET" ? "GET /v1/jobs/" : route
            if let i = s.refusals.firstIndex(where: { $0.route == route || $0.route == routeKey }) {
                let r = s.refusals.remove(at: i)
                return (false, false, (r.status, r.code))
            }
            return (false, false, nil)
        }
        if offline { return nil }
        if silent {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            return nil
        }
        if let refusal { return Self.error(refusal.0, refusal.1) }
        if method == "GET", path == "/healthz" { return Reply(status: 200, body: Data("ok".utf8), contentType: "text/plain") }
        let parts = path.split(separator: "/").map(String.init)
        let joined = parts.joined(separator: "/")
        if method == "POST", joined == "v1/challenges" {
            let id = UUID().uuidString
            let nonce = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
            state.withLock { $0.challenges[id] = nonce }
            return Self.json(200, ChallengeResponse(challengeId: id, nonce: nonce, expiresAt: Date().addingTimeInterval(300)))
        }
        if method == "POST", joined == "v1/devices" { return register(body) }
        if method == "POST", joined == "v1/sessions" { return session(body) }
        guard let device = authorize(request) else { return Self.error(401, "unauthorized", "Sign in again.") }
        if method == "GET", joined == "v1/me" {
            let plan = state.withLock { $0.plan }
            return Self.json(
                200,
                DeviceStatus(
                    deviceId: device, plan: plan,
                    allowance: plan == "unlimited"
                        ? nil : .init(limitUSD: 1, spentUSD: 0.25, heldUSD: 0, period: "month", periodStart: Date(timeIntervalSince1970: 1_793_491_200)),
                    limits: .init()))
        }
        if method == "GET", joined == "v1/voices" {
            return Self.json(
                200,
                VoiceCatalogResponse(
                    languages: [.init(code: "en", name: "English", nativeName: "English"), .init(code: "th", name: "Thai", nativeName: "ไทย")],
                    defaultVoice: VoiceChoice(provider: .gemini, voiceId: "Achird"),
                    voices: [
                        ServerVoice(
                            provider: .gemini, voiceId: "Kore", label: "Kore", description: "firm", sound: "female",
                            samples: ["en": "/v1/voices/gemini/Kore/samples/en", "th": "/v1/voices/gemini/Kore/samples/th"]),
                        ServerVoice(provider: .elevenlabs, voiceId: "OwnVoice0000000000001", label: "Alex", granted: true),
                    ] + state.withLock { $0.extraVoices }))
        }
        if method == "GET", parts.count == 6, parts[0] == "v1", parts[1] == "voices", parts[4] == "samples" {
            if parts[3] == "Kore" { return Reply(status: 200, body: Self.sampleWAV(), contentType: "audio/wav") }
            return Self.error(404, "sample_missing", "No sample for this voice and language yet.")
        }
        if method == "POST", joined == "v1/jobs" { return create(body, device: device) }
        if method == "POST", joined == "v1/live/turns" { return liveTurn(body) }
        if method == "POST", joined == "v1/live/speech" { return liveSpeech(body) }
        if method == "GET", parts.count == 3, parts[0] == "v1", parts[1] == "jobs" {
            let wait = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "wait" }?.value
                .flatMap(Int.init) ?? 0
            return await poll(parts[2].lowercased(), device: device, wait: min(wait, 30))
        }
        if method == "POST", parts.count == 4, parts[0] == "v1", parts[1] == "jobs", parts[3] == "ack" {
            return ack(parts[2].lowercased(), device: device)
        }
        return Self.error(404, "not_found", "No such route.")
    }

    private func register(_ body: Data) -> Reply {
        struct Body: Decodable {
            var signingKey: Data
            var encryptionKey: Data
            var challengeId: String
            var signature: Data
        }
        guard let b = try? WireJSON.decoder().decode(Body.self, from: body) else { return Self.error(400, "invalid_request") }
        guard let nonce = state.withLock({ $0.challenges.removeValue(forKey: b.challengeId) }) else {
            return Self.error(401, "challenge_invalid")
        }
        let message = DeviceCrypto.registrationMessage(nonce: nonce, signingKey: b.signingKey, encryptionKey: b.encryptionKey)
        guard let key = try? P256.Signing.PublicKey(x963Representation: b.signingKey),
            let sig = try? P256.Signing.ECDSASignature(rawRepresentation: b.signature), key.isValidSignature(sig, for: message)
        else { return Self.error(401, "signature_invalid") }
        let (id, created) = state.withLock { s -> (String, Bool) in
            if let existing = s.devices.first(where: { $0.value.signingKey == b.signingKey }) { return (existing.key, false) }
            let id = UUID().uuidString
            s.devices[id] = Device(signingKey: b.signingKey, encryptionKey: b.encryptionKey)
            return (id, true)
        }
        struct Out: Encodable {
            var deviceId: String
            var plan: String
        }
        return Self.json(created ? 201 : 200, Out(deviceId: id, plan: "standard"))
    }

    private func session(_ body: Data) -> Reply {
        struct Body: Decodable {
            var deviceId: String
            var challengeId: String
            var signature: Data
        }
        guard let b = try? WireJSON.decoder().decode(Body.self, from: body) else { return Self.error(400, "invalid_request") }
        guard let nonce = state.withLock({ $0.challenges.removeValue(forKey: b.challengeId) }) else {
            return Self.error(401, "challenge_invalid")
        }
        guard let device = state.withLock({ $0.devices[b.deviceId.uppercased()] }) else { return Self.error(401, "unknown_device") }
        let message = DeviceCrypto.sessionMessage(nonce: nonce, deviceId: b.deviceId)
        guard let key = try? P256.Signing.PublicKey(x963Representation: device.signingKey),
            let sig = try? P256.Signing.ECDSASignature(rawRepresentation: b.signature), key.isValidSignature(sig, for: message)
        else { return Self.error(401, "signature_invalid") }
        let token = UUID().uuidString
        state.withLock { $0.tokens[token] = b.deviceId.uppercased() }
        struct Out: Encodable {
            var token: String
            var expiresAt: Date
        }
        return Self.json(200, Out(token: token, expiresAt: Date().addingTimeInterval(3600)))
    }

    private func authorize(_ request: URLRequest) -> String? {
        guard let header = request.value(forHTTPHeaderField: "Authorization"), header.hasPrefix("Bearer ") else { return nil }
        let token = String(header.dropFirst(7))
        return state.withLock { $0.tokens[token] }
    }

    private func create(_ body: Data, device: String) -> Reply {
        guard let request = try? WireJSON.decoder().decode(JobRequest.self, from: body), UUID(uuidString: request.id) != nil else {
            return Self.error(400, "invalid_request")
        }
        let id = request.id.lowercased()
        let (job, created) = state.withLock { s -> (Job, Bool) in
            s.createBodies.append(request)
            if let existing = s.jobs[id], existing.device == device { return (existing, false) }
            var job = Job(id: id, device: device, kind: request.kind, status: .running, request: request)
            if case .result(let r) = s.outcome(request) {
                job.result = r
                job.status = r.kind == "error" ? .failed : .succeeded
            }
            s.jobs[id] = job
            return (job, true)
        }
        return view(job, status: created ? 202 : 200)
    }

    private func liveTurn(_ body: Data) -> Reply {
        guard let request = try? WireJSON.decoder().decode(LiveTurnRequest.self, from: body) else {
            return Self.error(400, "invalid_request")
        }
        let answer = state.withLock { s -> LiveTurnResponse? in
            s.liveTurns.append(request)
            return s.liveOutcome(request)
        }
        guard let answer else { return Self.error(502, "invalid_output", "The translation service could not interpret this turn.") }
        return Self.json(200, answer)
    }

    private func liveSpeech(_ body: Data) -> Reply {
        guard let request = try? WireJSON.decoder().decode(LiveSpeechRequest.self, from: body) else {
            return Self.error(400, "invalid_request")
        }
        let (allowed, chunks) = state.withLock { s -> (Bool, [Data]) in
            let voices = ["OwnVoice0000000000001"] + s.extraVoices.filter { $0.provider == .elevenlabs }.map(\.voiceId)
            let ok = request.voice.provider == .elevenlabs && voices.contains(request.voice.voiceId)
            if ok { s.liveSpeeches.append(request) }
            return (ok, s.speechChunks)
        }
        guard allowed else { return Self.error(403, "voice_not_allowed", "This voice is not available to this device.") }
        return Reply(
            status: 200, body: Data(), contentType: "audio/pcm;rate=24000;channels=1", headers: ["X-Sample-Rate": "24000"],
            chunks: chunks)
    }

    private func poll(_ id: String, device: String, wait: Int) async -> Reply {
        let deadline = Date().addingTimeInterval(TimeInterval(wait))
        while true {
            guard let job = state.withLock({ $0.jobs[id] }), job.device == device else {
                return Self.error(404, "not_found", "No such job.")
            }
            if job.status != .running || Date() >= deadline { return view(job, status: 200) }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    private func ack(_ id: String, device: String) -> Reply {
        let outcome = state.withLock { s -> Int in
            guard var job = s.jobs[id], job.device == device else { return 404 }
            if job.status == .running { return 409 }
            s.acks.append(id)
            if job.status.hasResult {
                job.status = .acknowledged
                job.result = nil
                s.jobs[id] = job
            }
            return 204
        }
        switch outcome {
        case 404: return Self.error(404, "not_found")
        case 409: return Self.error(409, "job_running")
        default: return Reply(status: 204, body: Data())
        }
    }

    private func view(_ job: Job, status: Int) -> Reply {
        var sealed: JobView.SealedResult?
        if job.status.hasResult, let result = job.result,
            let device = state.withLock({ $0.devices[job.device] }),
            let key = try? P256.KeyAgreement.PublicKey(x963Representation: device.encryptionKey),
            let plaintext = try? WireJSON.encoder().encode(result)
        {
            sealed = try? DeviceCrypto.seal(plaintext, to: key, jobId: job.id)
        }
        return Self.json(
            status,
            JobView(
                id: job.id, kind: job.kind, status: job.status, createdAt: Date(timeIntervalSince1970: 1_800_000_000),
                errorCode: job.status == .failed ? job.result?.error?.code : (job.status == .lost ? "server_restarted" : nil),
                result: sealed))
    }
}


/// Routes requests to the `StubNuanServer` registered for their host.
final class StubServerProtocol: URLProtocol, @unchecked Sendable {
    private static let servers = Mutex<[String: StubNuanServer]>([:])

    static func register(_ server: StubNuanServer) { servers.withLock { $0[server.host] = server } }
    static func unregister(_ host: String) { _ = servers.withLock { $0.removeValue(forKey: host) } }

    private var work: Task<Void, Never>?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let host = request.url?.host() else { return false }
        return servers.withLock { $0[host] != nil }
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = self.request
        let body = Self.body(of: request)
        guard let host = request.url?.host(), let server = Self.servers.withLock({ $0[host] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        nonisolated(unsafe) let this = self
        work = Task {
            let reply = await server.handle(request, body: body)
            if Task.isCancelled { return }
            guard let reply else {
                this.client?.urlProtocol(this, didFailWithError: URLError(.notConnectedToInternet))
                return
            }
            var headers = reply.headers
            headers["Content-Type"] = reply.contentType
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            this.client?.urlProtocol(this, didReceive: response, cacheStoragePolicy: .notAllowed)
            if let chunks = reply.chunks {
                for chunk in chunks {
                    if Task.isCancelled { return }
                    this.client?.urlProtocol(this, didLoad: chunk)
                    try? await Task.sleep(for: .milliseconds(1))
                }
            } else {
                this.client?.urlProtocol(this, didLoad: reply.body)
            }
            this.client?.urlProtocolDidFinishLoading(this)
        }
    }

    override func stopLoading() {
        work?.cancel()
    }

    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
