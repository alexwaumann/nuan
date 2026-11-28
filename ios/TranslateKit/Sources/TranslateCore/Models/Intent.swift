import Foundation

// Stage 1 output (shared/src/index.ts `Intent`). Property order is the schema order: the prompts
// serialize these with `JSONValue(encoding:)`, which keeps declaration order.

/// One thing a message does.
public struct SpeechAct: Sendable, Codable, Hashable {
    public enum Kind: String, Sendable, Codable, CaseIterable, Hashable {
        case inform, ask, request, invite, apologize, thank, tease, complain, reassure, refuse, greet
        case expressFeeling = "express_feeling"
        case other
    }

    public var type: Kind
    /// What is being done, in the owner's language.
    public var content: String
    public var needsReply: Bool

    public init(type: Kind, content: String, needsReply: Bool) {
        self.type = type
        self.content = content
        self.needsReply = needsReply
    }
}

public struct Intent: Sendable, Codable, Hashable {
    /// Learner token: a word or short fixed expression.
    public struct Token: Sendable, Codable, Hashable {
        public var surface: String
        public var romanization: String
        public var gloss: String

        public init(surface: String, romanization: String, gloss: String) {
            self.surface = surface
            self.romanization = romanization
            self.gloss = gloss
        }
    }

    public struct Emotion: Sendable, Codable, Hashable {
        public var primary: String
        /// 1 (mild) to 3 (strong).
        public var intensity: Int
        /// What in the wording or the voice supports this reading.
        public var evidence: String

        public init(primary: String, intensity: Int, evidence: String) {
            self.primary = primary
            self.intensity = intensity
            self.evidence = evidence
        }
    }

    public enum Directness: String, Sendable, Codable, CaseIterable, Hashable {
        case direct, softened, indirect
    }

    public enum Sincerity: String, Sendable, Codable, CaseIterable, Hashable {
        case literal, playful, sarcastic, unclear
    }

    public struct Stance: Sendable, Codable, Hashable {
        public var register: Register
        public var directness: Directness
        public var sincerity: Sincerity

        public init(register: Register, directness: Directness, sincerity: Sincerity) {
            self.register = register
            self.directness = directness
            self.sincerity = sincerity
        }
    }

    public struct Ambiguity: Sendable, Codable, Hashable {
        public var span: String
        public var readings: [String]
        /// Index into `readings` of the reading used.
        public var chosen: Int

        public init(span: String, readings: [String], chosen: Int) {
            self.span = span
            self.readings = readings
            self.chosen = chosen
        }
    }

    public var sourceLang: String
    /// Verbatim transcript (or the original text) in the source language.
    public var transcript: String
    /// Word-level breakdown for languages the owner is learning; empty when not useful.
    public var tokens: [Token]
    /// One or two sentences: what the speaker means, in the owner's language.
    public var gist: String
    public var speechActs: [SpeechAct]
    public var emotion: Emotion
    public var stance: Stance
    /// Unsaid but meant.
    public var implied: [String]
    /// Particles, kinship terms, cultural cues worth knowing, in the owner's language.
    public var culturalNotes: [String]
    /// Things a reply rendering must keep (names, times, amounts, specific commitments).
    public var mustPreserve: [String]
    public var ambiguities: [Ambiguity]
    /// Deliberately bare translation into the owner's language, for contrast with the gist.
    public var literalTranslation: String
    /// Speaker gender as revealed by the message itself; "neutral" when not evident.
    public var speakerGender: SpeakerGender
    /// The tone preset that best matches the mood of the message; used when a render asks for "auto".
    /// Absent in intents stored before the field existed.
    public var suggestedTone: ToneID?
    /// 0...1.
    public var confidence: Double
    public var audioQualityNotes: String?

    public init(
        sourceLang: String,
        transcript: String,
        tokens: [Token] = [],
        gist: String,
        speechActs: [SpeechAct] = [],
        emotion: Emotion,
        stance: Stance,
        implied: [String] = [],
        culturalNotes: [String] = [],
        mustPreserve: [String] = [],
        ambiguities: [Ambiguity] = [],
        literalTranslation: String,
        speakerGender: SpeakerGender,
        suggestedTone: ToneID? = nil,
        confidence: Double,
        audioQualityNotes: String? = nil
    ) {
        self.sourceLang = sourceLang
        self.transcript = transcript
        self.tokens = tokens
        self.gist = gist
        self.speechActs = speechActs
        self.emotion = emotion
        self.stance = stance
        self.implied = implied
        self.culturalNotes = culturalNotes
        self.mustPreserve = mustPreserve
        self.ambiguities = ambiguities
        self.literalTranslation = literalTranslation
        self.speakerGender = speakerGender
        self.suggestedTone = suggestedTone
        self.confidence = confidence
        self.audioQualityNotes = audioQualityNotes
    }

    /// The intent with the patch's fields replaced (the user's edit).
    public func applying(_ patch: IntentPatch) -> Intent {
        var i = self
        if let v = patch.gist { i.gist = v }
        if let v = patch.speechActs { i.speechActs = v }
        if let v = patch.emotion { i.emotion = v }
        if let v = patch.stance { i.stance = v }
        if let v = patch.implied { i.implied = v }
        if let v = patch.mustPreserve { i.mustPreserve = v }
        return i
    }
}

/// Fields the user may edit before rendering; nil means unchanged.
public struct IntentPatch: Sendable, Codable, Hashable {
    public var gist: String?
    public var speechActs: [SpeechAct]?
    public var emotion: Intent.Emotion?
    public var stance: Intent.Stance?
    public var implied: [String]?
    public var mustPreserve: [String]?

    public init(
        gist: String? = nil,
        speechActs: [SpeechAct]? = nil,
        emotion: Intent.Emotion? = nil,
        stance: Intent.Stance? = nil,
        implied: [String]? = nil,
        mustPreserve: [String]? = nil
    ) {
        self.gist = gist
        self.speechActs = speechActs
        self.emotion = emotion
        self.stance = stance
        self.implied = implied
        self.mustPreserve = mustPreserve
    }

    public var isEmpty: Bool {
        gist == nil && speechActs == nil && emotion == nil && stance == nil && implied == nil && mustPreserve == nil
    }
}
