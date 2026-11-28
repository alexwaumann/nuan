import Foundation

// Messages, renders and render requests (shared/src/index.ts). `connectorId` is dropped; decoding
// TypeScript JSON that still has it ignores it. Nullable TypeScript fields encode as `null`,
// optional ones are omitted when nil, as JSON.stringify does.

public struct RenderRequest: Sendable, Codable, Hashable {
    public var targetLang: String
    public var tone: ToneChoice
    /// Overrides the contact's default register when set.
    public var register: Register?
    /// When nil: the contact's `defaultWantAudio`, else the settings default.
    public var wantAudio: Bool?
    /// Use the stronger reasoning model. Defaults to false when absent.
    public var smart: Bool

    public init(targetLang: String, tone: ToneChoice, register: Register? = nil, wantAudio: Bool? = nil, smart: Bool = false) {
        self.targetLang = targetLang
        self.tone = tone
        self.register = register
        self.wantAudio = wantAudio
        self.smart = smart
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        targetLang = try c.decode(String.self, forKey: .targetLang)
        tone = try c.decode(ToneChoice.self, forKey: .tone)
        register = try c.decodeIfPresent(Register.self, forKey: .register)
        wantAudio = try c.decodeIfPresent(Bool.self, forKey: .wantAudio)
        smart = try c.decodeIfPresent(Bool.self, forKey: .smart) ?? false
    }
}

public struct Render: Sendable, Codable, Hashable, Identifiable {
    public struct Alternate: Sendable, Codable, Hashable {
        public var label: String
        public var text: String

        public init(label: String, text: String) {
            self.label = label
            self.text = text
        }
    }

    public var id: String
    public var messageId: String
    public var targetLang: String
    /// The tone actually used (never "auto").
    public var tone: ToneID
    /// True when the tone was picked automatically from the message's mood.
    public var toneAuto: Bool?
    public var register: Register
    /// Canonical text to copy and send.
    public var text: String
    /// Variant for speech: chat conventions turned into spoken form, inline tags like <laugh>.
    public var textForSpeech: String
    public var romanization: String?
    /// Back-translation into the owner's language, from a separate call that sees only `text`.
    public var backTranslation: String
    /// Where the back-translation drifts from the intent; empty when faithful.
    public var driftNotes: [String]
    /// Why specific wording was chosen.
    public var choices: [String]
    public var alternates: [Alternate]
    /// Media ids; nil when audio was not requested or failed.
    public var audioMediaId: String?
    /// MP4 "audio card" (still image + audio) for apps that cannot attach audio files.
    public var videoCardMediaId: String?
    public var audioError: String?
    /// Who voiced the audio, e.g. "Roger · ElevenLabs" or "Achird · Gemini". iOS only; nil when
    /// there is no audio and for renders made before it was recorded.
    public var audioVoice: String?
    /// ISO 8601 with milliseconds, UTC (`Timestamp`).
    public var createdAt: String

    public init(
        id: String,
        messageId: String,
        targetLang: String,
        tone: ToneID,
        toneAuto: Bool? = nil,
        register: Register,
        text: String,
        textForSpeech: String,
        romanization: String? = nil,
        backTranslation: String,
        driftNotes: [String] = [],
        choices: [String] = [],
        alternates: [Alternate] = [],
        audioMediaId: String? = nil,
        videoCardMediaId: String? = nil,
        audioError: String? = nil,
        audioVoice: String? = nil,
        createdAt: String
    ) {
        self.id = id
        self.messageId = messageId
        self.targetLang = targetLang
        self.tone = tone
        self.toneAuto = toneAuto
        self.register = register
        self.text = text
        self.textForSpeech = textForSpeech
        self.romanization = romanization
        self.backTranslation = backTranslation
        self.driftNotes = driftNotes
        self.choices = choices
        self.alternates = alternates
        self.audioMediaId = audioMediaId
        self.videoCardMediaId = videoCardMediaId
        self.audioError = audioError
        self.audioVoice = audioVoice
        self.createdAt = createdAt
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(messageId, forKey: .messageId)
        try c.encode(targetLang, forKey: .targetLang)
        try c.encode(tone, forKey: .tone)
        try c.encodeIfPresent(toneAuto, forKey: .toneAuto)
        try c.encode(register, forKey: .register)
        try c.encode(text, forKey: .text)
        try c.encode(textForSpeech, forKey: .textForSpeech)
        try c.encodeIfPresent(romanization, forKey: .romanization)
        try c.encode(backTranslation, forKey: .backTranslation)
        try c.encode(driftNotes, forKey: .driftNotes)
        try c.encode(choices, forKey: .choices)
        try c.encode(alternates, forKey: .alternates)
        try c.encode(audioMediaId, forKey: .audioMediaId)  // nullable: null when nil
        try c.encode(videoCardMediaId, forKey: .videoCardMediaId)
        try c.encodeIfPresent(audioError, forKey: .audioError)
        try c.encodeIfPresent(audioVoice, forKey: .audioVoice)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

public struct Message: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var contactId: String?
    public var direction: Direction
    public var sourceLang: String
    public var targetLang: String
    public var inputKind: InputKind
    public var inputText: String?
    /// Normalized source audio, when the input was audio or video.
    public var audioMediaId: String?
    public var status: MessageStatus
    public var error: String?
    public var intent: Intent?
    /// True once the user has edited the intent.
    public var intentEdited: Bool
    /// Oldest first.
    public var renders: [Render]
    /// ISO 8601 with milliseconds, UTC (`Timestamp`).
    public var createdAt: String

    public init(
        id: String,
        contactId: String? = nil,
        direction: Direction,
        sourceLang: String,
        targetLang: String,
        inputKind: InputKind,
        inputText: String? = nil,
        audioMediaId: String? = nil,
        status: MessageStatus,
        error: String? = nil,
        intent: Intent? = nil,
        intentEdited: Bool = false,
        renders: [Render] = [],
        createdAt: String
    ) {
        self.id = id
        self.contactId = contactId
        self.direction = direction
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.inputKind = inputKind
        self.inputText = inputText
        self.audioMediaId = audioMediaId
        self.status = status
        self.error = error
        self.intent = intent
        self.intentEdited = intentEdited
        self.renders = renders
        self.createdAt = createdAt
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(contactId, forKey: .contactId)
        try c.encode(direction, forKey: .direction)
        try c.encode(sourceLang, forKey: .sourceLang)
        try c.encode(targetLang, forKey: .targetLang)
        try c.encode(inputKind, forKey: .inputKind)
        try c.encode(inputText, forKey: .inputText)
        try c.encode(audioMediaId, forKey: .audioMediaId)
        try c.encode(status, forKey: .status)
        try c.encode(error, forKey: .error)
        try c.encode(intent, forKey: .intent)
        try c.encode(intentEdited, forKey: .intentEdited)
        try c.encode(renders, forKey: .renders)
        try c.encode(createdAt, forKey: .createdAt)
    }
}

/// A new message as the UI or share extension asks for it (TypeScript `CreateMessageBody`, minus
/// the HTTP transport). Media input travels separately as a file.
public struct CreateMessageInput: Sendable, Codable, Hashable {
    public var direction: Direction
    /// Default: `Defaults.langs`.
    public var sourceLang: String?
    public var targetLang: String?
    public var contactId: String?
    public var text: String?
    /// For replies: render automatically once the intent is ready (unless `confirmIntentFirst`).
    /// Defaults to "auto".
    public var tone: ToneChoice?
    /// Default: the contact's `defaultRegister`, else the settings default.
    public var register: Register?
    /// Default: the contact's `defaultWantAudio`, else the settings default.
    public var wantAudio: Bool?

    public init(
        direction: Direction,
        sourceLang: String? = nil,
        targetLang: String? = nil,
        contactId: String? = nil,
        text: String? = nil,
        tone: ToneChoice? = nil,
        register: Register? = nil,
        wantAudio: Bool? = nil
    ) {
        self.direction = direction
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.contactId = contactId
        self.text = text
        self.tone = tone
        self.register = register
        self.wantAudio = wantAudio
    }
}

/// Timestamps as the TypeScript code writes them: `new Date().toISOString()`,
/// e.g. "2026-01-01T10:00:00.000Z". They sort lexicographically.
public enum Timestamp {
    public static func string(from date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt))
    }

    public static func now() -> String { string(from: Date()) }

    /// Parses ISO 8601 with or without fractional seconds.
    public static func date(from string: String) -> Date? {
        if let d = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .gmt).parse(string) { return d }
        return try? Date.ISO8601FormatStyle(timeZone: .gmt).parse(string)
    }
}
