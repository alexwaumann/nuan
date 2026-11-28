import Foundation

/// English (server/src/languages/en.ts).
public struct EnglishProfile: LanguageProfile {
    public init() {}

    public let code = "en"
    public let name = "English"
    public let nativeName = "English"
    public let voiceSampleText = "Hey, how was your day? I've been thinking about you. I'll call you tonight."
    public let needsRomanization = false

    public let understandingGuidance = """
        Reading English messages: notice hedges ("kind of", "maybe"), intensifiers, sarcasm markers, emoji and punctuation as tone evidence; "haha/lol" signal laughter or softening. Infer speaker gender only from evidence in the message (or the voice); use "neutral" otherwise.
        """

    public let tokenGuidance = "Tokens are rarely useful for English; return an empty array unless the owner is learning English."

    public let speechGuidance = """
        textForSpeech is read verbatim by a TTS voice. Convert chat conventions to spoken form: haha/lol/lmao → <laugh>; elongated spellings → normal (sooo → so); remove emoji; expand abbreviations that would be read oddly. Allowed inline tags only: <laugh>, <sigh>, <breath>, <short pause>, <long pause>.
        """

    private static func registerGuide(_ r: Register) -> String {
        switch r {
        case .intimate: "INTIMATE: how you'd text a partner or very close friend — short, affectionate, pet names only if the intent implies them."
        case .casual: "CASUAL: relaxed, conversational texting; contractions, everyday words, light punctuation."
        case .polite: "POLITE: friendly but a bit more careful; full sentences, no slang."
        case .formal: "FORMAL: courteous and complete; no slang, no emoji."
        }
    }

    public func renderGuidance(_ ctx: RenderContext) -> String {
        [
            "Write natural, conversational English that a native speaker would actually send — same intent, feelings and tone, not a literal translation. Keep every mustPreserve item.",
            Self.registerGuide(ctx.register),
            ctx.contact.map { "Address the contact as \"\($0.name)\" only where natural." } ?? "",
        ]
        .filter { !$0.isEmpty }
        .joined(separator: "\n\n")
    }

    /// `/\b(?:ha){2,}h?\b|\blo+l\b|\blmao\b/gi` -> " <laugh> ", then `/([a-z])\1{2,}/gi` -> "$1"
    /// (ASCII word boundaries and case folding, as in JavaScript without the `u` flag).
    public func normalizeForSpeech(_ text: String) -> String {
        let laughs = SpeechScan.replaceEnglishLaughs(Array(text.utf16))
        return String(decoding: SpeechScan.collapseRepeatedASCIILetters(laughs), as: UTF16.self)
    }
}
