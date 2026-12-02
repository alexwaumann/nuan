import Foundation
import TranslateCore
import Vapor

/// The providers the server calls. Tests inject stubs.
public struct ProviderSet: Sendable {
    public var reasoning: any ReasoningProvider
    /// Speech per provider; a missing entry means that provider is not configured.
    public var speech: [VoiceProviderID: any SpeechProvider]
    /// The model of live turns (`config.live.model`, a shorter deadline).
    public var live: any ReasoningProvider
    /// Streamed ElevenLabs speech for live conversations (`config.live.speechModel`); nil when
    /// ElevenLabs is not configured.
    public var liveSpeech: (any StreamingSpeechProvider)?

    /// `live` defaults to `reasoning`.
    public init(
        reasoning: any ReasoningProvider, speech: [VoiceProviderID: any SpeechProvider], live: (any ReasoningProvider)? = nil,
        liveSpeech: (any StreamingSpeechProvider)? = nil
    ) {
        self.reasoning = reasoning
        self.speech = speech
        self.live = live ?? reasoning
        self.liveSpeech = liveSpeech
    }
}

/// Everything the routes, jobs and commands share.
public final class NuanContext: Sendable {
    public let config: ServerConfig
    public let catalog: VoiceCatalog
    public let prices: PriceTable
    public let providers: ProviderSet
    public let integrity: any DeviceIntegrity
    public let clock: @Sendable () -> Date
    /// Pre-generated voice samples: `<dir>/<provider>/<voice id>/<lang>.wav`.
    public let samplesDirectory: URL
    public let log: SafeLog
    public let runner: JobRunner
    public let limiter: RateLimiter
    /// Live requests running now (concurrency and the allowance they hold).
    public let liveSlots: LiveSlots

    public init(
        config: ServerConfig, catalog: VoiceCatalog, providers: ProviderSet, integrity: any DeviceIntegrity,
        clock: @escaping @Sendable () -> Date, samplesDirectory: URL, log: SafeLog
    ) {
        self.config = config
        self.catalog = catalog
        self.prices = PriceTable(config.prices)
        self.providers = providers
        self.integrity = integrity
        self.clock = clock
        self.samplesDirectory = samplesDirectory
        self.log = log
        self.runner = JobRunner()
        self.limiter = RateLimiter()
        self.liveSlots = LiveSlots()
    }
}

struct NuanContextKey: StorageKey {
    typealias Value = NuanContext
}

extension Application {
    /// Set by `configure`.
    public var nuan: NuanContext {
        get {
            guard let c = storage[NuanContextKey.self] else { fatalError("configure(_:) has not run") }
            return c
        }
        set { storage[NuanContextKey.self] = newValue }
    }
}

extension Request {
    var nuan: NuanContext { application.nuan }
}
