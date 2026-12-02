import Foundation

/// Thai.
public struct ThaiProfile: LanguageProfile {
    public init() {}

    public let code = "th"
    public let name = "Thai"
    public let nativeName = "ไทย"
    public let voiceSampleText = "วันนี้เป็นยังไงบ้าง เหนื่อยมั้ย คิดถึงนะ เดี๋ยวคืนนี้โทรหานะ"
    public let needsRomanization = true
    public let genderHint = "Thai replies use gendered politeness particles (ครับ / ค่ะ) and pronouns."

    public let understandingGuidance = """
        Reading Thai messages:
        - The speaker may be any gender (often female in this owner's chats). Infer gender ONLY from evidence in the message itself: particles (ครับ/คับ/ค้าบ/งับ male-leaning; ค่ะ/คะ/ค่า/คะ female), self-reference (ผม male; ฉัน/หนู/ดิฉัน female-leaning; เรา/เค้า neutral) and, for audio, the voice. Never assume; use "neutral" when unclear.
        - Sentence-final particles carry tone and are easy to flatten in translation. Explain them in culturalNotes rather than dropping them: นะ (softening/insisting gently), น้า/นะคะ (sweet, pleading), เนอะ (seeking agreement), อ่ะ/อะ (casual emphasis), จัง (so/really, affectionate), สิ (urging), หรอก (contradicting softly), ล่ะ, แหละ, เลย, มั้ย/ป่ะ (casual question), จ้ะ/จ้า (warm, affectionate yes).
        - Kinship and address terms (พี่, น้อง, เค้า, ตัวเอง, nicknames) signal relative age and closeness; explain what they imply about the relationship.
        - Chat conventions: 555 = laughter (more 5s = more laughing); elongated spellings (มากกกก, น้าาา) = emphasis or cuteness; ๆ repeats the previous word; คิดถึง = "miss (you)"; เดี๋ยว = "in a moment / soon"; casual spellings (ป่ะ for ไหม, มั้ย, เปล่า) are normal, not errors.
        - Regional Thai is normal, not broken Thai, especially from someone from the Northeast (Isan), the North or the South: e.g. Isan บ่ (not / question particle), เด้อ (like นะ), สิ + verb (will), ข่อย (I), แซ่บ (tasty); Northern เจ้า (polite particle), กา (question particle); Southern หรอย (tasty). When you see regional words, read them as meant and name the region in culturalNotes.
        - Indirectness is common: a polite hedge or a question may really be a request or a refusal. Put the unsaid meaning in "implied".
        - Transcribe Thai in normal Thai script with normal Thai spacing (spaces only between phrases/sentences, as Thai writers do).
        """

    public let tokenGuidance = """
        Tokens: split the Thai transcript into words/short fixed expressions as a learner would look them up (keep particles as their own tokens). For each: surface (Thai script), romanization (learner-style, readable without IPA training: e.g. "khít-thǔeng", "dĭao", "ná"; mark tones with accents where you can, consistently), and a short gloss in the owner's language (for particles, say what they do, e.g. "soft softening particle").
        """

    public let speechGuidance = """
        textForSpeech is read verbatim by a Thai TTS voice. Convert chat conventions to spoken form: 555 / 5555 / อิอิ → <laugh>; elongated spellings → normal spelling (มากกกก → มาก, น้าาา → น้า); remove emoji; spell out anything that would be read oddly. Allowed inline tags only: <laugh>, <sigh>, <breath>, <short pause>, <long pause>. Keep the same particles and words otherwise — it must say the same thing as `text`.
        """

    private static func registerGuide(_ r: Register) -> String {
        switch r {
        case .intimate:
            "INTIMATE: like talking to a partner or very close friend. Short, soft, playful spelling is fine (เค้า/ตัวเอง where it fits the relationship). No polite particles at all."
        case .casual:
            "CASUAL (default): like texting someone you are close to. Everyday spoken Thai, not textbook Thai. Contractions and chat spelling that real people use are fine (อ่ะ, ป่ะ, มั้ย, แป๊บ, เดี๋ยว). Do NOT end sentences with a full polite particle."
        case .polite:
            "POLITE: friendly but respectful, e.g. someone you know less well or a bit older. Polite particles are appropriate here."
        case .formal:
            "FORMAL: respectful/service register (strangers, elders, business). Full polite particles, no slang, no chat spelling."
        }
    }

    private static func speakerRules(_ ctx: RenderContext) -> String {
        let close = ctx.register == .casual || ctx.register == .intimate
        switch ctx.speakerGender {
        case .male:
            return [
                "The speaker is MALE. Every particle and self-reference must be one a Thai man would use.",
                close
                    ? "Do NOT end sentences with full ครับ: between people who are close it sounds formal and distant. Get warmth from soft sentence-final particles chosen to fit the tone: นะ, น้า, เนอะ, อ่ะ, เลย, จัง, สิ, ล่ะ, หรอก (whichever a native speaker would actually use in this sentence; do not stack them). The casual male spellings คับ / ค้าบ / งับ may be used sparingly — at most once per message, and only where they sound natural and friendly (e.g. a cheerful closing), never as a reflex on every sentence."
                    : "Use ครับ as the polite particle (never ค่ะ/คะ). It may close sentences or the message, but do not attach it to every clause.",
                "Self-reference: drop the pronoun wherever a Thai speaker naturally would (Thai is pro-drop; most casual sentences have no 'I'). When one is needed: เรา for casual/intimate closeness, ผม for polite/formal or when a slightly more masculine/respectful feel fits. Use พี่ (if he is older than the contact) or the contact's nickname/น้อง (if she/he is younger) when the contact's relative age makes kinship terms natural — Thai speakers often refer to themselves as พี่ when talking to someone younger.",
            ].joined(separator: "\n")
        case .female:
            return [
                "The speaker is FEMALE. Use female particles and self-reference only.",
                close
                    ? "Avoid stiff full ค่ะ on every sentence; warmth comes from soft particles (นะ, น้า, เนอะ, อ่ะ, จัง). Casual spellings คะ/ค่า/คับ-style variants (e.g. ค่า, งับ) only where natural."
                    : "Use ค่ะ (statements) / คะ (questions, and after นะ → นะคะ) as polite particles.",
                "Self-reference: drop pronouns where natural; otherwise เรา (casual), ฉัน/หนู/พี่ by relationship; เค้า in intimate register.",
            ].joined(separator: "\n")
        case .neutral:
            return "Speaker gender is unknown: prefer gender-neutral constructions (drop pronouns, use เรา, avoid ครับ/ค่ะ) unless the register demands a polite particle."
        }
    }

    private static func contactRules(_ ctx: RenderContext) -> String {
        guard let c = ctx.contact else {
            return "No contact profile: assume a friendly peer the speaker is on good terms with."
        }
        let age: String =
            switch c.relativeAge {
            case .older: "The contact is OLDER than the speaker: address them as พี่ (or พี่ + nickname) where Thai speakers would."
            case .younger: "The contact is YOUNGER than the speaker: address them as น้อง or by nickname; the speaker may refer to himself as พี่ when natural."
            case .peer: "The contact is a peer: nickname or เธอ/ตัวเอง (intimate) as fits; no kinship term needed."
            case .unknown: "Relative age unknown: avoid kinship terms unless the message already implies them; use the nickname or drop the address term."
            }
        return "\(age) Address them by their name/nickname \"\(c.name)\" only where a Thai speaker naturally would (not in every sentence)."
    }

    public func renderGuidance(_ ctx: RenderContext) -> String {
        [
            "Write the way a native Thai speaker actually texts in this situation — natural, idiomatic, NOT a word-for-word translation. Restructure freely; keep the meaning, feelings and every mustPreserve item.",
            Self.registerGuide(ctx.register),
            Self.speakerRules(ctx),
            Self.contactRules(ctx),
            "Pro-drop drops pronouns, not meaning: when 'with you'/'together' matters, keep it naturally (ด้วยกัน, กับ + name/address term).",
            "Use normal Thai spacing in `text` (no spaces between words inside a phrase; a space between phrases/sentences as Thai writers do). Never insert word separators.",
            "Chat conventions are allowed in `text` where they fit the tone (555 for laughing, one elongated word for cuteness, an emoji if the tone calls for it) — don't overdo it.",
            "Romanization: learner-style, readable without IPA (e.g. 'khít-thǔeng gan ná'), tones marked with accents consistently.",
        ].joined(separator: "\n\n")
    }

    // MARK: Live

    public let liveStrings = LiveStrings(
        intro: "เครื่องนี้ช่วยแปลให้เราคุยกันได้ กดปุ่มค้างไว้แล้วพูด พูดจบแล้วปล่อย คำแปลจะขึ้นที่อีกฝั่ง",
        holdToTalk: "กดค้างไว้แล้วพูด", listening: "กำลังฟัง…", translating: "กำลังแปล…",
        otherIsTalking: "อีกฝั่งกำลังพูด…", heard: "ได้ยินว่า", didntCatch: "ไม่ได้ยินชัด ลองพูดอีกครั้งนะ",
        holdLonger: "กดปุ่มค้างไว้ระหว่างพูดนะ", failed: "แปลไม่สำเร็จ ลองอีกครั้งนะ", readAloud: "อ่านออกเสียง",
        playAgain: "ฟังอีกครั้ง")

    /// The render rules cut down to what a spoken turn needs: male/female speech, the register,
    /// and how to address the listener (warmer with เรา and the name than with ผม).
    public func liveGuidance(_ ctx: LiveRenderContext) -> String {
        var lines = ["Spoken Thai, the way a native speaker would say it out loud in this situation."]
        switch ctx.register {
        case .intimate?: lines.append("Intimate: like talking to a partner; soft and warm, no polite particles.")
        case .casual?: lines.append("Casual: everyday spoken Thai between people who are close; no full polite particle at the end of sentences.")
        case .polite?: lines.append("Polite: friendly but respectful; polite particles are right here.")
        case .formal?: lines.append("Formal: respectful, full polite particles, no slang.")
        case nil: lines.append("Match the speaker's own formality as heard in the audio.")
        }
        switch ctx.speakerGender {
        case .male:
            lines.append("The speaker is a man: male speech only (never ค่ะ/คะ/ดิฉัน).")
            lines.append(
                ctx.isClose
                    ? "Drop the pronoun where Thai would; when one is needed use เรา, not ผม. No ครับ on every sentence between people this close; warmth comes from soft particles (นะ, น้า, เนอะ, อ่ะ, จัง) where a native speaker would use them."
                    : "Use ครับ as the polite particle, not on every clause; ผม when a pronoun is needed.")
        case .female:
            lines.append("The speaker is a woman: female speech only (never ครับ/ผม).")
            lines.append(
                ctx.isClose
                    ? "Drop the pronoun where Thai would; otherwise เรา. Soft particles (นะ, จ้ะ, อ่ะ, จัง) rather than ค่ะ on every sentence."
                    : "Use ค่ะ (statements) and คะ (questions) as polite particles; ฉัน when a pronoun is needed.")
        case .neutral:
            lines.append("Speaker gender unknown: avoid gendered particles and pronouns (drop pronouns or use เรา).")
        }
        let name = ctx.listenerName.map { "\"\($0)\"" }
        switch ctx.listenerAge {
        case .older:
            lines.append("The listener is older: call them พี่\(name.map { " or พี่ + \($0)" } ?? "") where Thai speakers would.")
        case .younger:
            lines.append("The listener is younger: call them \(name ?? "น้อง") or น้อง; the speaker may call themself พี่.")
        case .peer:
            lines.append(
                name.map { "Address the listener as \($0) where Thai speakers naturally use the name instead of \"you\"; otherwise drop it." }
                    ?? "Drop the address term, or use the listener's name if it was said.")
        case .unknown:
            lines.append("No kinship terms; drop the address term\(ctx.isClose ? "" : ", or use คุณ").")
        }
        lines.append("Normal Thai script and spacing; no romanization, no emoji, no 555.")
        return lines.joined(separator: "\n")
    }

    /// 555… (not part of a number) and อิอิ… -> " <laugh> "; a Thai character repeated 3+ times -> once.
    public func normalizeForSpeech(_ text: String) -> String {
        var u = Array(text.utf16)
        u = SpeechScan.replaceThaiFives(u)
        u = SpeechScan.replaceThaiHihi(u)
        u = SpeechScan.collapseRepeatedThai(u)
        return String(decoding: u, as: UTF16.self)
    }
}
