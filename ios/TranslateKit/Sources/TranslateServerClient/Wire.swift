import Foundation
import TranslateCore

// The wire types of the Nuan server API (server/API.md, v1). Field names are the JSON keys.

/// "gemini" or "elevenlabs".
public enum ServerVoiceProvider: String, Codable, Sendable, CaseIterable, Hashable {
    case gemini
    case elevenlabs

    /// "Gemini" / "ElevenLabs".
    public var displayName: String {
        switch self {
        case .gemini: "Gemini"
        case .elevenlabs: "ElevenLabs"
        }
    }
}

// MARK: - Identity

public struct ChallengeResponse: Codable, Sendable, Equatable {
    public var challengeId: String
    public var nonce: Data
    public var expiresAt: Date

    public init(challengeId: String, nonce: Data, expiresAt: Date) {
        self.challengeId = challengeId
        self.nonce = nonce
        self.expiresAt = expiresAt
    }
}

/// App Attest and DeviceCheck evidence. Not produced yet (see `DeviceAttesting`).
public struct AttestationPayload: Codable, Sendable, Equatable {
    public var keyId: String?
    public var attestationObject: Data?
    public var assertion: Data?
    public var deviceCheckToken: Data?

    public init(keyId: String? = nil, attestationObject: Data? = nil, assertion: Data? = nil, deviceCheckToken: Data? = nil) {
        self.keyId = keyId
        self.attestationObject = attestationObject
        self.assertion = assertion
        self.deviceCheckToken = deviceCheckToken
    }
}

struct RegisterRequest: Codable, Sendable {
    var signingKey: Data
    var encryptionKey: Data
    var challengeId: String
    var signature: Data
    var attestation: AttestationPayload?
}

struct RegisterResponse: Codable, Sendable {
    var deviceId: String
    var plan: String
}

struct SessionRequest: Codable, Sendable {
    var deviceId: String
    var challengeId: String
    var signature: Data
    var attestation: AttestationPayload?
}

struct SessionResponse: Codable, Sendable {
    var token: String
    var expiresAt: Date
}

// MARK: - Me

/// `GET /v1/me`.
public struct DeviceStatus: Codable, Sendable, Equatable {
    public struct Allowance: Codable, Sendable, Equatable {
        public var limitUSD: Double
        public var spentUSD: Double
        public var heldUSD: Double
        /// "month".
        public var period: String
        public var periodStart: Date

        public init(limitUSD: Double, spentUSD: Double, heldUSD: Double, period: String, periodStart: Date) {
            self.limitUSD = limitUSD
            self.spentUSD = spentUSD
            self.heldUSD = heldUSD
            self.period = period
            self.periodStart = periodStart
        }

        /// Spent plus held, as a share of the limit (0...1).
        public var usedFraction: Double {
            guard limitUSD > 0 else { return 1 }
            return min(1, max(0, (spentUSD + heldUSD) / limitUSD))
        }
    }

    public struct Limits: Codable, Sendable, Equatable {
        public var maxConcurrentJobs: Int
        public var maxAudioSeconds: Double
        public var maxTextCharacters: Int
        public var maxHistoryEntries: Int
        public var maxJobRequestBytes: Int
        public var longPollMaxSeconds: Int
        public var resultTTLHours: Double

        public init(
            maxConcurrentJobs: Int = 3, maxAudioSeconds: Double = 600, maxTextCharacters: Int = 5000, maxHistoryEntries: Int = 6,
            maxJobRequestBytes: Int = 29_360_128, longPollMaxSeconds: Int = 30, resultTTLHours: Double = 24
        ) {
            self.maxConcurrentJobs = maxConcurrentJobs
            self.maxAudioSeconds = maxAudioSeconds
            self.maxTextCharacters = maxTextCharacters
            self.maxHistoryEntries = maxHistoryEntries
            self.maxJobRequestBytes = maxJobRequestBytes
            self.longPollMaxSeconds = longPollMaxSeconds
            self.resultTTLHours = resultTTLHours
        }
    }

    public var deviceId: String
    /// "standard" or "unlimited".
    public var plan: String
    /// Nil on the unlimited plan.
    public var allowance: Allowance?
    public var limits: Limits

    public init(deviceId: String, plan: String, allowance: Allowance?, limits: Limits) {
        self.deviceId = deviceId
        self.plan = plan
        self.allowance = allowance
        self.limits = limits
    }

    public var isUnlimited: Bool { plan == "unlimited" }
}

// MARK: - Voices

/// `GET /v1/voices`.
public struct VoiceCatalogResponse: Codable, Sendable, Equatable {
    public struct Language: Codable, Sendable, Equatable {
        public var code: String
        public var name: String
        public var nativeName: String

        public init(code: String, name: String, nativeName: String) {
            self.code = code
            self.name = name
            self.nativeName = nativeName
        }
    }

    public var languages: [Language]
    public var defaultVoice: VoiceChoice
    public var voices: [ServerVoice]

    public init(languages: [Language], defaultVoice: VoiceChoice, voices: [ServerVoice]) {
        self.languages = languages
        self.defaultVoice = defaultVoice
        self.voices = voices
    }
}

public struct ServerVoice: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var provider: ServerVoiceProvider
    public var voiceId: String
    public var label: String
    public var description: String?
    /// A by-ear hint ("male", "female"), not a gender.
    public var sound: String?
    /// Granted to this device only (for example the owner's own voice).
    public var granted: Bool
    /// Language code -> path of a pre-generated sample.
    public var samples: [String: String]

    public init(
        provider: ServerVoiceProvider, voiceId: String, label: String, description: String? = nil, sound: String? = nil,
        granted: Bool = false, samples: [String: String] = [:]
    ) {
        self.provider = provider
        self.voiceId = voiceId
        self.label = label
        self.description = description
        self.sound = sound
        self.granted = granted
        self.samples = samples
    }

    public var id: String { "\(provider.rawValue)/\(voiceId)" }
    public var choice: VoiceChoice { VoiceChoice(provider: provider, voiceId: voiceId) }
}

/// A voice to speak with.
public struct VoiceChoice: Codable, Sendable, Equatable, Hashable {
    public var provider: ServerVoiceProvider
    public var voiceId: String

    public init(provider: ServerVoiceProvider, voiceId: String) {
        self.provider = provider
        self.voiceId = voiceId
    }
}

// MARK: - Job inputs

public struct OwnerProfile: Codable, Sendable, Equatable {
    public var lang: String
    public var gender: SpeakerGender

    public init(lang: String, gender: SpeakerGender) {
        self.lang = lang
        self.gender = gender
    }
}

/// The person, without id, register and audio defaults.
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

    /// The profile of a saved person (empty optional fields are left out).
    public init(_ c: Contact) {
        func n(_ s: String) -> String? { s.isEmpty ? nil : s }
        self.init(
            name: c.name, lang: c.lang, gender: c.gender, relativeAge: c.relativeAge, relationship: n(c.relationship),
            origin: n(c.origin), notes: n(c.notes))
    }
}

public struct AudioUpload: Codable, Sendable, Equatable {
    public var mimeType: String
    public var data: Data

    public init(mimeType: String, data: Data) {
        self.mimeType = mimeType
        self.data = data
    }
}

public struct UnderstandJobInput: Codable, Sendable, Equatable {
    public var direction: Direction
    public var owner: OwnerProfile
    public var sourceLang: String
    public var targetLang: String
    public var text: String?
    public var audio: AudioUpload?
    public var contact: ContactProfile?
    public var history: [HistoryEntry]?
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
    public var direction: Direction
    public var owner: OwnerProfile
    public var targetLang: String
    public var intent: Intent
    public var contact: ContactProfile?
    public var history: [HistoryEntry]?
    public var tone: ToneChoice?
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

public enum JobKind: String, Codable, Sendable, Equatable {
    case understand
    case render
}

/// `POST /v1/jobs`. Exactly one of `understand` and `render` is set, matching `kind`.
public struct JobRequest: Codable, Sendable, Equatable {
    public var id: String
    public var kind: JobKind
    public var understand: UnderstandJobInput?
    public var render: RenderJobInput?

    public init(id: String, understand: UnderstandJobInput) {
        self.id = id
        kind = .understand
        self.understand = understand
        render = nil
    }

    public init(id: String, render: RenderJobInput) {
        self.id = id
        kind = .render
        understand = nil
        self.render = render
    }
}

// MARK: - Job status

public enum JobStatus: String, Codable, Sendable, Equatable {
    case running, succeeded, failed, lost, expired, acknowledged

    /// Succeeded or failed: there is a sealed result to open.
    public var hasResult: Bool { self == .succeeded || self == .failed }
}

public struct JobView: Codable, Sendable, Equatable {
    public struct SealedResult: Codable, Sendable, Equatable {
        public var encapsulatedKey: Data
        public var ciphertext: Data

        public init(encapsulatedKey: Data, ciphertext: Data) {
            self.encapsulatedKey = encapsulatedKey
            self.ciphertext = ciphertext
        }
    }

    /// Lower case as the server returns it (the HPKE associated data uses it exactly).
    public var id: String
    public var kind: JobKind
    public var status: JobStatus
    public var createdAt: Date
    public var finishedAt: Date?
    public var expiresAt: Date?
    public var errorCode: String?
    public var result: SealedResult?

    public init(
        id: String, kind: JobKind, status: JobStatus, createdAt: Date, finishedAt: Date? = nil, expiresAt: Date? = nil,
        errorCode: String? = nil, result: SealedResult? = nil
    ) {
        self.id = id
        self.kind = kind
        self.status = status
        self.createdAt = createdAt
        self.finishedAt = finishedAt
        self.expiresAt = expiresAt
        self.errorCode = errorCode
        self.result = result
    }
}

// MARK: - Results (the decrypted plaintext)

public struct JobResult: Codable, Sendable, Equatable {
    public struct ErrorDetail: Codable, Sendable, Equatable {
        public var code: String
        public var message: String

        public init(code: String, message: String) {
            self.code = code
            self.message = message
        }
    }

    /// "understand", "render" or "error".
    public var kind: String
    public var intent: Intent?
    public var render: RenderResult?
    public var audio: AudioResult?
    public var error: ErrorDetail?

    public init(
        kind: String, intent: Intent? = nil, render: RenderResult? = nil, audio: AudioResult? = nil, error: ErrorDetail? = nil
    ) {
        self.kind = kind
        self.intent = intent
        self.render = render
        self.audio = audio
        self.error = error
    }
}

public struct RenderResult: Codable, Sendable, Equatable {
    public struct VoiceUsed: Codable, Sendable, Equatable {
        public var provider: ServerVoiceProvider
        public var voiceId: String
        /// "Kore · Gemini".
        public var label: String

        public init(provider: ServerVoiceProvider, voiceId: String, label: String) {
            self.provider = provider
            self.voiceId = voiceId
            self.label = label
        }
    }

    public var targetLang: String
    public var tone: ToneID
    public var toneAuto: Bool
    public var register: Register
    public var text: String
    public var textForSpeech: String
    public var romanization: String?
    public var backTranslation: String
    public var driftNotes: [String]
    public var choices: [String]
    public var alternates: [Render.Alternate]
    public var audioError: String?
    public var voice: VoiceUsed?

    public init(
        targetLang: String, tone: ToneID, toneAuto: Bool, register: Register, text: String, textForSpeech: String,
        romanization: String?, backTranslation: String, driftNotes: [String], choices: [String], alternates: [Render.Alternate],
        audioError: String? = nil, voice: VoiceUsed? = nil
    ) {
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
        self.audioError = audioError
        self.voice = voice
    }
}

public struct AudioResult: Codable, Sendable, Equatable {
    /// "audio/wav".
    public var mimeType: String
    public var seconds: Double?
    public var data: Data

    public init(mimeType: String, seconds: Double?, data: Data) {
        self.mimeType = mimeType
        self.seconds = seconds
        self.data = data
    }
}

struct ErrorBody: Codable, Sendable {
    struct Detail: Codable, Sendable {
        var code: String
        var message: String
    }

    var error: Detail
}

/// JSON coding as the contract specifies: ISO 8601 dates, base64 data.
public enum WireJSON {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
