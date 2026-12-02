import Foundation

// Live conversation: two people talking face to face over one phone, one turn at a time. Each turn
// is one model call that returns what was heard and what it means in the listener's language. The
// app sends structured inputs; the prompt is built here and on the server, never on the phone.

/// Who is talking in a live turn.
public enum LiveSpeaker: String, Sendable, Codable, CaseIterable, Hashable {
    /// The phone's owner.
    case owner
    /// The person across the table.
    case other

    /// The other one.
    public var opposite: LiveSpeaker { self == .owner ? .other : .owner }
}

/// The person across the table, as the live prompt needs them: a saved person, or someone new
/// described by a few quick choices (then `name` is nil).
public struct LivePerson: Sendable, Codable, Hashable {
    public var name: String?
    /// The language they speak.
    public var lang: String
    public var gender: SpeakerGender
    /// Their age relative to the owner.
    public var relativeAge: RelativeAge
    public var relationship: String?
    public var origin: String?
    public var notes: String?

    public init(
        name: String? = nil, lang: String, gender: SpeakerGender, relativeAge: RelativeAge, relationship: String? = nil,
        origin: String? = nil, notes: String? = nil
    ) {
        self.name = name
        self.lang = lang
        self.gender = gender
        self.relativeAge = relativeAge
        self.relationship = relationship
        self.origin = origin
        self.notes = notes
    }

    /// A saved person (empty optional fields are left out).
    public init(_ c: Contact) {
        func n(_ s: String) -> String? {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        self.init(
            name: n(c.name), lang: c.lang, gender: c.gender, relativeAge: c.relativeAge, relationship: n(c.relationship),
            origin: n(c.origin), notes: n(c.notes))
    }
}

/// One earlier turn of the conversation, given to the model as context.
public struct LiveContextTurn: Sendable, Codable, Hashable {
    public var speaker: LiveSpeaker
    /// What was heard, in the speaker's language.
    public var transcript: String
    /// What it was interpreted as, in the listener's language.
    public var translation: String

    public init(speaker: LiveSpeaker, transcript: String, translation: String) {
        self.speaker = speaker
        self.transcript = transcript
        self.translation = translation
    }
}

/// What a target language's live guidance needs to know about the turn.
public struct LiveRenderContext: Sendable, Hashable {
    public var speakerGender: SpeakerGender
    public var listenerGender: SpeakerGender
    /// The listener's name when known (the owner has none in the prompt; someone new neither).
    public var listenerName: String?
    /// The listener's age relative to the speaker.
    public var listenerAge: RelativeAge
    /// The formality to write in; nil keeps the speaker's own formality as heard (the other
    /// person's words).
    public var register: Register?
    /// The relationship, from the owner's side ("girlfriend"), when known.
    public var relationship: String?
    /// Where the listener is from and/or lives (free text), when known: only the other person has
    /// one. Languages with regional standards (Spanish) pick their variety from it.
    public var listenerOrigin: String?

    public init(
        speakerGender: SpeakerGender, listenerGender: SpeakerGender, listenerName: String?, listenerAge: RelativeAge,
        register: Register?, relationship: String?, listenerOrigin: String? = nil
    ) {
        self.speakerGender = speakerGender
        self.listenerGender = listenerGender
        self.listenerName = listenerName
        self.listenerAge = listenerAge
        self.register = register
        self.relationship = relationship
        self.listenerOrigin = listenerOrigin
    }

    /// Close registers: no polite particles between these two. Nil (as heard) counts as close.
    public var isClose: Bool { register.map { $0 == .casual || $0 == .intimate } ?? true }
}

/// The model's answer for one live turn.
public struct LiveTurnOutput: ModelOutput, Codable, Hashable {
    /// What was said, verbatim, in the speaker's language. Empty when there was no intelligible speech.
    public var transcript: String
    /// What the speaker means, in the listener's language. Empty when the transcript is empty.
    public var translation: String

    public init(transcript: String, translation: String) {
        self.transcript = transcript
        self.translation = translation
    }

    public static let validationShape: ValidationShape = .object([
        .init("transcript", .string()),
        .init("translation", .string()),
    ])

    /// The response schema, as compact JSON (`StructuredRequest.schemaJSON`). Kept in code rather
    /// than with the frozen `ModelSchema` resources, which the golden files pin.
    public static let schemaJSON = Data(
        #"{"type":"object","properties":{"transcript":{"type":"string"},"translation":{"type":"string"}},"required":["transcript","translation"],"additionalProperties":false}"#
            .utf8)

    /// True when nothing intelligible was heard.
    public var isEmpty: Bool {
        transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// The few lines a live conversation shows to each side, in that side's language.
public struct LiveStrings: Sendable, Hashable {
    /// Shown on a side before the first turn: what the phone does.
    public var intro: String
    public var holdToTalk: String
    public var listening: String
    public var translating: String
    /// On a side whose button is locked because the other side is talking.
    public var otherIsTalking: String
    /// Label above what the phone heard this side say.
    public var heard: String
    /// Nothing intelligible was heard.
    public var didntCatch: String
    /// The button was let go almost at once.
    public var holdLonger: String
    /// The turn could not be translated.
    public var failed: String
    /// The voice switch.
    public var readAloud: String
    public var playAgain: String

    public init(
        intro: String, holdToTalk: String, listening: String, translating: String, otherIsTalking: String, heard: String,
        didntCatch: String, holdLonger: String, failed: String, readAloud: String, playAgain: String
    ) {
        self.intro = intro
        self.holdToTalk = holdToTalk
        self.listening = listening
        self.translating = translating
        self.otherIsTalking = otherIsTalking
        self.heard = heard
        self.didntCatch = didntCatch
        self.holdLonger = holdLonger
        self.failed = failed
        self.readAloud = readAloud
        self.playAgain = playAgain
    }

    /// The strings for a language code (English when the language is unknown).
    public static func forLanguage(_ code: String) -> LiveStrings {
        (Languages.get(code) ?? EnglishProfile()).liveStrings
    }
}

/// Limits of a live turn shared by the app and the server.
public enum LiveLimits {
    /// Longest turn, in seconds. The app stops recording here; the server refuses longer audio.
    public static let maxTurnSeconds: Double = 60
    /// Earlier turns sent as context.
    public static let maxContextTurns = 6
    /// Longest transcript or translation of a context turn, in characters.
    public static let maxContextCharacters = 1000
    /// Holds shorter than this are not sent (the button was tapped, not held).
    public static let minTurnSeconds: Double = 0.4
}
