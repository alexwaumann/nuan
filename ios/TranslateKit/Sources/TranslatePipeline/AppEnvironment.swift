import Foundation
import TranslateCore
import TranslateElevenLabs
import TranslateGemini
import TranslateStore

/// Which process builds the environment; decides the lease owner id and offline behavior.
public enum ProcessRole: Sendable, Equatable {
    /// The app: owner "app"; offline failures fail the message (the user taps Try again).
    case app
    /// The share extension: owner "ext:<uuid>"; offline leaves the message resumable so the app
    /// finishes it later.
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

/// Checks a Gemini key (onboarding, Settings > Test).
public protocol KeyValidating: Sendable {
    func validate(key: String, model: String) async -> KeyValidationResult
}

extension GeminiKeyValidator: KeyValidating {}

/// Answers every check with `result` (fake-provider mode, previews).
public struct FakeKeyValidator: KeyValidating {
    public var result: KeyValidationResult

    public init(result: KeyValidationResult = .valid) {
        self.result = result
    }

    public func validate(key: String, model: String) async -> KeyValidationResult {
        key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .invalidKey : result
    }
}

/// The object graph shared by the app and the share extension: paths (prepared), database, media
/// store, key stores, providers, pipeline (with its job runner) and the key validator.
///
/// Speech goes through `RoutingSpeech`: Gemini by default, ElevenLabs when the owner picks it in
/// Settings (`VoicePreferences`). Gemini always does the understanding and writing.
public struct AppEnvironment: Sendable {
    public let role: ProcessRole
    public let paths: AppPaths
    public let database: AppDatabase
    public let media: MediaStore
    public let keyStore: any APIKeyStore
    public let reasoning: any ReasoningProvider
    /// Routes to Gemini or ElevenLabs per call (`VoicePreferences`).
    public let speech: RoutingSpeech
    public let keyValidator: any KeyValidating
    /// The optional ElevenLabs key (a second Keychain item in the same access group).
    public let elevenLabsKeyStore: any APIKeyStore
    /// ElevenLabs key check, plan and credits, voice list.
    public let elevenLabs: any ElevenLabsServicing
    public let pipeline: Pipeline
    /// True for `fake(...)`.
    public let usesFakeProviders: Bool

    public var runner: JobRunner { pipeline.runner }
    /// "app" or "ext:<uuid>".
    public var owner: String { pipeline.owner }

    public init(
        role: ProcessRole,
        paths: AppPaths,
        database: AppDatabase,
        keyStore: any APIKeyStore,
        reasoning: any ReasoningProvider,
        speech: any SpeechProvider,
        keyValidator: any KeyValidating,
        elevenLabsKeyStore: any APIKeyStore = InMemoryKeyStore(),
        elevenLabsSpeech: (any SpeechProvider)? = nil,
        elevenLabs: (any ElevenLabsServicing)? = nil,
        elevenLabsSessionConfiguration: URLSessionConfiguration = .ephemeral,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        clock: @escaping @Sendable () -> Date = { Date() },
        usesFakeProviders: Bool = false
    ) {
        self.role = role
        self.paths = paths
        self.database = database
        self.media = MediaStore(paths: paths, db: database)
        self.keyStore = keyStore
        self.reasoning = reasoning
        self.keyValidator = keyValidator
        self.elevenLabsKeyStore = elevenLabsKeyStore
        self.usesFakeProviders = usesFakeProviders
        let client = ElevenLabsClient(configuration: elevenLabsSessionConfiguration, apiKey: { try elevenLabsKeyStore.readKey() })
        let preferences: @Sendable () -> VoicePreferences = { (try? database.voicePreferences.get()) ?? .defaults }
        self.elevenLabs = elevenLabs ?? LiveElevenLabsService(client: client)
        if let routing = speech as? RoutingSpeech {
            self.speech = routing
        } else {
            self.speech = RoutingSpeech(
                gemini: speech,
                elevenLabs: elevenLabsSpeech
                    ?? ElevenLabsSpeech(
                        client: client, model: { preferences().elevenLabsModel ?? ElevenLabsSpeech.defaultModel }),
                preferences: preferences,
                hasElevenLabsKey: { ((try? elevenLabsKeyStore.readKey()) ?? nil)?.isEmpty == false })
        }
        self.pipeline = Pipeline(
            database: database, paths: paths, media: media, reasoning: reasoning, speech: self.speech,
            owner: owner ?? role.makeOwner(), clock: clock, options: options ?? role.defaultOptions,
            background: background)
    }

    // MARK: Factories

    /// The production graph: App Group container, the shared database (Darwin pings on), the
    /// Keychain key in the shared access group, and Gemini.
    ///
    /// - Parameters:
    ///   - appGroup: "group.$(BUNDLE_PREFIX).between".
    ///   - keychainAccessGroup: "$(AppIdentifierPrefix)$(BUNDLE_PREFIX).between.shared".
    public static func production(
        appGroup: String,
        keychainAccessGroup: String?,
        role: ProcessRole,
        background: any BackgroundActivity = NoBackgroundActivity()
    ) throws -> AppEnvironment {
        try live(
            paths: AppPaths.appGroup(appGroup), darwinName: AppDatabase.darwinName(forGroup: appGroup),
            keyStore: KeychainStore(accessGroup: keychainAccessGroup),
            elevenLabsKeyStore: KeychainStore.elevenLabs(accessGroup: keychainAccessGroup), role: role,
            background: background)
    }

    /// The real Gemini graph on any container (production uses the App Group one; tests pass a
    /// temporary container, an in-memory key store and a stubbed session configuration).
    public static func live(
        paths: AppPaths,
        darwinName: String?,
        keyStore: any APIKeyStore,
        elevenLabsKeyStore: any APIKeyStore = InMemoryKeyStore(),
        role: ProcessRole,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        sessionConfiguration: URLSessionConfiguration = .ephemeral,
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppEnvironment {
        try paths.prepare()
        let database = try AppDatabase.open(paths: paths, darwinName: darwinName)
        let client = GeminiClient(
            configuration: sessionConfiguration, temporaryDirectory: paths.tmp,
            apiKey: { try keyStore.readKey() })
        let models: GeminiModelsProvider = { Self.models(from: (try? database.modelOverrides.get()) ?? .none) }
        return AppEnvironment(
            role: role, paths: paths, database: database, keyStore: keyStore,
            reasoning: GeminiReasoning(client: client, models: models),
            speech: GeminiSpeech(client: client, models: models),
            keyValidator: GeminiKeyValidator(client: client), elevenLabsKeyStore: elevenLabsKeyStore,
            elevenLabsSessionConfiguration: sessionConfiguration, owner: owner, options: options,
            background: background, clock: clock)
    }

    /// Fake providers and an in-memory key store: tests, previews and the app's `-UseFakeProviders`
    /// UI-test mode. Files go to `paths` (a fresh temporary container by default); the database is
    /// a file there unless `inMemoryDatabase`.
    public static func fake(
        paths: AppPaths = .temporary(),
        inMemoryDatabase: Bool = false,
        reasoning: FakeReasoning = FakeReasoning(),
        speech: FakeSpeech = FakeSpeech(),
        key: String? = "fake-gemini-key",
        keyValidation: KeyValidationResult = .valid,
        elevenLabsSpeech: FakeSpeech = FakeSpeech(),
        elevenLabsKey: String? = nil,
        elevenLabs: FakeElevenLabsService = FakeElevenLabsService(),
        role: ProcessRole = .app,
        owner: String? = nil,
        options: PipelineOptions? = nil,
        background: any BackgroundActivity = NoBackgroundActivity(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) throws -> AppEnvironment {
        try paths.prepare()
        let database = inMemoryDatabase ? try AppDatabase.inMemory() : try AppDatabase.open(paths: paths, darwinName: nil)
        return AppEnvironment(
            role: role, paths: paths, database: database, keyStore: InMemoryKeyStore(key: key), reasoning: reasoning,
            speech: speech, keyValidator: FakeKeyValidator(result: keyValidation),
            elevenLabsKeyStore: InMemoryKeyStore(key: elevenLabsKey), elevenLabsSpeech: elevenLabsSpeech,
            elevenLabs: elevenLabs, owner: owner, options: options, background: background, clock: clock,
            usesFakeProviders: true)
    }

    // MARK: Models and keys

    /// Settings > Advanced > Models merged over `GeminiModels.defaults`.
    public static func models(from overrides: ModelOverrides) -> GeminiModels {
        let o = overrides.normalized
        let d = GeminiModels.defaults
        return GeminiModels(
            reasoning: o.reasoning ?? d.reasoning, reasoningSmart: o.reasoningSmart ?? d.reasoningSmart,
            tts: o.tts ?? d.tts)
    }

    /// The models requests use now.
    public func currentModels() -> GeminiModels {
        Self.models(from: (try? database.modelOverrides.get()) ?? .none)
    }

    /// Checks a key against the current reasoning model (onboarding, Settings > Test).
    public func validateKey(_ key: String) async -> KeyValidationResult {
        await keyValidator.validate(key: key, model: currentModels().reasoning)
    }

    /// The voice provider, ElevenLabs voice and model now.
    public func currentVoicePreferences() -> VoicePreferences {
        (try? database.voicePreferences.get()) ?? .defaults
    }

    /// Checks an ElevenLabs key without storing it (Settings: Check and save, Test).
    public func checkElevenLabsKey(_ key: String) async -> ElevenLabsKeyCheck {
        await elevenLabs.checkKey(key)
    }
}
