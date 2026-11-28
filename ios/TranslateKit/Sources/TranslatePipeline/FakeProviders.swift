import Foundation
import Synchronization
import TranslateCore
import TranslateElevenLabs
import TranslateGemini

/// A scriptable, deterministic `ReasoningProvider` for tests, previews and the app's
/// `-UseFakeProviders` UI-test mode. Unscripted calls answer with valid sample outputs (the server
/// test helpers' `fakeProviders`), keyed by `StructuredRequest.label`.
public final class FakeReasoning: ReasoningProvider {
    public enum Step: Sendable {
        /// The built-in valid sample for the label.
        case sample
        /// This JSON text, returned as is (it may be invalid on purpose).
        case json(String)
        /// Throw this error.
        case fail(any Error & Sendable)
    }

    public let id = "fake"

    private struct State {
        var calls: [StructuredRequest] = []
        var scripts: [String: [Step]] = [:]
        var delay: Duration?
        var suggestedTone: ToneID?
        var englishRenders = false
        var held: Set<String> = []
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var inFlight = 0
        var maxInFlight = 0
    }

    private let state = Mutex(State())

    /// - Parameters:
    ///   - delay: how long every call takes (cancellable).
    ///   - suggestedTone: the sample intent's `suggestedTone` (nil, like the server's fake).
    ///   - englishRenders: renders into English answer with an English sample instead of the Thai
    ///     one (the app's UI-test mode, to hear English speech); off for the parity tests.
    public init(delay: Duration? = nil, suggestedTone: ToneID? = nil, englishRenders: Bool = false) {
        state.withLock {
            $0.delay = delay
            $0.suggestedTone = suggestedTone
            $0.englishRenders = englishRenders
        }
    }

    // MARK: Scripting

    /// Queues answers for the next calls with `label` ("understand", "render", "back-translation",
    /// "drift-check"); once used up, calls answer with the sample.
    public func script(_ label: String, _ steps: Step...) {
        state.withLock { $0.scripts[label, default: []].append(contentsOf: steps) }
    }

    public var delay: Duration? {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }

    public var suggestedTone: ToneID? {
        get { state.withLock { $0.suggestedTone } }
        set { state.withLock { $0.suggestedTone = newValue } }
    }

    /// Calls with these labels wait (cancellably) until `release()`.
    public func hold(_ labels: String...) {
        state.withLock { $0.held.formUnion(labels) }
    }

    /// Lets every held call continue and stops holding.
    public func release() {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, any Error>] in
            s.held = []
            let w = Array(s.waiters.values)
            s.waiters = [:]
            return w
        }
        for w in waiters { w.resume() }
    }

    // MARK: Inspection

    /// Every request received, in order.
    public var calls: [StructuredRequest] { state.withLock { $0.calls } }

    public func calls(_ label: String) -> [StructuredRequest] { calls.filter { $0.label == label } }

    /// Calls waiting in `hold`.
    public var blockedCount: Int { state.withLock { $0.waiters.count } }
    /// Calls running now, and the most that ever ran at once.
    public var inFlight: Int { state.withLock { $0.inFlight } }
    public var maxInFlight: Int { state.withLock { $0.maxInFlight } }

    // MARK: ReasoningProvider

    public func generateJSON(_ request: StructuredRequest) async throws -> Data {
        let (step, delay, tone) = state.withLock { s -> (Step, Duration?, ToneID?) in
            s.calls.append(request)
            s.inFlight += 1
            s.maxInFlight = max(s.maxInFlight, s.inFlight)
            var step = Step.sample
            if var queue = s.scripts[request.label], !queue.isEmpty {
                step = queue.removeFirst()
                s.scripts[request.label] = queue
            }
            if case .sample = step, s.englishRenders, request.label == "render",
                request.system.contains("You write messages in English")
            {
                step = .json(Self.sampleEnglishRender)
            }
            return (step, s.delay, s.suggestedTone)
        }
        defer { state.withLock { $0.inFlight -= 1 } }
        try await waitIfHeld(request.label)
        if let delay { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        switch step {
        case .sample:
            guard let sample = Self.sample(for: request, suggestedTone: tone) else {
                throw ProviderError("Fake reasoning has no sample for \"\(request.label)\"")
            }
            return sample
        case .json(let text):
            return Data(text.utf8)
        case .fail(let error):
            throw error
        }
    }

    private func waitIfHeld(_ label: String) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let wait = state.withLock { s -> Bool in
                    guard s.held.contains(label) else { return false }
                    if Task.isCancelled { return false }
                    s.waiters[id] = c
                    return true
                }
                if !wait { c.resume() }
            }
        } onCancel: {
            let c = state.withLock { s -> CheckedContinuation<Void, any Error>? in
                guard let c = s.waiters.removeValue(forKey: id) else { return nil }
                return c
            }
            c?.resume(throwing: CancellationError())
        }
        try Task.checkCancellation()
    }

    // MARK: Samples

    /// The sample output for a request's label, as JSON text (nil for an unknown label).
    public static func sample(for request: StructuredRequest, suggestedTone: ToneID? = nil) -> Data? {
        switch request.label {
        case "understand": return sampleIntentJSON(for: request, suggestedTone: suggestedTone)
        case "render": return Data(sampleRender.utf8)
        case "back-translation": return Data(#"{"backTranslation":"Today was so much fun haha"}"#.utf8)
        case "drift-check": return Data(#"{"driftNotes":[]}"#.utf8)
        default: return nil
        }
    }

    /// `fakeIntent` from server/test/helpers.ts. The source language is the one the prompt expects,
    /// and the transcript is the message text when there is one.
    public static func sampleIntent(for request: StructuredRequest, suggestedTone: ToneID? = nil) -> Intent {
        let expected = request.system.firstMatch(of: #/\(expected "([A-Za-z-]+)"\)/#).map { String($0.1) } ?? "th"
        var transcript = "คิดถึงเหมือนกันนะ"
        if let m = request.prompt.firstMatch(of: #/<<<MESSAGE\n([\s\S]*?)\nMESSAGE>>>/#) { transcript = String(m.1) }
        return Intent(
            sourceLang: expected,
            transcript: transcript,
            tokens: [Intent.Token(surface: "คิดถึง", romanization: "khít-thǔeng", gloss: "miss")],
            gist: "She misses you too.",
            speechActs: [SpeechAct(type: .expressFeeling, content: "misses you too", needsReply: false)],
            emotion: Intent.Emotion(primary: "affection", intensity: 2, evidence: "นะ softens"),
            stance: Intent.Stance(register: .casual, directness: .direct, sincerity: .literal),
            implied: [],
            culturalNotes: ["นะ softens"],
            mustPreserve: [],
            ambiguities: [],
            literalTranslation: "Miss same too na",
            speakerGender: .female,
            suggestedTone: suggestedTone,
            confidence: 0.9)
    }

    static func sampleIntentJSON(for request: StructuredRequest, suggestedTone: ToneID?) -> Data {
        let intent = sampleIntent(for: request, suggestedTone: suggestedTone)
        return (try? JSONValue(encoding: intent).data()) ?? Data("{}".utf8)
    }

    static let sampleEnglishRender =
        #"{"text":"Today was so much fun haha","textForSpeech":"Today was so much fun <laugh> I can't wait to see you again.","romanization":"","choices":["haha keeps it light"],"alternates":[{"label":"shorter","text":"So fun today"}]}"#

    static let sampleRender =
        #"{"text":"วันนี้สนุกมากเลย 555","textForSpeech":"วันนี้สนุกมากกก 555","romanization":"wan-níi sà-nùk mâak loei","choices":["เลย adds warmth"],"alternates":[{"label":"shorter","text":"สนุกมาก"}]}"#
}

/// A scriptable `SpeechProvider` returning a small valid WAV (0.5 s, 300 Hz, mono 24 kHz).
public final class FakeSpeech: SpeechProvider {
    public let id = "fake"

    private struct State {
        var calls: [SpeechRequest] = []
        var failure: (any Error & Sendable)?
        var delay: Duration?
    }

    private let state = Mutex(State())

    /// - Parameters:
    ///   - failure: thrown by every call (e.g. `ProviderError("tts down")`).
    ///   - delay: how long every call takes (cancellable).
    public init(failure: (any Error & Sendable)? = nil, delay: Duration? = nil) {
        state.withLock {
            $0.failure = failure
            $0.delay = delay
        }
    }

    public var failure: (any Error & Sendable)? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    public var delay: Duration? {
        get { state.withLock { $0.delay } }
        set { state.withLock { $0.delay = newValue } }
    }

    public var calls: [SpeechRequest] { state.withLock { $0.calls } }
    public var callCount: Int { state.withLock { $0.calls.count } }

    public func synthesize(_ request: SpeechRequest) async throws -> Data {
        let (failure, delay) = state.withLock { s -> ((any Error & Sendable)?, Duration?) in
            s.calls.append(request)
            return (s.failure, s.delay)
        }
        if let delay { try await Task.sleep(for: delay) }
        try Task.checkCancellation()
        if let failure { throw failure }
        return Self.sampleWAV()
    }

    /// A small valid WAV: a sine tone, 16-bit mono.
    public static func sampleWAV(seconds: Double = 0.5, frequency: Double = 300, sampleRate: Int = 24_000) -> Data {
        let frames = Int(seconds * Double(sampleRate))
        var pcm = Data(capacity: frames * 2)
        for i in 0..<frames {
            let v = 0.5 * sin(2 * Double.pi * frequency * Double(i) / Double(sampleRate))
            let s = Int16(clamping: Int((v * 32_767).rounded())).littleEndian
            withUnsafeBytes(of: s) { pcm.append(contentsOf: $0) }
        }
        return WAV.wrapPCM16(pcm, sampleRate: sampleRate, channels: 1)
    }
}

/// ElevenLabs account and voices without the network: tests, previews and the app's
/// `-UseFakeProviders` mode. Every check of a non-empty key answers `check`.
public final class FakeElevenLabsService: ElevenLabsServicing {
    /// Two premade voices and one clone, like a small real account.
    public static let sampleVoices: [ElevenLabsVoice] = ElevenLabsVoice.sorted([
        ElevenLabsVoice(
            id: "CwhRBWXzGAHq8TQ4Fs17", name: "Roger - Laid-Back, Casual, Resonant", category: "premade",
            labels: ["gender": "male", "accent": "american"]),
        ElevenLabsVoice(
            id: "cgSgspJ2msm6clMCkdW9", name: "Jessica - Playful, Bright, Warm", category: "premade",
            labels: ["gender": "female", "accent": "american"]),
        ElevenLabsVoice(id: "FakeClone0000000001", name: "My voice", category: "cloned", labels: [:]),
    ])
    public static let sampleSubscription = ElevenLabsSubscription(tier: "starter", used: 1_234, limit: 40_000, status: "active")

    private struct State {
        var check: ElevenLabsKeyCheck
        var voices: [ElevenLabsVoice]
        var subscription: ElevenLabsSubscription
        var failure: (any Error & Sendable)?
        var checkedKeys: [String] = []
    }

    private let state: Mutex<State>

    public init(
        check: ElevenLabsKeyCheck = .valid(FakeElevenLabsService.sampleSubscription),
        voices: [ElevenLabsVoice] = FakeElevenLabsService.sampleVoices,
        subscription: ElevenLabsSubscription = FakeElevenLabsService.sampleSubscription,
        failure: (any Error & Sendable)? = nil
    ) {
        state = Mutex(State(check: check, voices: voices, subscription: subscription, failure: failure))
    }

    /// Thrown by `subscription()` and `voices()` when set.
    public var failure: (any Error & Sendable)? {
        get { state.withLock { $0.failure } }
        set { state.withLock { $0.failure = newValue } }
    }

    public var checkCount: Int { state.withLock { $0.checkedKeys.count } }

    public func checkKey(_ key: String) async -> ElevenLabsKeyCheck {
        state.withLock { s in
            s.checkedKeys.append(key)
            return key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .invalidKey : s.check
        }
    }

    public func subscription() async throws -> ElevenLabsSubscription {
        let (s, failure) = state.withLock { ($0.subscription, $0.failure) }
        if let failure { throw failure }
        return s
    }

    public func voices() async throws -> [ElevenLabsVoice] {
        let (v, failure) = state.withLock { ($0.voices, $0.failure) }
        if let failure { throw failure }
        return v
    }
}
