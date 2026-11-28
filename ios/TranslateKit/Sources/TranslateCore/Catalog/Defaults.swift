import Foundation

/// How unset message and render options are resolved (server/src/defaults.ts and web replyDefaults.ts).
public enum Defaults {
    /// Source/target language for a new message when not given. "understand": their language ->
    /// the owner's; "reply": the owner's -> theirs. The contact's language beats `settings.otherLang`.
    public static func langs(
        direction: Direction,
        settings: Settings,
        contactLang: String?,
        sourceLang: String? = nil,
        targetLang: String? = nil
    ) -> (sourceLang: String, targetLang: String) {
        let theirs = contactLang ?? settings.otherLang
        let mine = settings.ownerLang
        let (defSource, defTarget) = direction == .understand ? (theirs, mine) : (mine, theirs)
        return (sourceLang ?? defSource, targetLang ?? defTarget)
    }

    /// Register for a render: explicit request > contact default > settings default.
    public static func register(requested: Register?, contactDefault: Register?, settings: Settings) -> Register {
        requested ?? contactDefault ?? settings.defaultRegister
    }

    /// Whether a render gets a voice version: explicit request > contact default > settings default.
    public static func wantAudio(requested: Bool?, contactDefault: Bool?, settings: Settings) -> Bool {
        requested ?? contactDefault ?? settings.defaultWantAudio
    }

    /// Tone is chosen per message; when none is given it is "auto". No contact or app-wide default.
    public static func tone(requested: ToneChoice?) -> ToneChoice {
        requested ?? .auto
    }
}

/// Starting values for a reply's controls (compose and a message's re-render controls).
/// Tone always starts on "auto"; formality and the voice version come from the person when there
/// is one, else from the settings.
public struct ReplyDefaults: Sendable, Hashable {
    public var tone: ToneChoice
    public var register: Register
    public var wantAudio: Bool

    public init(tone: ToneChoice, register: Register, wantAudio: Bool) {
        self.tone = tone
        self.register = register
        self.wantAudio = wantAudio
    }

    public init(contact: Contact?, settings: Settings) {
        self.init(
            contactRegister: contact?.defaultRegister, contactWantAudio: contact?.defaultWantAudio,
            settingsRegister: settings.defaultRegister, settingsWantAudio: settings.defaultWantAudio)
    }

    public init(contactRegister: Register?, contactWantAudio: Bool?, settingsRegister: Register, settingsWantAudio: Bool) {
        tone = .auto
        register = contactRegister ?? settingsRegister
        wantAudio = contactWantAudio ?? settingsWantAudio
    }
}
