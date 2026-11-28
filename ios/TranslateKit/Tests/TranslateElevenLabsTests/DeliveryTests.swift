import Foundation
import Testing
import TranslateCore
@testable import TranslateElevenLabs

@Suite struct DeliveryTableTests {
    @Test func everyToneHasARow() {
        for tone in ToneID.allCases {
            let row = ElevenLabsDelivery.tones[tone]
            #expect(row != nil, "\(tone) has no delivery row")
            #expect(row.map { (0...1).contains($0.stability) } == true)
            #expect(row?.words.contains("[") == false && row?.words.contains("]") == false)
        }
    }

    @Test func leadingTags() {
        #expect(ElevenLabsDelivery.leadingTag(tone: .warm, register: .casual) == "[warm, gentle voice]")
        #expect(ElevenLabsDelivery.leadingTag(tone: .playful, register: .intimate) == "[playful, light voice]")
        #expect(ElevenLabsDelivery.leadingTag(tone: .direct, register: .polite) == "[clear, matter-of-fact voice, polite]")
        #expect(
            ElevenLabsDelivery.leadingTag(tone: .sincere, register: .formal)
                == "[sincere, heartfelt voice, polite and composed]")
        #expect(ElevenLabsDelivery.leadingTag(tone: nil, register: nil) == "[relaxed, conversational voice]")
    }

    @Test func stabilityFollowsTone() {
        func s(_ t: ToneID, _ r: Register = .casual, _ m: String = "eleven_v4") -> Double {
            ElevenLabsDelivery.stability(tone: t, register: r, model: m)
        }
        for steady in [ToneID.sincere, .direct] {
            for loose in [ToneID.playful, .excited] {
                #expect(s(steady) > s(.warm) && s(.warm) > s(loose))
            }
        }
        #expect(s(.warm) == 0.45)
        #expect(s(.warm, .polite) == 0.5)
        #expect(s(.sincere, .formal) == 0.7)
        #expect(s(.playful) == 0.3)
        // v3 models only accept 0 / 0.5 / 1.
        #expect(s(.playful, .casual, "eleven_v3") == 0.5)
        #expect(s(.sincere, .formal, "eleven_v3_conversational") == 0.5)
        for tone in ToneID.allCases {
            for reg in Register.allCases {
                #expect([0.0, 0.5, 1.0].contains(s(tone, reg, "eleven_v3")))
            }
        }
    }

    @Test func appTagsBecomeV4Tags() {
        let out = ElevenLabsDelivery.script(
            "ฮ่า <laugh> จริงเหรอ <SIGH> โอเค <short pause> แล้วเจอกัน <long pause> บาย <breath>",
            tone: .playful, register: .intimate)
        #expect(out == "[playful, light voice] ฮ่า [laughs] จริงเหรอ [sighs] โอเค [short pause] แล้วเจอกัน [long pause] บาย [breathes]")
        #expect(ElevenLabsDelivery.inlineTags.keys.sorted() == Languages.speechTags.sorted(), "every app tag is mapped")
    }

    @Test func malformedOrForeignBracketsNeverSurvive() {
        let cases: [(String, String)] = [
            ("I <3 you", "I 3 you"),
            ("so <laugh fun", "so laugh fun"),
            ("<script>hi</script>", "hi"),
            ("[warm] already tagged", "already tagged"),
            ("[[nested]] text", "text"),
            ("a [laughs b", "a laughs b"),
            ("end ]", "end"),
            ("x > y < z", "x y z"),
            ("\u{E000}0\u{E001} sneaky", "0 sneaky"),
            ("ok <laugh>.", "ok [laughs]."),
            ("", ""),
        ]
        for (input, body) in cases {
            let out = ElevenLabsDelivery.script(input, tone: .warm, register: .casual)
            let expected = body.isEmpty ? "[warm, gentle voice]" : "[warm, gentle voice] \(body)"
            #expect(out == expected, "\(input)")
        }
    }

    /// Whatever the text, the only bracketed spans are the leading tag and converted app tags, and
    /// there is no `<`, `>` or unbalanced bracket left.
    @Test func randomTextOnlyEverCarriesKnownTags() {
        var rng = SeededRandom(seed: 42)
        let pieces = ["<", ">", "[", "]", "<laugh>", "<sigh>", "[laughs]", "a", "ไทย", " ", "5555", "<b>", ".", "\u{E000}", "\u{E001}", "1"]
        let allowed = Set(ElevenLabsDelivery.inlineTags.values).union(
            ToneID.allCases.flatMap { t in Register.allCases.map { ElevenLabsDelivery.leadingTag(tone: t, register: $0) } })
        for _ in 0..<500 {
            let text = (0..<Int.random(in: 0...20, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
            let tone = ToneID.allCases.randomElement(using: &rng)!
            let reg = Register.allCases.randomElement(using: &rng)!
            let out = ElevenLabsDelivery.script(text, tone: tone, register: reg)
            #expect(!out.contains("<") && !out.contains(">") && !out.contains("\u{E000}") && !out.contains("\u{E001}"), "\(text)")
            #expect(out.hasPrefix(ElevenLabsDelivery.leadingTag(tone: tone, register: reg)))
            var depth = 0
            var current = ""
            for c in out {
                if c == "[" {
                    #expect(depth == 0, "nested bracket in \(out)")
                    depth += 1
                    current = "["
                } else if c == "]" {
                    #expect(depth == 1, "unbalanced bracket in \(out)")
                    depth = 0
                    current += "]"
                    #expect(allowed.contains(current), "unknown tag \(current) from \(text)")
                } else if depth == 1 {
                    current.append(c)
                }
            }
            #expect(depth == 0, "unclosed bracket in \(out)")
        }
    }
}

/// Deterministic generator for the property test.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct WordingTests {
    @Test func messagesMatchTheSpec() {
        #expect(ElevenLabsMessages.rejectedKey == "Your ElevenLabs API key was rejected. Update it in Settings.")
        #expect(ElevenLabsMessages.missingPermission("text_to_speech") == "Your ElevenLabs key doesn't have permission for this (text to speech).")
        #expect(ElevenLabsMessages.outOfCredits == "You're out of ElevenLabs credits for this month.")
        #expect(ElevenLabsMessages.voiceGone == "This voice is no longer in your ElevenLabs account. Pick another in Settings.")
        #expect(ElevenLabsMessages.missingKey == "Add your ElevenLabs API key in Settings to generate audio with ElevenLabs.")
        #expect(ElevenLabsMessages.missingVoice == "Pick an ElevenLabs voice in Settings.")
    }

    @Test func voiceIds() {
        #expect(ElevenLabsVoiceID.isValid("CwhRBWXzGAHq8TQ4Fs17"))
        #expect(!ElevenLabsVoiceID.isValid(""))
        #expect(!ElevenLabsVoiceID.isValid("a/b"))
        #expect(!ElevenLabsVoiceID.isValid("é1"))
    }
}
