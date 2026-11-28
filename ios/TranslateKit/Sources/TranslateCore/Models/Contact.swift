import Foundation

/// A person the owner talks to.
public struct Contact: Sendable, Codable, Hashable, Identifiable {
    public var id: String
    public var name: String
    /// Language this person writes/speaks to the owner in.
    public var lang: String
    public var gender: SpeakerGender
    public var relativeAge: RelativeAge
    public var relationship: String
    /// Free text: where this person is from and/or lives. Used to read regional wording; "" when unknown.
    public var origin: String
    public var defaultRegister: Register
    /// Whether replies to this person get a voice version unless the message says otherwise.
    public var defaultWantAudio: Bool
    public var notes: String

    /// Values for fields added after the first release, used when stored JSON lacks them
    /// (server `CONTACT_FIELD_DEFAULTS`).
    public static let fieldDefaults = (origin: "", defaultWantAudio: true)

    public init(
        id: String,
        name: String,
        lang: String,
        gender: SpeakerGender,
        relativeAge: RelativeAge,
        relationship: String = "",
        origin: String = Contact.fieldDefaults.origin,
        defaultRegister: Register,
        defaultWantAudio: Bool = Contact.fieldDefaults.defaultWantAudio,
        notes: String = ""
    ) {
        self.id = id
        self.name = name
        self.lang = lang
        self.gender = gender
        self.relativeAge = relativeAge
        self.relationship = relationship
        self.origin = origin
        self.defaultRegister = defaultRegister
        self.defaultWantAudio = defaultWantAudio
        self.notes = notes
    }

    public init(id: String, _ input: ContactInput) {
        self.init(
            id: id, name: input.name, lang: input.lang, gender: input.gender, relativeAge: input.relativeAge,
            relationship: input.relationship, origin: input.origin, defaultRegister: input.defaultRegister,
            defaultWantAudio: input.defaultWantAudio, notes: input.notes)
    }

    /// Fills `origin` and `defaultWantAudio` from `fieldDefaults` when absent; unknown keys
    /// (e.g. a removed `defaultTone`) are ignored.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(String.self, forKey: .id)
        self.init(id: id, try ContactInput(from: decoder))
    }

    /// Everything but the id.
    public var input: ContactInput {
        ContactInput(
            name: name, lang: lang, gender: gender, relativeAge: relativeAge, relationship: relationship, origin: origin,
            defaultRegister: defaultRegister, defaultWantAudio: defaultWantAudio, notes: notes)
    }
}

/// A contact without its id (create/update form).
public struct ContactInput: Sendable, Codable, Hashable {
    public var name: String
    public var lang: String
    public var gender: SpeakerGender
    public var relativeAge: RelativeAge
    public var relationship: String
    public var origin: String
    public var defaultRegister: Register
    public var defaultWantAudio: Bool
    public var notes: String

    public init(
        name: String,
        lang: String,
        gender: SpeakerGender,
        relativeAge: RelativeAge,
        relationship: String = "",
        origin: String = Contact.fieldDefaults.origin,
        defaultRegister: Register,
        defaultWantAudio: Bool = Contact.fieldDefaults.defaultWantAudio,
        notes: String = ""
    ) {
        self.name = name
        self.lang = lang
        self.gender = gender
        self.relativeAge = relativeAge
        self.relationship = relationship
        self.origin = origin
        self.defaultRegister = defaultRegister
        self.defaultWantAudio = defaultWantAudio
        self.notes = notes
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        lang = try c.decode(String.self, forKey: .lang)
        gender = try c.decode(SpeakerGender.self, forKey: .gender)
        relativeAge = try c.decode(RelativeAge.self, forKey: .relativeAge)
        relationship = try c.decode(String.self, forKey: .relationship)
        origin = try c.decodeIfPresent(String.self, forKey: .origin) ?? Contact.fieldDefaults.origin
        defaultRegister = try c.decode(Register.self, forKey: .defaultRegister)
        defaultWantAudio = try c.decodeIfPresent(Bool.self, forKey: .defaultWantAudio) ?? Contact.fieldDefaults.defaultWantAudio
        notes = try c.decode(String.self, forKey: .notes)
    }
}

/// App-wide settings (stored in the database).
public struct Settings: Sendable, Codable, Hashable {
    /// The owner's own language; gists and notes are written in it.
    public var ownerLang: String
    /// Default language of the people the owner talks to.
    public var otherLang: String
    public var ownerGender: SpeakerGender
    /// Formality when no contact is selected.
    public var defaultRegister: Register
    /// Whether replies get a voice version when no contact is selected.
    public var defaultWantAudio: Bool
    public var voice: String
    /// false = run straight through to a render; true = stop after the intent for review.
    public var confirmIntentFirst: Bool
    /// Media older than this many days is deleted; 0 keeps everything.
    public var retentionDays: Int

    /// Settings of a new install (server `DEFAULT_SETTINGS`).
    public static let defaults = Settings(
        ownerLang: "en",
        otherLang: "th",
        ownerGender: .male,
        defaultRegister: .casual,
        defaultWantAudio: true,
        voice: Voices.defaultVoice,
        confirmIntentFirst: false,
        retentionDays: 7
    )

    public init(
        ownerLang: String,
        otherLang: String,
        ownerGender: SpeakerGender,
        defaultRegister: Register,
        defaultWantAudio: Bool,
        voice: String,
        confirmIntentFirst: Bool,
        retentionDays: Int
    ) {
        self.ownerLang = ownerLang
        self.otherLang = otherLang
        self.ownerGender = ownerGender
        self.defaultRegister = defaultRegister
        self.defaultWantAudio = defaultWantAudio
        self.voice = voice
        self.confirmIntentFirst = confirmIntentFirst
        self.retentionDays = retentionDays
    }

    /// Missing keys take their value from `Settings.defaults` (the server merges stored settings
    /// over the defaults). Wrong types or values still throw; a store falls back to `defaults` then.
    /// A negative `retentionDays` throws, as the server schema rejects it.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings.defaults
        ownerLang = try c.decodeIfPresent(String.self, forKey: .ownerLang) ?? d.ownerLang
        otherLang = try c.decodeIfPresent(String.self, forKey: .otherLang) ?? d.otherLang
        ownerGender = try c.decodeIfPresent(SpeakerGender.self, forKey: .ownerGender) ?? d.ownerGender
        defaultRegister = try c.decodeIfPresent(Register.self, forKey: .defaultRegister) ?? d.defaultRegister
        defaultWantAudio = try c.decodeIfPresent(Bool.self, forKey: .defaultWantAudio) ?? d.defaultWantAudio
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? d.voice
        confirmIntentFirst = try c.decodeIfPresent(Bool.self, forKey: .confirmIntentFirst) ?? d.confirmIntentFirst
        retentionDays = try c.decodeIfPresent(Int.self, forKey: .retentionDays) ?? d.retentionDays
        if retentionDays < 0 {
            throw DecodingError.dataCorruptedError(forKey: .retentionDays, in: c, debugDescription: "retentionDays must be >= 0")
        }
        if ownerLang.count < 2 || otherLang.count < 2 {
            throw DecodingError.dataCorruptedError(forKey: .ownerLang, in: c, debugDescription: "language codes need at least 2 characters")
        }
    }
}

/// A tone as the UI lists it.
public struct TonePreset: Sendable, Codable, Hashable, Identifiable {
    public var id: ToneID
    public var label: String
    public var description: String
    public var emoji: String

    public init(id: ToneID, label: String, description: String, emoji: String) {
        self.id = id
        self.label = label
        self.description = description
        self.emoji = emoji
    }
}

/// A supported language as the UI lists it.
public struct LanguageInfo: Sendable, Codable, Hashable, Identifiable {
    public var code: String
    public var name: String
    public var nativeName: String
    public var id: String { code }

    public init(code: String, name: String, nativeName: String) {
        self.code = code
        self.name = name
        self.nativeName = nativeName
    }
}
