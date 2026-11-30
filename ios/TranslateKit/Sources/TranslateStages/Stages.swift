import Foundation
import TranslateCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// The pure stage logic, shared by the app's pipeline (TranslatePipeline) and the server: build the
// prompts, call the reasoning provider, validate, and assemble the results. No database, no files.

/// Stage tunables.
public struct StageOptions: Sendable, Equatable {
    /// Thinking level for "understand"; nil leaves the model default (the app).
    public var understandEffort: ReasoningEffort?
    /// Thinking level for the "render" draft; nil leaves the model default (the app).
    public var renderEffort: ReasoningEffort?
    /// Thinking level for the back-translation and the drift check.
    public var checkEffort: ReasoningEffort?
    /// Rough guard for the TTS input limit, in UTF-16 units.
    public var maxSpeechCharacters: Int

    public init(
        understandEffort: ReasoningEffort? = nil, renderEffort: ReasoningEffort? = nil,
        checkEffort: ReasoningEffort? = .low, maxSpeechCharacters: Int = 4000
    ) {
        self.understandEffort = understandEffort
        self.renderEffort = renderEffort
        self.checkEffort = checkEffort
        self.maxSpeechCharacters = maxSpeechCharacters
    }
}

/// Wording produced by the stages.
public enum StageMessages {
    public static let ttsTooLong = "Text is too long for speech generation."
    public static func speechFailed(_ detail: String) -> String { "Speech generation failed: \(detail)" }
    public static func backTranslationUnavailable(_ detail: String) -> String { "Back-translation unavailable: \(detail)" }
    public static func driftCheckUnavailable(_ detail: String) -> String { "Drift check unavailable: \(detail)" }
    /// The sentence `generateValidated` appends for its single corrective retry.
    public static func retrySuffix(_ problem: String) -> String {
        "\n\nYour previous answer was rejected: \(problem). Return a single JSON object that matches the schema exactly."
    }
    public static func invalidTwice(label: String, problem: String) -> String {
        "The model returned an invalid \(label) result twice (\(problem))."
    }
}

/// Text for an error from the stages (provider, validation and language errors).
public func stageMessage(_ error: any Error) -> String {
    switch error {
    case let e as ProviderError: return e.message
    case let e as MediaError: return e.message
    case let e as UnsupportedLanguageError: return e.message
    case let e as ValidationError: return e.summary
    case let e as IntentEditError: return e.message
    default:
        let text = (error as? LocalizedError)?.errorDescription ?? (error as NSError).localizedDescription
        return text.isEmpty ? "Unexpected error" : text
    }
}

/// Whether `error` means "stop, the work was cancelled".
public func isCancellationError(_ error: any Error) -> Bool {
    if error is CancellationError { return true }
    if let e = error as? URLError, e.code == .cancelled { return true }
    return Task.isCancelled
}

/// Stages 1 to 3.
public struct Stages: Sendable {
    public let reasoning: any ReasoningProvider
    public let options: StageOptions
    /// Turns an error into the text embedded in drift notes and speech errors.
    public let describe: @Sendable (any Error) -> String

    public init(
        reasoning: any ReasoningProvider, options: StageOptions = StageOptions(),
        describe: @escaping @Sendable (any Error) -> String = stageMessage
    ) {
        self.reasoning = reasoning
        self.options = options
        self.describe = describe
    }

    // MARK: - Structured generation

    /// One structured call, validated; on invalid output (or "invalid JSON" / "no text" from the
    /// provider) a single retry with the problem appended to the prompt.
    public func generateValidated<T: ModelOutput>(_ type: T.Type, _ request: StructuredRequest) async throws -> T {
        var lastProblem = ""
        for attempt in 0..<2 {
            var r = request
            if attempt > 0 { r.prompt = request.prompt + StageMessages.retrySuffix(lastProblem) }
            let raw: Data
            do {
                raw = try await reasoning.generateJSON(r)
            } catch let error as ProviderError
                where attempt == 0 && (error.message.contains("invalid JSON") || error.message.contains("no text"))
            {
                lastProblem = error.message
                continue
            }
            do {
                return try T.validated(from: raw)
            } catch {
                lastProblem = error.summary
            }
        }
        throw ProviderError(StageMessages.invalidTwice(label: request.label, problem: lastProblem))
    }

    // MARK: - Stage 1: understand

    public struct UnderstandInput: Sendable {
        public var direction: Direction
        /// Only `ownerGender` is read by the prompts.
        public var settings: Settings
        public var source: any LanguageProfile
        public var owner: any LanguageProfile
        public var target: any LanguageProfile
        public var contact: Contact?
        public var history: [HistoryEntry]
        public var text: String?
        public var audio: AudioInput?
        /// Use the stronger model.
        public var smart: Bool

        public init(
            direction: Direction, settings: Settings, source: any LanguageProfile, owner: any LanguageProfile,
            target: any LanguageProfile, contact: Contact?, history: [HistoryEntry], text: String?, audio: AudioInput?,
            smart: Bool = false
        ) {
            self.direction = direction
            self.settings = settings
            self.source = source
            self.owner = owner
            self.target = target
            self.contact = contact
            self.history = history
            self.text = text
            self.audio = audio
            self.smart = smart
        }
    }

    /// The intent of a message. Learner tokens are dropped when the message is in the owner's own
    /// language.
    public func understand(_ input: UnderstandInput) async throws -> Intent {
        let prompt = Prompts.understand(
            direction: input.direction, settings: input.settings, source: input.source, owner: input.owner,
            target: input.target, contact: input.contact, entries: input.history, text: input.text,
            hasAudio: input.audio != nil)
        var intent = try await generateValidated(
            Intent.self,
            StructuredRequest(
                system: prompt.system, prompt: prompt.prompt, audio: input.audio,
                schemaJSON: ModelSchema.intent.compactJSON, smart: input.smart, effort: options.understandEffort,
                label: "understand"))
        if input.source.code == input.owner.code { intent.tokens = [] }
        return intent
    }

    // MARK: - Stages 2 and 3: render

    public struct RenderInput: Sendable {
        public var intent: Intent
        /// Only `ownerGender` is read by the prompts.
        public var settings: Settings
        public var owner: any LanguageProfile
        public var target: any LanguageProfile
        public var contact: Contact?
        public var history: [HistoryEntry]
        /// The concrete tone (resolve "auto" with `ToneChoice.resolved(suggested:)` first).
        public var tone: ToneID
        public var register: Register
        /// Whose words these are: the owner for replies, else the intent's speaker.
        public var speakerGender: SpeakerGender
        /// For replies, the contact's name (the back-translation reads it as "you").
        public var recipientName: String?
        /// The voice put in the speech request.
        public var voice: String
        public var smart: Bool

        public init(
            intent: Intent, settings: Settings, owner: any LanguageProfile, target: any LanguageProfile,
            contact: Contact?, history: [HistoryEntry], tone: ToneID, register: Register,
            speakerGender: SpeakerGender, recipientName: String?, voice: String, smart: Bool = false
        ) {
            self.intent = intent
            self.settings = settings
            self.owner = owner
            self.target = target
            self.contact = contact
            self.history = history
            self.tone = tone
            self.register = register
            self.speakerGender = speakerGender
            self.recipientName = recipientName
            self.voice = voice
            self.smart = smart
        }
    }

    /// The text fields of a render.
    public struct RenderText: Sendable, Equatable, Codable {
        /// Canonical text to copy and send (trimmed).
        public var text: String
        public var textForSpeech: String
        /// Only for languages that need romanization, and only when the model gave one.
        public var romanization: String?
        public var backTranslation: String
        public var driftNotes: [String]
        public var choices: [String]
        public var alternates: [Render.Alternate]

        public init(
            text: String, textForSpeech: String, romanization: String?, backTranslation: String, driftNotes: [String],
            choices: [String], alternates: [Render.Alternate]
        ) {
            self.text = text
            self.textForSpeech = textForSpeech
            self.romanization = romanization
            self.backTranslation = backTranslation
            self.driftNotes = driftNotes
            self.choices = choices
            self.alternates = alternates
        }
    }

    /// The draft, then the back-translation and drift check in parallel with `speak`, which gets
    /// the speech request for the draft and returns whatever the caller needs (the app encodes and
    /// stores the audio; the server keeps the WAV). Throws when the draft fails or when cancelled;
    /// a failed check becomes a drift note, and `speak` handles its own failures.
    public func render<Voice: Sendable>(
        _ input: RenderInput, speak: @escaping @Sendable (SpeechRequest) async throws -> Voice
    ) async throws -> (RenderText, Voice) {
        let target = input.target
        let prompt = Prompts.render(
            intent: input.intent, settings: input.settings, owner: input.owner, target: target, contact: input.contact,
            entries: input.history, tone: input.tone, register: input.register, speakerGender: input.speakerGender)
        let draft = try await generateValidated(
            RenderDraft.self,
            StructuredRequest(
                system: prompt.system, prompt: prompt.prompt, schemaJSON: ModelSchema.render.compactJSON,
                smart: input.smart, effort: options.renderEffort, label: "render"))
        let spoken = Languages.prepareSpeechText(
            draft.textForSpeech.isEmpty ? draft.text : draft.textForSpeech, for: target)
        let textForSpeech = spoken.isEmpty ? draft.text : spoken

        async let check = backTranslateAndCheck(
            intent: input.intent, text: draft.text, tone: input.tone, register: input.register, owner: input.owner,
            target: target, recipientName: input.recipientName)
        async let voice = speak(
            SpeechRequest(
                text: textForSpeech, style: Tones.ttsStyle(for: input.tone, register: input.register), voice: input.voice,
                lang: target.code, tone: input.tone, register: input.register))
        let (checked, spokenResult) = try await (check, voice)
        try Task.checkCancellation()

        let romanization = JSString.trim(draft.romanization)
        let text = RenderText(
            text: JSString.trim(draft.text), textForSpeech: textForSpeech,
            romanization: target.needsRomanization && !romanization.isEmpty ? romanization : nil,
            backTranslation: checked.backTranslation, driftNotes: checked.driftNotes, choices: draft.choices,
            alternates: draft.alternates)
        return (text, spokenResult)
    }

    /// Speech for a render, as a WAV, or the reason there is none.
    public struct SpeechOutcome: Sendable, Equatable {
        public var wav: Data?
        /// User-facing wording when speech was wanted but failed.
        public var error: String?

        public init(wav: Data? = nil, error: String? = nil) {
            self.wav = wav
            self.error = error
        }
    }

    /// `render` with speech from `provider` (nil: no speech). Speech failures become
    /// `SpeechOutcome.error`; the render still succeeds.
    public func render(_ input: RenderInput, speech provider: (any SpeechProvider)?) async throws -> (RenderText, SpeechOutcome) {
        let describe = self.describe
        let maxCharacters = options.maxSpeechCharacters
        return try await render(input) { request -> SpeechOutcome in
            guard let provider else { return SpeechOutcome() }
            return try await Self.speak(request, with: provider, maxCharacters: maxCharacters, describe: describe)
        }
    }

    /// One speech call with the render's guard and wording. Throws only when cancelled.
    public static func speak(
        _ request: SpeechRequest, with provider: any SpeechProvider, maxCharacters: Int,
        describe: @Sendable (any Error) -> String = stageMessage
    ) async throws -> SpeechOutcome {
        if request.text.utf16.count > maxCharacters { return SpeechOutcome(error: StageMessages.ttsTooLong) }
        do {
            let wav = try await provider.synthesize(request)
            try Task.checkCancellation()
            return SpeechOutcome(wav: wav)
        } catch {
            if isCancellationError(error) { throw CancellationError() }
            return SpeechOutcome(error: StageMessages.speechFailed(describe(error)))
        }
    }

    /// Back-translation (sees only the rendered text) then the drift check. Never fails the render;
    /// throws only when cancelled.
    func backTranslateAndCheck(
        intent: Intent, text: String, tone: ToneID, register: Register, owner: any LanguageProfile,
        target: any LanguageProfile, recipientName: String?
    ) async throws -> (backTranslation: String, driftNotes: [String]) {
        if owner.code == target.code { return (text, []) }
        let backTranslation: String
        do {
            // This call sees ONLY the rendered text: no intent, no original.
            let p = Prompts.backTranslation(text: text, from: target, to: owner, recipientName: recipientName)
            backTranslation = try await generateValidated(
                BackTranslation.self,
                StructuredRequest(
                    system: p.system, prompt: p.prompt, schemaJSON: ModelSchema.backTranslation.compactJSON,
                    effort: options.checkEffort, label: "back-translation")
            ).backTranslation
        } catch {
            if isCancellationError(error) { throw CancellationError() }
            return ("", [StageMessages.backTranslationUnavailable(describe(error))])
        }
        do {
            let p = Prompts.drift(
                intent: intent, text: text, backTranslation: backTranslation, tone: tone, register: register,
                owner: owner, target: target)
            let drift = try await generateValidated(
                DriftCheck.self,
                StructuredRequest(
                    system: p.system, prompt: p.prompt, schemaJSON: ModelSchema.drift.compactJSON,
                    effort: options.checkEffort, label: "drift-check"))
            return (backTranslation, drift.driftNotes)
        } catch {
            if isCancellationError(error) { throw CancellationError() }
            return (backTranslation, [StageMessages.driftCheckUnavailable(describe(error))])
        }
    }
}
