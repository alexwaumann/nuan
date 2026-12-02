import Foundation

/// Everything a render prompt knows about who is speaking to whom.
public struct RenderContext: Sendable, Hashable {
    /// Gender of the person whose words are being rendered (the owner, for replies).
    public var speakerGender: SpeakerGender
    public var register: Register
    public var tone: ToneID
    public var contact: Contact?

    public init(speakerGender: SpeakerGender, register: Register, tone: ToneID, contact: Contact?) {
        self.speakerGender = speakerGender
        self.register = register
        self.tone = tone
        self.contact = contact
    }
}

/// One type per language. Adding a language means adding a profile and
/// listing it in `Languages.all`; no other code may special-case a language.
public protocol LanguageProfile: Sendable {
    var code: String { get }
    var name: String { get }
    var nativeName: String { get }
    /// Non-Latin scripts get learner romanization (tokens, renders).
    var needsRomanization: Bool { get }
    /// How to read messages in this language: particles, cues, chat conventions.
    var understandingGuidance: String { get }
    /// How to break text in this language into learner tokens and romanize them.
    var tokenGuidance: String { get }
    /// How to turn chat-style text in this language into a spoken-form TTS script.
    var speechGuidance: String { get }
    /// A short, natural sentence used to audition TTS voices in this language.
    var voiceSampleText: String { get }
    /// How to write natural messages in this language for the given speaker/register/tone.
    func renderGuidance(_ ctx: RenderContext) -> String
    /// Deterministic clean-up applied to the model's speech text (chat conventions the model missed).
    func normalizeForSpeech(_ text: String) -> String
    /// Short rules for interpreting a live, spoken turn into this language (kept brief: the live
    /// call must stay fast).
    func liveGuidance(_ ctx: LiveRenderContext) -> String
    /// What a live conversation shows to the person who speaks this language.
    var liveStrings: LiveStrings { get }
}

extension LanguageProfile {
    public var info: LanguageInfo { LanguageInfo(code: code, name: name, nativeName: nativeName) }
}

/// Thrown by `Languages.require`.
public struct UnsupportedLanguageError: Error, LocalizedError, Sendable, Equatable {
    public var code: String
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Registry of supported languages.
public enum Languages {
    public static let all: [any LanguageProfile] = [EnglishProfile(), ThaiProfile()]

    /// The inline tags speech text may contain.
    public static let speechTags = ["<laugh>", "<sigh>", "<breath>", "<short pause>", "<long pause>"]

    /// Exact code first, then the lowercased base of a region tag ("th-TH" -> "th").
    public static func get(_ code: String) -> (any LanguageProfile)? {
        if let p = all.first(where: { $0.code == code }) { return p }
        let base = String(code.split(separator: "-", omittingEmptySubsequences: false).first ?? "").lowercased()
        return all.first { $0.code == base }
    }

    public static func require(_ code: String) throws(UnsupportedLanguageError) -> any LanguageProfile {
        guard let p = get(code) else {
            throw UnsupportedLanguageError(
                code: code,
                message: "Unsupported language \"\(code)\". Supported: \(all.map(\.code).joined(separator: ", "))")
        }
        return p
    }

    public static func list() -> [LanguageInfo] { all.map(\.info) }

    /// Final speech-text clean-up: the profile's conventions, then anything that is not an allowed
    /// tag becomes a space, emoji (Extended_Pictographic, VS16, ZWJ) are removed, runs of spaces/tabs
    /// collapse to one space, and the ends are trimmed (JavaScript `trim`).
    public static func prepareSpeechText(_ text: String, for profile: any LanguageProfile) -> String {
        var s = profile.normalizeForSpeech(text)
        s = SpeechScan.replaceTags(s, allowed: speechTags)
        s = SpeechScan.removeEmoji(s)
        s = SpeechScan.collapseSpacesAndTabs(s)
        return JSString.trim(s)
    }
}
