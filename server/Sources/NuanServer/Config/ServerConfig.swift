import Foundation
import TranslateCore
import TranslateGemini
import TranslateStages

/// Server settings, read from `config/server.json` (or `NUAN_CONFIG`). Secrets and paths come from
/// the environment instead (see `RuntimeEnvironment`). Every field has a default, so a config file
/// only needs the values it changes.
public struct ServerConfig: Codable, Sendable, Equatable {
    public struct Models: Codable, Sendable, Equatable {
        /// Pinned model ids. The phone never chooses them.
        public var reasoning: String = GeminiModels.defaultReasoning
        public var reasoningSmart: String = GeminiModels.defaultReasoningSmart
        public var tts: String = GeminiModels.defaultTTS
        public var elevenLabs: String = "eleven_v4"

        public init() {}
    }

    /// Thinking level per stage: "low", "medium", "high", or "default" (the model's own).
    public struct Thinking: Codable, Sendable, Equatable {
        public var understand: String = "low"
        public var render: String = "low"
        /// Back-translation and drift check.
        public var check: String = "low"

        public init() {}

        static func effort(_ value: String) -> ReasoningEffort? {
            value == "default" ? nil : ReasoningEffort(rawValue: value)
        }
    }

    public struct Plans: Codable, Sendable, Equatable {
        /// Spending allowance of a `standard` device, in provider cost (USD).
        public var standardAllowanceUSD: Double = 1.00
        /// "month" (calendar month, UTC) or "total" (since registration).
        public var allowancePeriod: String = "month"
        /// Cost assumed for a job before it runs, counted against the allowance while it runs.
        /// Measured with the default models at thinking level low: about $0.014 and $0.017.
        public var estimateUSD: [String: Double] = ["understand": 0.02, "render": 0.025]

        public init() {}
    }

    public struct Limits: Codable, Sendable, Equatable {
        public var maxConcurrentJobsPerDevice = 3
        /// Jobs running at once on this server, all devices together.
        public var maxRunningJobs = 32
        /// Largest request body accepted on `POST /v1/jobs` (base64 audio included).
        public var maxJobRequestBytes = 28 * 1024 * 1024
        /// Longest audio accepted, in seconds (the app's recorder cap).
        public var maxAudioSeconds: Double = RequestLimits.maxRecordingSeconds
        /// Longest typed message, in characters.
        public var maxTextCharacters = 5000
        public var maxHistoryEntries = 6
        /// Longest contact profile field, in characters.
        public var maxProfileFieldCharacters = 2000
        /// Speech is refused (with an audio error, not a failed render) above this many UTF-16 units.
        public var maxSpeechCharacters = 4000
        /// Per device.
        public var requestsPerMinute = 120
        public var jobsPerMinute = 12
        public var jobsPerDay = 400
        /// Per client IP address.
        public var challengesPerMinutePerIP = 30
        public var registrationsPerHourPerIP = 10
        /// Longest `wait` a client may ask for when polling a job.
        public var longPollMaxSeconds = 30

        public init() {}
    }

    public var models = Models()
    public var thinking = Thinking()
    public var plans = Plans()
    public var limits = Limits()
    /// How long an unacknowledged result is kept (encrypted).
    public var resultTTLHours: Double = 24
    /// How long a session token is valid.
    public var sessionTTLMinutes: Double = 60
    /// How long a challenge may be answered.
    public var challengeTTLSeconds: Double = 300
    /// How often expired results, sessions and challenges are removed.
    public var sweepIntervalSeconds: Double = 300
    /// "development": registrations and sessions need no Apple attestation (Simulator, local runs).
    /// "appAttest": App Attest and DeviceCheck are required (not implemented yet; the server refuses
    /// to start with it).
    public var attestation: String = "development"
    /// What happens to ElevenLabs generations in the account history: "delete" (delete each item
    /// after synthesis), "zeroRetention" (enable_logging=false, Enterprise accounts) or "keep".
    public var elevenLabsHistory: String = "delete"
    public var prices: [PriceEntry] = PriceEntry.defaults

    public init() {}

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ServerConfig()
        models = try c.decodeIfPresent(Models.self, forKey: .models) ?? d.models
        thinking = try c.decodeIfPresent(Thinking.self, forKey: .thinking) ?? d.thinking
        plans = try c.decodeIfPresent(Plans.self, forKey: .plans) ?? d.plans
        limits = try c.decodeIfPresent(Limits.self, forKey: .limits) ?? d.limits
        resultTTLHours = try c.decodeIfPresent(Double.self, forKey: .resultTTLHours) ?? d.resultTTLHours
        sessionTTLMinutes = try c.decodeIfPresent(Double.self, forKey: .sessionTTLMinutes) ?? d.sessionTTLMinutes
        challengeTTLSeconds = try c.decodeIfPresent(Double.self, forKey: .challengeTTLSeconds) ?? d.challengeTTLSeconds
        sweepIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .sweepIntervalSeconds) ?? d.sweepIntervalSeconds
        attestation = try c.decodeIfPresent(String.self, forKey: .attestation) ?? d.attestation
        elevenLabsHistory = try c.decodeIfPresent(String.self, forKey: .elevenLabsHistory) ?? d.elevenLabsHistory
        prices = try c.decodeIfPresent([PriceEntry].self, forKey: .prices) ?? d.prices
    }

    /// Loads `url`, or the defaults when it does not exist.
    public static func load(_ url: URL) throws -> ServerConfig {
        guard FileManager.default.fileExists(atPath: url.path) else { return ServerConfig() }
        return try JSONDecoder().decode(ServerConfig.self, from: Data(contentsOf: url))
    }

    /// Problems that stop the server from starting.
    public func problems() -> [String] {
        var out: [String] = []
        for (stage, value) in [("understand", thinking.understand), ("render", thinking.render), ("check", thinking.check)]
        where value != "default" && ReasoningEffort(rawValue: value) == nil {
            out.append("thinking.\(stage) must be low, medium, high or default (got \(value))")
        }
        if !["month", "total"].contains(plans.allowancePeriod) { out.append("plans.allowancePeriod must be month or total") }
        if !["development", "appAttest"].contains(attestation) { out.append("attestation must be development or appAttest") }
        if !["delete", "zeroRetention", "keep"].contains(elevenLabsHistory) {
            out.append("elevenLabsHistory must be delete, zeroRetention or keep")
        }
        let table = PriceTable(prices)
        let now = Date()
        for (provider, model) in [
            ("gemini", models.reasoning), ("gemini", models.reasoningSmart), ("gemini", models.tts),
            ("elevenlabs", models.elevenLabs),
        ] where table.price(provider: provider, model: model, at: now) == nil {
            out.append("no price for \(provider) model \(model)")
        }
        for entry in prices where PriceEntry.day(entry.effectiveFrom) == nil {
            out.append("price effectiveFrom must be YYYY-MM-DD (got \(entry.effectiveFrom))")
        }
        return out
    }

    /// The stage options this config asks for.
    public var stageOptions: StageOptions {
        StageOptions(
            understandEffort: Thinking.effort(thinking.understand), renderEffort: Thinking.effort(thinking.render),
            checkEffort: Thinking.effort(thinking.check), maxSpeechCharacters: limits.maxSpeechCharacters)
    }
}
