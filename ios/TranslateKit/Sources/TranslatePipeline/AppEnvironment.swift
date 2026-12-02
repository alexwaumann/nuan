import Foundation
import TranslateCore
import TranslateServerClient
import TranslateStages
import TranslateStore

/// Which process builds the environment; decides the lease owner id and offline behavior.
public enum ProcessRole: Sendable, Equatable {
    /// The app: owner "app"; when the server can't be reached the message fails (the user taps
    /// Try again, which attaches to the same server job, and `Pipeline.recover()` tries it again on
    /// the next activation).
    case app
    /// The share extension: owner "ext:<uuid>"; when the server can't be reached the message stays
    /// resumable so the app finishes it later.
    case shareExtension

    /// A fresh owner id for this process.
    public func makeOwner() -> String {
        switch self {
        case .app: "app"
        case .shareExtension: "ext:\(UUID().uuidString.lowercased())"
        }
    }

    var defaultOptions: PipelineOptions {
        PipelineOptions(deferWhenOffline: self == .shareExtension)
    }
}

/// The object graph shared by the app and the share extension: paths (prepared), database, media
/// store, Nuan's server (or its in-process stand-in) and the pipeline with its job runner.
///
/// There are no API keys on the phone: understanding, writing and speech run on Nuan's server,
/// which the phone signs in to with its device keys.
public struct AppEnvironment: Sendable {
    public let role: ProcessRole
    public let paths: AppPaths
    public let database: AppDatabase
    public let media: MediaStore
    /// Nuan's server, or `LocalNuanService` in fake mode.
    public let service: any NuanService
    /// Live conversations: the server client, or `FakeLive` in fake mode.
    public let live: any LiveInterpreting
    public let pipeline: Pipeline
    /// True for `fake(...)` (no network at all).
    public let usesFakeProviders: Bool

    public var runner: JobRunner { pipeline.runner }
    /// "app" or "ext:<uuid>".
    public var owner: String { pipeline.owner }

    public init(
        role: ProcessRole,
        paths: AppPaths,
        database: AppDatabase,
        service: any NuanService,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        clock: @escaping @Sendable () -> Date = { Date() },
        usesFakeProviders: Bool = false,
        live: (any LiveInterpreting)? = nil
    ) {
        self.role = role
        self.live = live ?? (service as? any LiveInterpreting) ?? FakeLive()
        self.paths = paths
        self.database = database
        self.media = MediaStore(paths: paths, db: database)
        self.service = service
        self.usesFakeProviders = usesFakeProviders
        self.pipeline = Pipeline(
            database: database, paths: paths, media: media, service: service, owner: owner ?? role.makeOwner(), clock: clock,
            options: options ?? role.defaultOptions, background: background)
    }

    // MARK: Factories

    /// The production graph: App Group container, the shared database (Darwin pings on), the
    /// device keys in the shared Keychain group, and Nuan's server at `serverURL`.
    ///
    /// - Parameters:
    ///   - appGroup: "group.$(BUNDLE_PREFIX).nuan".
    ///   - keychainAccessGroup: "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).nuan.shared".
    ///   - serverURL: from the build configuration (`ServerConfiguration`).
    public static func production(
        appGroup: String,
        keychainAccessGroup: String?,
        serverURL: URL,
        role: ProcessRole,
        background: any BackgroundActivity = NoBackgroundActivity()
    ) throws -> AppEnvironment {
        try hosted(
            paths: AppPaths.appGroup(appGroup), darwinName: AppDatabase.darwinName(forGroup: appGroup),
            serverURL: serverURL, identity: KeychainDeviceIdentityStore(accessGroup: keychainAccessGroup), role: role,
            background: background)
    }

    /// The real server client on any container (production uses the App Group one; tests pass a
    /// temporary container, an in-memory identity and a stubbed session configuration).
    public static func hosted(
        paths: AppPaths,
        darwinName: String?,
        serverURL: URL,
        identity: any DeviceIdentityStore,
        role: ProcessRole,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        sessionConfiguration: URLSessionConfiguration = .ephemeral,
        serverTimeouts: ServerTimeouts = .standard,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppEnvironment {
        try paths.prepare()
        let database = try AppDatabase.open(paths: paths, darwinName: darwinName)
        let client = ServerClient(
            baseURL: serverURL, identity: identity, configuration: sessionConfiguration, timeouts: serverTimeouts, clock: clock)
        return AppEnvironment(
            role: role, paths: paths, database: database, service: client, owner: owner, options: options,
            background: background, clock: clock)
    }

    /// Fake providers behind an in-process server (`LocalNuanService`): tests, previews and the
    /// app's `-UseFakeProviders` UI-test mode. Files go to `paths` (a fresh temporary container by
    /// default); the database is a file there unless `inMemoryDatabase`.
    public static func fake(
        paths: AppPaths = .temporary(),
        inMemoryDatabase: Bool = false,
        database: AppDatabase? = nil,
        reasoning: FakeReasoning = FakeReasoning(),
        speech: FakeSpeech = FakeSpeech(),
        elevenLabsSpeech: FakeSpeech = FakeSpeech(),
        service: LocalNuanService? = nil,
        role: ProcessRole = .app,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppEnvironment {
        try paths.prepare()
        let database = try database ?? (inMemoryDatabase ? AppDatabase.inMemory() : AppDatabase.open(paths: paths, darwinName: nil))
        let options = options ?? role.defaultOptions
        let service =
            service
            ?? LocalNuanService(
                reasoning: reasoning, speech: speech, elevenLabsSpeech: elevenLabsSpeech,
                options: StageOptions(maxSpeechCharacters: options.maxSpeechCharacters), clock: clock)
        return AppEnvironment(
            role: role, paths: paths, database: database, service: service, owner: owner, options: options,
            background: background, clock: clock, usesFakeProviders: true)
    }

    /// Saves live conversation turns.
    public var liveStore: LiveTurnStore { LiveTurnStore(database: database, media: media) }

    // MARK: Voice

    /// The voice provider and ElevenLabs voice now.
    public func currentVoicePreferences() -> VoicePreferences {
        (try? database.voicePreferences.get()) ?? .defaults
    }
}
