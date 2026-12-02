import Fluent
import FluentPostgresDriver
import FluentSQLiteDriver
import Foundation
import TranslateCore
import TranslateElevenLabs
import TranslateGemini
import Vapor

/// Where the data lives.
public enum DatabaseChoice: Sendable, Equatable {
    case sqliteFile(String)
    case sqliteMemory
    /// A `postgres://` URL.
    case postgres(String)
}

/// Everything `configure` needs. `fromEnvironment()` is the real server; tests build their own.
public struct ServerSetup: Sendable {
    public var config: ServerConfig
    public var catalog: VoiceCatalog
    public var database: DatabaseChoice
    public var dataDirectory: URL
    /// Nil: built from GEMINI_API_KEY and ELEVENLABS_API_KEY.
    public var providers: ProviderSet?
    /// Nil: from `config.attestation`.
    public var integrity: (any DeviceIntegrity)?
    public var clock: @Sendable () -> Date

    public init(
        config: ServerConfig = ServerConfig(), catalog: VoiceCatalog = .builtIn, database: DatabaseChoice,
        dataDirectory: URL, providers: ProviderSet? = nil, integrity: (any DeviceIntegrity)? = nil,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.catalog = catalog
        self.database = database
        self.dataDirectory = dataDirectory
        self.providers = providers
        self.integrity = integrity
        self.clock = clock
    }

    /// Reads `NUAN_CONFIG` (default `config/server.json`), `NUAN_VOICES` (`config/voices.json`),
    /// `NUAN_DATA_DIR` (`data`), and `DATABASE_URL` (Postgres) or `NUAN_SQLITE_PATH`
    /// (`<data>/nuan.sqlite`). Relative paths are from the working directory.
    public static func fromEnvironment() throws -> ServerSetup {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        func path(_ name: String, _ fallback: String) -> URL {
            let value = Environment.get(name).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
            return value.hasPrefix("/") ? URL(fileURLWithPath: value) : cwd.appending(path: value)
        }
        let dataDir = path("NUAN_DATA_DIR", "data")
        let database: DatabaseChoice
        if let url = Environment.get("DATABASE_URL"), !url.isEmpty {
            database = .postgres(url)
        } else {
            database = .sqliteFile(path("NUAN_SQLITE_PATH", dataDir.appending(path: "nuan.sqlite").path).path)
        }
        return ServerSetup(
            config: try ServerConfig.load(path("NUAN_CONFIG", "config/server.json")),
            catalog: try VoiceCatalog.load(path("NUAN_VOICES", "config/voices.json")),
            database: database, dataDirectory: dataDir)
    }
}

/// Sets up the database, the shared context, middleware, routes and commands.
public func configure(_ app: Application, _ setup: ServerSetup) async throws {
    // At trace level Vapor's HTTP server logs request heads, Authorization header included.
    if app.logger.logLevel < .debug { app.logger.logLevel = .debug }
    let log = SafeLog(app.logger)
    let problems = setup.config.problems() + setup.catalog.problems()
    if !problems.isEmpty {
        for _ in problems { log.log(.critical, .configProblem) }
        throw ConfigurationError(problems: problems)
    }

    let integrity: any DeviceIntegrity
    if let given = setup.integrity {
        integrity = given
    } else if setup.config.attestation == "appAttest" {
        throw ConfigurationError(problems: [
            "attestation \"appAttest\" is not implemented yet; use \"development\" until App Attest verification is added"
        ])
    } else {
        integrity = DevelopmentIntegrity()
    }

    switch setup.database {
    case .sqliteFile(let file):
        try FileManager.default.createDirectory(
            at: URL(fileURLWithPath: file).deletingLastPathComponent(), withIntermediateDirectories: true)
        app.databases.use(.sqlite(.file(file), sqlLogLevel: .trace), as: .sqlite)
    case .sqliteMemory:
        app.databases.use(.sqlite(.memory, sqlLogLevel: .trace), as: .sqlite)
    case .postgres(let url):
        app.databases.use(try .postgres(url: url, sqlLogLevel: .trace), as: .psql)
    }
    app.migrations.add(Migrations.all)
    try await app.autoMigrate()

    let providers = setup.providers ?? makeProviders(setup.config, log: log)
    let ctx = NuanContext(
        config: setup.config, catalog: setup.catalog, providers: providers, integrity: integrity, clock: setup.clock,
        samplesDirectory: setup.dataDirectory.appending(path: "samples"), log: log)
    app.nuan = ctx

    JSONCoding.install

    app.middleware = Middlewares()
    app.middleware.use(AccessLogMiddleware(log: log))
    app.middleware.use(APIErrorMiddleware(log: log))
    app.routes.defaultMaxBodySize = "64kb"
    routes(app, ctx)

    app.asyncCommands.use(DevicesCommand(), as: "devices")
    app.asyncCommands.use(SetPlanCommand(), as: "set-plan")
    app.asyncCommands.use(GrantVoiceCommand(), as: "grant-voice")
    app.asyncCommands.use(RevokeVoiceCommand(), as: "revoke-voice")
    app.asyncCommands.use(UsageCommand(), as: "usage")
    app.asyncCommands.use(GenerateSamplesCommand(), as: "generate-samples")

    let serving = isServing(app)
    app.lifecycle.use(ServerLifecycle(serving: serving))
    log.log(serving ? .info : .debug, .startup, [
        .database: .code(databaseName(setup.database)), .attestation: .code(integrity.mode),
        .count: .int(providers.speech.count),
    ])
}

/// ISO 8601 dates and base64 data in JSON, set once per process (the setting is global).
enum JSONCoding {
    static let install: Void = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        ContentConfiguration.global.use(encoder: encoder, for: .json)
        ContentConfiguration.global.use(decoder: decoder, for: .json)
    }()
}

public struct ConfigurationError: Error, CustomStringConvertible {
    public var problems: [String]
    public var description: String { "Configuration problems:\n- " + problems.joined(separator: "\n- ") }
}

func databaseName(_ d: DatabaseChoice) -> String {
    switch d {
    case .sqliteFile: "sqlite-file"
    case .sqliteMemory: "sqlite-memory"
    case .postgres: "postgres"
    }
}

/// True for `serve` (the default command); false for the admin commands.
func isServing(_ app: Application) -> Bool {
    let args = app.environment.arguments.dropFirst()
    guard let first = args.first else { return true }
    return first == "serve" || first.hasPrefix("-")
}

/// The real providers. By default the keys come from the environment (or `server/.env`) and are
/// read per call; ElevenLabs is configured only when its key is set.
public func makeProviders(
    _ config: ServerConfig, log: SafeLog,
    geminiKey: @escaping @Sendable () -> String? = { Environment.get("GEMINI_API_KEY") },
    elevenLabsKey: @escaping @Sendable () -> String? = { Environment.get("ELEVENLABS_API_KEY") }
) -> ProviderSet {
    let models = GeminiModels(reasoning: config.models.reasoning, reasoningSmart: config.models.reasoningSmart, tts: config.models.tts)
    let gemini = GeminiClient(staging: .memory, apiKey: geminiKey)
    var speech: [VoiceProviderID: any SpeechProvider] = [.gemini: GeminiSpeech(client: gemini, models: { models })]
    let liveModels = GeminiModels(reasoning: config.live.model, reasoningSmart: config.live.model, tts: config.models.tts)
    let live = GeminiReasoning(
        client: gemini, models: { liveModels }, timeout: .milliseconds(Int(config.live.timeoutSeconds * 1000)))
    var liveSpeech: (any StreamingSpeechProvider)?
    if let key = elevenLabsKey(), !key.isEmpty {
        let policy: ElevenLabsSpeech.HistoryPolicy =
            switch config.elevenLabsHistory {
            case "zeroRetention": .zeroRetention
            case "keep": .keep
            default: .deleteAfterSynthesis
            }
        let model = config.models.elevenLabs
        let client = ElevenLabsClient(apiKey: elevenLabsKey)
        speech[.elevenlabs] = ElevenLabsSpeech(
            client: client, model: { model }, history: policy, onHistoryCleanup: { logHistoryCleanup($0, log: log) })
        let liveModel = config.live.speechModel
        liveSpeech = ElevenLabsStreamingSpeech(
            client: client, model: { liveModel }, history: policy, onHistoryCleanup: { logHistoryCleanup($0, log: log) })
    }
    return ProviderSet(
        reasoning: GeminiReasoning(client: gemini, models: { models }), speech: speech, live: live, liveSpeech: liveSpeech)
}

/// Logs what happened to an ElevenLabs history item after a generation. Never fails the job. A
/// refused delete (HTTP 401 or 403) almost always means the key lacks the `speech_history_write`
/// permission, so the warning names it.
func logHistoryCleanup(_ outcome: ElevenLabsSpeech.HistoryCleanup, log: SafeLog) {
    switch outcome {
    case .deleted:
        log.log(.debug, .historyCleanup, [.code: .code("deleted")])
    case .noHistoryItemId:
        log.log(.warning, .historyCleanup, [.code: .code("no_history_item_id")])
    case .failed(let code) where code == "http_401" || code == "http_403":
        log.log(.warning, .historyCleanup, [.code: .code("failed_\(code)"), .permission: .code(missingHistoryPermission)])
    case .failed(let code):
        log.log(.warning, .historyCleanup, [.code: .code("failed_\(code)")])
    }
}

/// The ElevenLabs key permission needed to delete generations from the speech history.
let missingHistoryPermission = "missing:speech_history_write"

/// At start (serving only): marks jobs of a previous process lost and starts the sweeper. At
/// shutdown: stops the sweeper and the running jobs.
final class ServerLifecycle: LifecycleHandler, @unchecked Sendable {
    let serving: Bool
    private var sweeper: Task<Void, Never>?

    init(serving: Bool) { self.serving = serving }

    func didBootAsync(_ app: Application) async throws {
        guard serving else { return }
        let ctx = app.nuan
        let db = app.db
        try await JobService.markInterruptedJobsLost(on: db, now: ctx.clock(), log: ctx.log)
        let interval = ctx.config.sweepIntervalSeconds
        sweeper = Task {
            while !Task.isCancelled {
                _ = try? await JobService.sweep(on: db, now: ctx.clock(), log: ctx.log)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    func shutdownAsync(_ app: Application) async {
        sweeper?.cancel()
        await app.nuan.runner.shutdown()
    }
}

func routes(_ app: Application, _ ctx: NuanContext) {
    app.get("healthz") { _ in "ok" }
    let v1 = app.grouped("v1")
    v1.post("challenges") { try await AuthController.challenge($0) }
    v1.post("devices") { try await AuthController.register($0) }
    v1.post("sessions") { try await AuthController.session($0) }

    let authed = v1.grouped(DeviceAuthMiddleware())
    authed.get("me") { try await MeController.me($0) }
    authed.get("voices") { try await VoiceService.list($0) }
    authed.get("voices", ":provider", ":voice", "samples", ":lang") { try await VoiceService.sample($0) }
    authed.on(.POST, "jobs", body: .collect(maxSize: ByteCount(value: ctx.config.limits.maxJobRequestBytes))) {
        try await JobService.create($0)
    }
    authed.get("jobs", ":id") { try await JobService.get($0) }
    authed.on(.POST, "live", "turns", body: .collect(maxSize: ByteCount(value: ctx.config.live.maxRequestBytes))) {
        try await LiveService.turn($0)
    }
    authed.post("live", "speech") { try await LiveService.speech($0) }
    authed.post("jobs", ":id", "ack") { try await JobService.ack($0) }
}

struct MeResponse: Content {
    struct Limits: Content {
        var maxConcurrentJobs: Int
        var maxAudioSeconds: Double
        var maxTextCharacters: Int
        var maxHistoryEntries: Int
        var maxJobRequestBytes: Int
        var longPollMaxSeconds: Int
        var resultTTLHours: Double
    }

    var deviceId: UUID
    var plan: String
    /// Nil for `unlimited`.
    var allowance: AllowanceStatus?
    var limits: Limits
}

enum MeController {
    static func me(_ req: Request) async throws -> MeResponse {
        let ctx = req.nuan
        let device = try req.device
        let l = ctx.config.limits
        return MeResponse(
            deviceId: try device.requireID(), plan: device.plan,
            allowance: try await Allowance.status(device, config: ctx.config, on: req.db, now: ctx.clock()),
            limits: .init(
                maxConcurrentJobs: l.maxConcurrentJobsPerDevice, maxAudioSeconds: l.maxAudioSeconds,
                maxTextCharacters: l.maxTextCharacters, maxHistoryEntries: l.maxHistoryEntries,
                maxJobRequestBytes: l.maxJobRequestBytes, longPollMaxSeconds: l.longPollMaxSeconds,
                resultTTLHours: ctx.config.resultTTLHours))
    }
}
