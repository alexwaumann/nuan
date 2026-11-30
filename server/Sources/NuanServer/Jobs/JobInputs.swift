import Foundation
import TranslateCore
import Vapor

// The structured job inputs the phone sends (never prompts; the server builds those).

/// The owner of the phone, as the prompts need it.
public struct OwnerProfile: Codable, Sendable, Equatable {
    /// The owner's own language ("en").
    public var lang: String
    public var gender: SpeakerGender

    public init(lang: String, gender: SpeakerGender) {
        self.lang = lang
        self.gender = gender
    }
}

/// The person on the other side of the conversation.
public struct ContactProfile: Codable, Sendable, Equatable {
    public var name: String
    public var lang: String
    public var gender: SpeakerGender
    public var relativeAge: RelativeAge
    public var relationship: String?
    public var origin: String?
    public var notes: String?

    public init(
        name: String, lang: String, gender: SpeakerGender, relativeAge: RelativeAge, relationship: String? = nil,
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

    /// As the prompts take it. The register default is not read by the prompts.
    var contact: Contact {
        Contact(
            id: "contact", name: name, lang: lang, gender: gender, relativeAge: relativeAge,
            relationship: relationship ?? "", origin: origin ?? "", defaultRegister: .casual, notes: notes ?? "")
    }
}

/// Audio sent inline, base64.
public struct AudioUpload: Codable, Sendable, Equatable {
    /// "audio/mp4" (m4a), "audio/ogg" (Ogg Opus or Vorbis) or "audio/wav".
    public var mimeType: String
    public var data: Data

    public init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }
}

/// A voice the render should speak with.
public struct VoiceChoice: Codable, Sendable, Equatable {
    public var provider: VoiceProviderID
    public var voiceId: String

    public init(provider: VoiceProviderID, voiceId: String) {
        self.provider = provider
        self.voiceId = voiceId
    }
}

public struct UnderstandJobInput: Codable, Sendable, Equatable {
    /// "understand": someone else's message, explained to the owner. "reply": the owner's own draft.
    public var direction: Direction
    public var owner: OwnerProfile
    /// The message's language.
    public var sourceLang: String
    /// The language it will be explained in ("understand") or rendered into later ("reply").
    public var targetLang: String
    public var text: String?
    public var audio: AudioUpload?
    public var contact: ContactProfile?
    /// Recent messages with this contact, oldest first.
    public var history: [HistoryEntry]?
    /// Use the stronger model (costs more).
    public var smart: Bool?

    public init(
        direction: Direction, owner: OwnerProfile, sourceLang: String, targetLang: String, text: String? = nil,
        audio: AudioUpload? = nil, contact: ContactProfile? = nil, history: [HistoryEntry]? = nil, smart: Bool? = nil
    ) {
        self.direction = direction
        self.owner = owner
        self.sourceLang = sourceLang
        self.targetLang = targetLang
        self.text = text
        self.audio = audio
        self.contact = contact
        self.history = history
        self.smart = smart
    }
}

public struct RenderJobInput: Codable, Sendable, Equatable {
    /// "reply": the owner speaks. "understand": re-rendering someone else's message keeps their voice.
    public var direction: Direction
    public var owner: OwnerProfile
    public var targetLang: String
    /// The intent from an understand job, possibly edited on the phone.
    public var intent: Intent
    public var contact: ContactProfile?
    public var history: [HistoryEntry]?
    /// Default "auto" (the intent's suggested tone).
    public var tone: ToneChoice?
    /// The formality to write in (the phone resolves the contact and settings defaults).
    public var register: Register
    /// Nil: no audio.
    public var speech: VoiceChoice?
    public var smart: Bool?

    public init(
        direction: Direction, owner: OwnerProfile, targetLang: String, intent: Intent, contact: ContactProfile? = nil,
        history: [HistoryEntry]? = nil, tone: ToneChoice? = nil, register: Register, speech: VoiceChoice? = nil,
        smart: Bool? = nil
    ) {
        self.direction = direction
        self.owner = owner
        self.targetLang = targetLang
        self.intent = intent
        self.contact = contact
        self.history = history
        self.tone = tone
        self.register = register
        self.speech = speech
        self.smart = smart
    }
}

public struct CreateJobRequest: Content, Sendable, Equatable {
    /// A UUID the phone generated. Resubmitting the same id returns the existing job.
    public var id: String
    public var kind: JobKind
    public var understand: UnderstandJobInput?
    public var render: RenderJobInput?

    public init(id: String, kind: JobKind, understand: UnderstandJobInput? = nil, render: RenderJobInput? = nil) {
        self.id = id
        self.kind = kind
        self.understand = understand
        self.render = render
    }
}

// MARK: - Results (encrypted before they are stored)

/// The plaintext of a sealed result.
public struct ResultEnvelope: Codable, Sendable, Equatable {
    /// "understand", "render" or "error".
    public var kind: String
    public var intent: Intent?
    public var render: RenderResultBody?
    /// The render's speech, when there is any.
    public var audio: AudioResult?
    public var error: ErrorDetail?

    public struct ErrorDetail: Codable, Sendable, Equatable {
        public var code: String
        /// User-facing wording.
        public var message: String
    }
}

public struct RenderResultBody: Codable, Sendable, Equatable {
    public var targetLang: String
    /// The tone used (never "auto").
    public var tone: ToneID
    /// True when the tone came from the intent's suggestion.
    public var toneAuto: Bool
    public var register: Register
    public var text: String
    public var textForSpeech: String
    public var romanization: String?
    public var backTranslation: String
    public var driftNotes: [String]
    public var choices: [String]
    public var alternates: [Render.Alternate]
    /// Why there is no audio although speech was asked for.
    public var audioError: String?
    /// Who voiced the audio.
    public var voice: VoiceUsed?

    public struct VoiceUsed: Codable, Sendable, Equatable {
        public var provider: VoiceProviderID
        public var voiceId: String
        /// "Kore · Gemini".
        public var label: String
    }
}

public struct AudioResult: Codable, Sendable, Equatable {
    /// "audio/wav" (16-bit PCM mono, 24 kHz).
    public var mimeType: String
    public var seconds: Double?
    public var data: Data
}
