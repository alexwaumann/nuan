import Foundation
import TranslateCore

/// How a reply is delivered by ElevenLabs v4/v3: one leading audio tag for the tone and formality,
/// the app's inline speech tags (`Languages.speechTags`) turned into v4 audio tags, and a
/// `stability` per tone. v4 has no style field and no SSML; square-bracket tags steer delivery.
///
/// The whole mapping is this one table plus `script(_:)`; see ElevenLabsDeliveryTests.
public enum ElevenLabsDelivery {
    public struct ToneDelivery: Sendable, Equatable {
        /// Words inside the leading tag, e.g. "warm, gentle voice".
        public var words: String
        /// 0 (expressive, varies more) ... 1 (steady, monotone).
        public var stability: Double
    }

    /// One row per tone. Sincere, direct and reassuring are steadier; playful and excited looser.
    public static let tones: [ToneID: ToneDelivery] = [
        .warm: ToneDelivery(words: "warm, gentle voice", stability: 0.45),
        .chill: ToneDelivery(words: "relaxed, easygoing voice", stability: 0.45),
        .excited: ToneDelivery(words: "excited, upbeat voice", stability: 0.3),
        .playful: ToneDelivery(words: "playful, light voice", stability: 0.3),
        .affectionate: ToneDelivery(words: "soft, tender voice", stability: 0.4),
        .sincere: ToneDelivery(words: "sincere, heartfelt voice", stability: 0.6),
        .reassuring: ToneDelivery(words: "calm, soothing voice", stability: 0.55),
        .direct: ToneDelivery(words: "clear, matter-of-fact voice", stability: 0.6),
    ]

    /// Voice samples and requests without a tone.
    public static let neutral = ToneDelivery(words: "relaxed, conversational voice", stability: 0.5)

    /// Added to the tag and to stability for the more careful registers.
    static func registerAdjustment(_ register: Register?) -> (words: String?, stability: Double) {
        switch register {
        case .formal: ("polite and composed", 0.1)
        case .polite: ("polite", 0.05)
        case .intimate, .casual, nil: (nil, 0)
        }
    }

    /// The app's inline tags and their v4 audio tags.
    public static let inlineTags: [String: String] = [
        "<laugh>": "[laughs]",
        "<sigh>": "[sighs]",
        "<breath>": "[breathes]",
        "<short pause>": "[short pause]",
        "<long pause>": "[long pause]",
    ]

    public static let similarityBoost = 0.75

    /// The leading tag, e.g. "[warm, gentle voice]" or "[sincere, heartfelt voice, polite and composed]".
    public static func leadingTag(tone: ToneID?, register: Register?) -> String {
        let base = tone.flatMap { tones[$0] } ?? neutral
        let extra = registerAdjustment(register).words
        return "[\(base.words)\(extra.map { ", \($0)" } ?? "")]"
    }

    /// Stability for the tone and register, rounded to two decimals and kept in 0...1. eleven_v3
    /// models only take 0, 0.5 or 1, so their value snaps to the nearest of those.
    public static func stability(tone: ToneID?, register: Register?, model: String) -> Double {
        let base = (tone.flatMap { tones[$0] } ?? neutral).stability
        let value = min(1, max(0, base + registerAdjustment(register).stability))
        if model.hasPrefix("eleven_v3") {
            return [0.0, 0.5, 1.0].min { abs($0 - value) < abs($1 - value) }!
        }
        return (value * 100).rounded() / 100
    }

    /// The text sent to ElevenLabs: the leading tag, then `text` with the app's tags converted.
    ///
    /// Brackets can never leak as spoken words or open a tag of their own: any `[...]` or `<...>`
    /// already in the text is removed (an allowed app tag is converted first), and a stray `[`, `]`,
    /// `<` or `>` left over is removed too. Only the tags this function inserts remain.
    public static func script(_ text: String, tone: ToneID?, register: Register?) -> String {
        let body = convertTags(text)
        let tag = leadingTag(tone: tone, register: register)
        return body.isEmpty ? tag : "\(tag) \(body)"
    }

    /// Converts the app's tags to v4 tags and strips every other bracket.
    static func convertTags(_ text: String) -> String {
        // Placeholders keep the converted tags out of the bracket clean-up.
        let marks = Array(inlineTags.keys.sorted())
        var s = ""
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if c == "<", let close = text[i...].firstIndex(of: ">") {
                let tag = text[i...close].lowercased()
                if let n = marks.firstIndex(of: tag) {
                    s.append(" \u{E000}\(n)\u{E001} ")
                } else {
                    s.append(" ")
                }
                i = text.index(after: close)
                continue
            }
            if c == "[", let close = text[i...].firstIndex(of: "]") {
                s.append(" ")
                i = text.index(after: close)
                continue
            }
            if c == "<" || c == ">" || c == "[" || c == "]" || c == "\u{E000}" || c == "\u{E001}" {
                s.append(" ")
            } else {
                s.append(c)
            }
            i = text.index(after: i)
        }
        for (n, key) in marks.enumerated() {
            s = s.replacingOccurrences(of: "\u{E000}\(n)\u{E001}", with: inlineTags[key]!)
        }
        // Collapse the spaces left behind (not newlines) and tidy space before punctuation.
        s = s.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: " ([,.!?;:…])", with: "$1", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
