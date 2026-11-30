import Foundation
import Synchronization

// Per-call usage reporting. Providers report every call they make (tokens, characters, time,
// attempts, outcome) to the `UsageRecorder` bound to the current task with
// `ProviderUsage.$recorder.withValue(_:operation:)`. Child tasks (`async let`, task groups) inherit
// the binding, so one recorder sees every call a stage makes. Without a recorder (the app) nothing
// is recorded and nothing changes. Records hold no content: no text, audio or error wording.

/// One provider call.
public struct ProviderCallUsage: Sendable, Equatable, Codable {
    public enum Outcome: String, Sendable, Codable, Equatable {
        case success, failure
    }

    /// "gemini", "elevenlabs".
    public var provider: String
    /// The call's label: "understand", "render", "back-translation", "drift-check", "speech".
    public var label: String
    public var model: String
    /// The thinking level sent ("low", "medium", "high"), or nil for the model default.
    public var thinkingLevel: String?
    public var inputTextTokens: Int
    public var inputAudioTokens: Int
    public var outputTextTokens: Int
    public var outputAudioTokens: Int
    public var thoughtTokens: Int
    /// As reported by the provider (0 when it reported none).
    public var totalTokens: Int
    /// Seconds of audio produced (speech) or sent (reasoning with audio input), when known.
    public var audioSeconds: Double?
    /// Characters billed (ElevenLabs).
    public var characters: Int?
    public var milliseconds: Int
    /// HTTP attempts, retries included.
    public var attempts: Int
    public var outcome: Outcome
    /// Short, content-free code for a failure, e.g. "http_429", "timeout", "invalid_json".
    public var errorCode: String?
    public var startedAt: Date

    public init(
        provider: String, label: String, model: String, thinkingLevel: String? = nil, inputTextTokens: Int = 0,
        inputAudioTokens: Int = 0, outputTextTokens: Int = 0, outputAudioTokens: Int = 0, thoughtTokens: Int = 0,
        totalTokens: Int = 0, audioSeconds: Double? = nil, characters: Int? = nil, milliseconds: Int, attempts: Int,
        outcome: Outcome, errorCode: String? = nil, startedAt: Date
    ) {
        self.provider = provider
        self.label = label
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.inputTextTokens = inputTextTokens
        self.inputAudioTokens = inputAudioTokens
        self.outputTextTokens = outputTextTokens
        self.outputAudioTokens = outputAudioTokens
        self.thoughtTokens = thoughtTokens
        self.totalTokens = totalTokens
        self.audioSeconds = audioSeconds
        self.characters = characters
        self.milliseconds = milliseconds
        self.attempts = attempts
        self.outcome = outcome
        self.errorCode = errorCode
        self.startedAt = startedAt
    }
}

/// Collects the calls made while it is bound (see `ProviderUsage`). Thread-safe.
public final class UsageRecorder: Sendable {
    private let entries = Mutex<[ProviderCallUsage]>([])
    private let onRecord: (@Sendable (ProviderCallUsage) -> Void)?

    /// - Parameter onRecord: called for each call as it is recorded (for example to persist it at once).
    public init(onRecord: (@Sendable (ProviderCallUsage) -> Void)? = nil) {
        self.onRecord = onRecord
    }

    public func record(_ usage: ProviderCallUsage) {
        entries.withLock { $0.append(usage) }
        onRecord?(usage)
    }

    /// Every call recorded so far, in order.
    public var calls: [ProviderCallUsage] { entries.withLock { $0 } }
}

public enum ProviderUsage {
    /// The recorder for the current task, if any.
    @TaskLocal public static var recorder: UsageRecorder?

    /// Reports a call to the current recorder (no-op without one).
    public static func record(_ usage: ProviderCallUsage) {
        recorder?.record(usage)
    }

    /// Whether a recorder is bound (providers skip measuring work when not).
    public static var isRecording: Bool { recorder != nil }

    /// Milliseconds since `start` on the continuous clock.
    public static func milliseconds(since start: ContinuousClock.Instant) -> Int {
        let d = ContinuousClock.now - start
        let (s, atto) = d.components
        return Int(s) * 1000 + Int(atto / 1_000_000_000_000_000)
    }
}

/// Counts attempts and the last failure code of one call, for usage records. Used by the provider
/// clients; safe to share between the tasks of one call.
public final class CallMeter: Sendable {
    private struct State {
        var attempts = 0
        var errorCode: String?
    }

    private let state = Mutex(State())

    public init() {}

    public func attempt() { state.withLock { $0.attempts += 1 } }
    public func fail(_ code: String) { state.withLock { $0.errorCode = code } }
    public var attempts: Int { state.withLock { $0.attempts } }
    public var errorCode: String? { state.withLock { $0.errorCode } }
}
