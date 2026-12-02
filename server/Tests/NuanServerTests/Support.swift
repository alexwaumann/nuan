import Crypto
import Fluent
import Foundation
import Logging
import Synchronization
import Testing
import TranslateCore
import Vapor
import VaporTesting

@testable import NuanServer

// MARK: - Log capture

/// Every log line of the test process (all apps), so tests can check that no content was logged.
final class LogStore: Sendable {
    static let shared = LogStore()
    private let lines = Mutex<[String]>([])

    func append(_ line: String) { lines.withLock { $0.append(line) } }
    var all: [String] { lines.withLock { $0 } }

    /// Installs the capturing handler once, at trace level (SQL statements included).
    static let bootstrap: Void = {
        LoggingSystem.bootstrap { label in CapturingLogHandler(label: label) }
    }()
}

struct CapturingLogHandler: LogHandler {
    let label: String
    var logLevel: Logger.Level = .trace
    var metadata: Logger.Metadata = [:]

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        var all = metadata
        for (k, v) in event.metadata ?? [:] { all[k] = v }
        LogStore.shared.append("\(label) \(event.level) \(event.message) \(all)")
    }
}

// MARK: - Clock

final class TestClock: Sendable {
    private let now = Mutex(Date(timeIntervalSince1970: 1_790_000_000))  // 2026-09-21
    var date: Date { now.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { now.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

// MARK: - Providers

/// Answers by label, reports usage like the real Gemini provider, and can hold calls until
/// released (cancellably).
final class StubReasoning: ReasoningProvider {
    let id = "gemini"
    private struct State {
        var answers: [String: [String]] = [:]
        var calls: [StructuredRequest] = []
        var holding = false
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
    }

    private let state = Mutex(State())

    init(_ answers: [String: [String]] = StubReasoning.defaults) {
        state.withLock { $0.answers = answers }
    }

    static let defaults: [String: [String]] = [
        "understand": [Samples.intentJSON], "render": [Samples.renderJSON],
        "back-translation": [#"{"backTranslation":"MARKER-BACK is what it says"}"#], "drift-check": [#"{"driftNotes":[]}"#],
        "live-turn": [Samples.liveTurnJSON],
    ]

    var calls: [StructuredRequest] { state.withLock { $0.calls } }
    var waiting: Int { state.withLock { $0.waiters.count } }

    func hold() { state.withLock { $0.holding = true } }

    func release() {
        let w = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            s.holding = false
            defer { s.waiters = [:] }
            return Array(s.waiters.values)
        }
        for c in w { c.resume() }
    }

    func generateJSON(_ request: StructuredRequest) async throws -> Data {
        let answer = state.withLock { s -> String? in
            s.calls.append(request)
            guard var list = s.answers[request.label], let first = list.first else { return nil }
            if list.count > 1 { list.removeFirst(); s.answers[request.label] = list }
            return first
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let wait = state.withLock { s -> Bool in
                    guard s.holding, !Task.isCancelled else { return false }
                    s.waiters[id] = c
                    return true
                }
                if !wait { c.resume() }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
        ProviderUsage.record(
            ProviderCallUsage(
                provider: "gemini", label: request.label, model: request.smart ? "gemini-4-neon" : "gemini-4-hydrogen",
                thinkingLevel: request.effort?.rawValue, inputTextTokens: 1000, inputAudioTokens: request.audio == nil ? 0 : 500,
                outputTextTokens: 200, thoughtTokens: 100, totalTokens: 1800, milliseconds: 5, attempts: 1,
                outcome: answer == nil || answer == "FAIL" ? .failure : .success,
                errorCode: answer == nil || answer == "FAIL" ? "http_500" : nil, startedAt: Date(timeIntervalSince1970: 1_790_000_000)))
        guard let answer, answer != "FAIL" else { throw ProviderError("Model API error 500 (\(request.label)): boom", retryable: true) }
        return Data(answer.utf8)
    }
}

final class StubSpeech: SpeechProvider {
    let id: String
    private let seen = Mutex<[SpeechRequest]>([])

    init(id: String) { self.id = id }

    var calls: [SpeechRequest] { seen.withLock { $0 } }

    func synthesize(_ request: SpeechRequest) async throws -> Data {
        seen.withLock { $0.append(request) }
        ProviderUsage.record(
            ProviderCallUsage(
                provider: id == "elevenlabs" ? "elevenlabs" : "gemini", label: "speech",
                model: id == "elevenlabs" ? "eleven_v4" : "gemini-3.8-flash-tts", inputTextTokens: id == "elevenlabs" ? 0 : 50,
                outputAudioTokens: id == "elevenlabs" ? 0 : 25, audioSeconds: 1,
                characters: id == "elevenlabs" ? 500 : nil, milliseconds: 3, attempts: 1, outcome: .success,
                startedAt: Date(timeIntervalSince1970: 1_790_000_000)))
        return Samples.wav(seconds: 1, marker: nil)
    }
}

/// Streams a few PCM chunks and reports usage the way `ElevenLabsStreamingSpeech` does (to the
/// recorder bound when `stream` is called, once the stream ends).
final class StubStreamingSpeech: StreamingSpeechProvider {
    let id = "elevenlabs"
    private let seen = Mutex<[SpeechRequest]>([])
    /// Thrown by `stream` instead of answering.
    let failure = Mutex<(any Error)?>(nil)
    static let chunks = [Data(repeating: 1, count: 4800), Data(repeating: 2, count: 4800), Data(repeating: 3, count: 2400)]

    var calls: [SpeechRequest] { seen.withLock { $0 } }

    func stream(_ request: SpeechRequest) async throws -> SpeechStream {
        seen.withLock { $0.append(request) }
        if let error = failure.withLock({ $0 }) { throw error }
        let recorder = ProviderUsage.recorder
        let characters = request.text.unicodeScalars.count
        let (stream, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        Task {
            for c in Self.chunks {
                continuation.yield(c)
                try? await Task.sleep(for: .milliseconds(2))
            }
            recorder?.record(
                ProviderCallUsage(
                    provider: "elevenlabs", label: "speech", model: "eleven_v4_turbo", audioSeconds: 0.25, characters: characters,
                    milliseconds: 4, attempts: 1, outcome: .success, startedAt: Date(timeIntervalSince1970: 1_790_000_000)))
            continuation.finish()
        }
        return SpeechStream(sampleRate: 24_000, chunks: stream)
    }
}

// MARK: - Samples

enum Samples {
    static let intent = Intent(
        sourceLang: "th", transcript: "MARKER-TRANSCRIPT คิดถึงนะ",
        tokens: [Intent.Token(surface: "คิดถึง", romanization: "khít-thǔeng", gloss: "miss")],
        gist: "MARKER-GIST they miss you.",
        speechActs: [SpeechAct(type: .expressFeeling, content: "misses you", needsReply: false)],
        emotion: Intent.Emotion(primary: "affection", intensity: 2, evidence: "นะ"),
        stance: Intent.Stance(register: .casual, directness: .direct, sincerity: .literal),
        implied: [], culturalNotes: [], mustPreserve: [], ambiguities: [], literalTranslation: "Miss na",
        speakerGender: .female, suggestedTone: .warm, confidence: 0.9)

    static var intentJSON: String { String(decoding: try! JSONValue(encoding: intent).data(), as: UTF8.self) }

    static let renderJSON =
        #"{"text":"MARKER-RENDER วันนี้สนุกมาก","textForSpeech":"วันนี้สนุกมาก","romanization":"wan-níi","choices":["c"],"alternates":[]}"#

    static let liveTurnJSON = #"{"transcript":"MARKER-TRANSCRIPT ไปกินข้าวกัน","translation":"MARKER-TRANSLATION Let's go eat"}"#

    static func liveTurn(
        speaker: LiveSpeaker = .other, seconds: Double = 2, context: [LiveContextTurn]? = nil, register: Register = .casual
    ) -> LiveTurnRequest {
        LiveTurnRequest(
            speaker: speaker, owner: owner,
            other: LivePerson(
                name: "MARKER-CONTACT Fah", lang: "th", gender: .female, relativeAge: .peer, relationship: "girlfriend",
                origin: "Chiang Mai", notes: "MARKER-NOTES likes cats"),
            register: register, audio: AudioUpload(mimeType: "audio/wav", data: wav(seconds: seconds, marker: "MARKER-AUDIO-BYTES")),
            context: context ?? [LiveContextTurn(speaker: .owner, transcript: "MARKER-HISTORY hi", translation: "สวัสดี")])
    }

    static let owner = OwnerProfile(lang: "en", gender: .male)
    static let contact = ContactProfile(
        name: "MARKER-CONTACT Ploy", lang: "th", gender: .female, relativeAge: .peer, relationship: "friend",
        origin: "Chiang Mai", notes: "MARKER-NOTES likes cats")

    static func understand(_ id: UUID = UUID(), text: String? = "MARKER-INPUT สวัสดี", audio: AudioUpload? = nil) -> CreateJobRequest {
        CreateJobRequest(
            id: id.uuidString, kind: .understand,
            understand: UnderstandJobInput(
                direction: .understand, owner: owner, sourceLang: "th", targetLang: "en", text: text, audio: audio,
                contact: contact, history: [HistoryEntry(direction: .reply, said: "MARKER-HISTORY hi", sent: "สวัสดี", gist: "hello")]))
    }

    static func render(_ id: UUID = UUID(), speech: VoiceChoice? = nil, intent: Intent = intent) -> CreateJobRequest {
        CreateJobRequest(
            id: id.uuidString, kind: .render,
            render: RenderJobInput(
                direction: .reply, owner: owner, targetLang: "th", intent: intent, contact: contact, tone: .auto,
                register: .casual, speech: speech))
    }

    /// A 16-bit mono 24 kHz WAV; `marker` is written into the samples.
    static func wav(seconds: Double, marker: String?) -> Data {
        var pcm = Data(count: Int(seconds * 48_000))
        if let marker { pcm.replaceSubrange(0..<marker.utf8.count, with: Data(marker.utf8)) }
        var out = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { out.append(contentsOf: $0) } }
        out.append(contentsOf: Array("RIFF".utf8)); u32(36 + pcm.count)
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8)); u32(16); u16(1); u16(1); u32(24_000); u32(48_000); u16(2); u16(16)
        out.append(contentsOf: Array("data".utf8)); u32(pcm.count)
        out.append(pcm)
        return out
    }
}

// MARK: - Device

/// A phone: its two key pairs and, once signed in, a session token.
struct TestDevice {
    var signing = P256.Signing.PrivateKey()
    var encryption = P256.KeyAgreement.PrivateKey()
    var id: UUID?
    var token: String?

    init() {}

    init(signing: P256.Signing.PrivateKey, encryption: P256.KeyAgreement.PrivateKey) {
        self.signing = signing
        self.encryption = encryption
    }

    var headers: HTTPHeaders {
        var h = HTTPHeaders()
        if let token { h.bearerAuthorization = BearerAuthorization(token: token) }
        h.contentType = .json
        return h
    }

    func open(_ view: JobView) throws -> ResultEnvelope {
        let sealed = try #require(view.result)
        let plaintext = try DeviceCrypto.open(
            encapsulatedKey: sealed.encapsulatedKey, ciphertext: sealed.ciphertext, with: encryption, clientJobID: view.id)
        return try JSONDecoder().decode(ResultEnvelope.self, from: plaintext)
    }
}

// MARK: - Server

final class TestServer: Sendable {
    let app: Application
    let clock: TestClock
    let reasoning: StubReasoning
    let gemini = StubSpeech(id: "gemini")
    let elevenLabs = StubSpeech(id: "elevenlabs")
    let liveSpeech = StubStreamingSpeech()
    let dataDirectory: URL
    /// In memory, or through a real HTTP server on a free port.
    let method: Application.Method

    var ctx: NuanContext { app.nuan }

    private init(app: Application, clock: TestClock, reasoning: StubReasoning, dataDirectory: URL, method: Application.Method) {
        self.app = app
        self.clock = clock
        self.reasoning = reasoning
        self.dataDirectory = dataDirectory
        self.method = method
    }

    /// A configured app on an in-memory database (or `sqliteFile`), with stub providers.
    static func make(
        config: ServerConfig = ServerConfig(), catalog: VoiceCatalog = TestServer.catalog, sqliteFile: String? = nil,
        reasoning: StubReasoning = StubReasoning(), clock: TestClock = TestClock(), dataDirectory: URL? = nil,
        method: Application.Method = .inMemory, withLiveSpeech: Bool = true
    ) async throws -> TestServer {
        LogStore.bootstrap
        let dir = dataDirectory ?? FileManager.default.temporaryDirectory.appending(path: "nuan-server-tests-\(UUID().uuidString)")
        let app = try await Application.make(.testing)
        let server = TestServer(app: app, clock: clock, reasoning: reasoning, dataDirectory: dir, method: method)
        do {
            try await configure(
                app,
                ServerSetup(
                    config: config, catalog: catalog, database: sqliteFile.map(DatabaseChoice.sqliteFile) ?? .sqliteMemory,
                    dataDirectory: dir,
                    providers: ProviderSet(
                        reasoning: reasoning, speech: [.gemini: server.gemini, .elevenlabs: server.elevenLabs],
                        liveSpeech: withLiveSpeech ? server.liveSpeech : nil),
                    clock: { clock.date }))
            // As `execute()` does: runs the async lifecycle handlers (marks lost jobs, starts the sweeper).
            try await app.asyncBoot()
        } catch {
            try? await app.asyncShutdown()
            throw error
        }
        return server
    }

    /// Wraps an app configured elsewhere (the live smoke test) to use the HTTP helpers.
    static func adopt(_ app: Application, method: Application.Method = .inMemory) -> TestServer {
        TestServer(app: app, clock: TestClock(), reasoning: StubReasoning(), dataDirectory: app.nuan.samplesDirectory, method: method)
    }

    static let catalog = VoiceCatalog(
        defaultVoice: .init(provider: .gemini, id: "Kore"),
        voices: [
            CatalogVoice(provider: .gemini, id: "Kore", label: "Kore", description: "firm", sound: "female"),
            CatalogVoice(provider: .elevenlabs, id: "CwhRBWXzGAHq8TQ4Fs17", label: "Roger", sound: "male"),
        ])

    func shutdown() async throws {
        try await app.asyncShutdown()
    }

    /// Runs `body` with a server and always shuts it down.
    static func with<T>(
        config: ServerConfig = ServerConfig(), sqliteFile: String? = nil, reasoning: StubReasoning = StubReasoning(),
        method: Application.Method = .inMemory, withLiveSpeech: Bool = true, _ body: (TestServer) async throws -> T
    ) async throws -> T {
        let server = try await make(
            config: config, sqliteFile: sqliteFile, reasoning: reasoning, method: method, withLiveSpeech: withLiveSpeech)
        do {
            let result = try await body(server)
            await server.ctx.runner.drain()
            try await server.shutdown()
            return result
        } catch {
            server.reasoning.release()
            await server.ctx.runner.drain()
            try? await server.shutdown()
            throw error
        }
    }

    // MARK: HTTP

    func send(
        _ method: HTTPMethod, _ path: String, headers: HTTPHeaders = ["content-type": "application/json"], json: (any Encodable)? = nil
    ) async throws -> TestingHTTPResponse {
        var body: ByteBuffer?
        if let json {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            body = ByteBuffer(data: try encoder.encode(json))
        }
        return try await app.testing(method: self.method).sendRequest(method, "/", headers: headers, body: body) { req in
            req.url = URI(string: path)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, _ res: TestingHTTPResponse) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: Data(buffer: res.body))
    }

    func errorCode(_ res: TestingHTTPResponse) -> String? {
        (try? decode(ErrorBody.self, res))?.error.code
    }

    // MARK: Device flow

    func challenge() async throws -> ChallengeResponse {
        let res = try await send(.POST, "/v1/challenges")
        #expect(res.status == .ok)
        return try decode(ChallengeResponse.self, res)
    }

    /// Registers and opens a session.
    func signIn(_ device: TestDevice = TestDevice()) async throws -> TestDevice {
        var d = device
        let c = try await challenge()
        let signingKey = d.signing.publicKey.x963Representation
        let encryptionKey = d.encryption.publicKey.x963Representation
        let message = DeviceCrypto.registrationMessage(nonce: c.nonce, signingKey: signingKey, encryptionKey: encryptionKey)
        let reg = try await send(
            .POST, "/v1/devices",
            json: RegisterRequest(
                signingKey: signingKey, encryptionKey: encryptionKey, challengeId: c.challengeId,
                signature: try d.signing.signature(for: message).rawRepresentation, attestation: nil))
        #expect(reg.status == .created || reg.status == .ok)
        d.id = try decode(RegisterResponse.self, reg).deviceId
        d.token = try await session(d)
        return d
    }

    func session(_ d: TestDevice) async throws -> String {
        let c = try await challenge()
        let id = try #require(d.id)
        let res = try await send(
            .POST, "/v1/sessions",
            json: SessionRequest(
                deviceId: id, challengeId: c.challengeId,
                signature: try d.signing.signature(for: DeviceCrypto.sessionMessage(nonce: c.nonce, deviceID: id)).derRepresentation,
                attestation: nil))
        #expect(res.status == .ok)
        return try decode(SessionResponse.self, res).token
    }

    func create(_ d: TestDevice, _ job: CreateJobRequest) async throws -> TestingHTTPResponse {
        try await send(.POST, "/v1/jobs", headers: d.headers, json: job)
    }

    func poll(_ d: TestDevice, _ id: String, wait: Int = 10) async throws -> JobView {
        let res = try await send(.GET, "/v1/jobs/\(id)?wait=\(wait)", headers: d.headers)
        #expect(res.status == .ok)
        return try decode(JobView.self, res)
    }

    /// Creates a job and long-polls until it is no longer running.
    func run(_ d: TestDevice, _ job: CreateJobRequest) async throws -> JobView {
        let res = try await create(d, job)
        #expect(res.status == .accepted, "\(res.body.string)")
        var view = try await poll(d, job.id)
        for _ in 0..<20 where view.status == .running { view = try await poll(d, job.id) }
        return view
    }

    func setPlan(_ d: TestDevice, _ plan: Plan) async throws {
        let device = try #require(try await DeviceRecord.find(d.id, on: app.db))
        device.plan = plan.rawValue
        try await device.save(on: app.db)
    }
}
