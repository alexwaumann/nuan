import Foundation
import TranslateCore

/// Realistic sample values for previews and UI tests in the app and the share extension.
public enum PreviewData {
    // MARK: Settings and contacts

    public static let settings = Settings.defaults

    public static let nok = Contact(
        id: "c_nok", name: "Nok", lang: "th", gender: .female, relativeAge: .younger, relationship: "girlfriend",
        origin: "Khon Kaen, lives in Bangkok", defaultRegister: .intimate, defaultWantAudio: true,
        notes: "Calls me ที่รัก. Likes it when I try Thai.")

    public static let pBoy = Contact(
        id: "c_boy", name: "P' Boy", lang: "th", gender: .male, relativeAge: .older, relationship: "landlord",
        origin: "Chiang Mai", defaultRegister: .polite, defaultWantAudio: false)

    public static let mae = Contact(
        id: "c_mae", name: "Khun Mae", lang: "th", gender: .female, relativeAge: .older, relationship: "Nok's mother",
        defaultRegister: .formal, defaultWantAudio: true)

    public static let contacts = [nok, pBoy, mae]

    public static let languages = Languages.list()

    // MARK: Intents

    /// Nok's voice message: tired after work, asking whether the owner is coming to dinner.
    public static let thaiVoiceIntent = Intent(
        sourceLang: "th",
        transcript: "ที่รัก วันนี้เหนื่อยมากเลยอะ งานเยอะสุดๆ เย็นนี้มากินข้าวด้วยกันไหม คิดถึงนะ",
        tokens: [
            .init(surface: "ที่รัก", romanization: "thîi rák", gloss: "darling"),
            .init(surface: "วันนี้", romanization: "wan níi", gloss: "today"),
            .init(surface: "เหนื่อย", romanization: "nùeai", gloss: "tired"),
            .init(surface: "มากเลย", romanization: "mâak loei", gloss: "so much"),
            .init(surface: "อะ", romanization: "à", gloss: "(casual particle, softens)"),
            .init(surface: "งานเยอะ", romanization: "ngaan yóe", gloss: "lots of work"),
            .init(surface: "สุดๆ", romanization: "sùt sùt", gloss: "extremely"),
            .init(surface: "เย็นนี้", romanization: "yen níi", gloss: "this evening"),
            .init(surface: "กินข้าว", romanization: "kin khâao", gloss: "eat (a meal)"),
            .init(surface: "ด้วยกัน", romanization: "dûai kan", gloss: "together"),
            .init(surface: "ไหม", romanization: "mǎi", gloss: "(question particle)"),
            .init(surface: "คิดถึง", romanization: "khít thǔeng", gloss: "miss (someone)"),
            .init(surface: "นะ", romanization: "ná", gloss: "(softening particle)"),
        ],
        gist: "She's worn out after a very busy day and wants you to come over for dinner tonight. She misses you.",
        speechActs: [
            SpeechAct(type: .expressFeeling, content: "She's exhausted from a heavy workday", needsReply: false),
            SpeechAct(type: .invite, content: "Dinner together this evening", needsReply: true),
            SpeechAct(type: .expressFeeling, content: "She misses you", needsReply: false),
        ],
        emotion: .init(primary: "tired but affectionate", intensity: 2, evidence: "Sighing tone, “เหนื่อยมากเลยอะ”, ends softly with “คิดถึงนะ”."),
        stance: .init(register: .intimate, directness: .softened, sincerity: .literal),
        implied: ["She'd like some comfort tonight, not just a meal.", "A quick yes would make her happy."],
        culturalNotes: [
            "“ที่รัก” (darling) is the usual pet name between partners.",
            "“นะ” at the end softens the line and makes it sound warm, not demanding.",
        ],
        mustPreserve: [],
        ambiguities: [
            .init(span: "มากินข้าว", readings: ["Come over to eat (at her place)", "Come out to eat (somewhere)"], chosen: 0)
        ],
        literalTranslation: "Darling, today tired very much. Work a lot extremely. This evening come eat rice together? Miss, you know.",
        speakerGender: .female,
        suggestedTone: .affectionate,
        confidence: 0.86,
        audioQualityNotes: "Some background traffic; speech is clear.")

    /// The same message, read with low confidence and poor audio.
    public static let lowConfidenceIntent: Intent = {
        var i = thaiVoiceIntent
        i.confidence = 0.42
        i.stance.sincerity = .unclear
        i.audioQualityNotes = "Loud music in the background; a few words were hard to hear."
        return i
    }()

    /// The owner's own reply, typed in English.
    public static let replyIntent = Intent(
        sourceLang: "en",
        transcript: "Yes! I'll be there at 7, I'll bring mango sticky rice. Rest a bit before I come",
        tokens: [],
        gist: "You'll come for dinner at 7, bring mango sticky rice, and want her to rest before you arrive.",
        speechActs: [
            SpeechAct(type: .inform, content: "You'll be there at 7", needsReply: false),
            SpeechAct(type: .inform, content: "You'll bring mango sticky rice", needsReply: false),
            SpeechAct(type: .request, content: "Rest a little before you arrive", needsReply: false),
        ],
        emotion: .init(primary: "caring", intensity: 2, evidence: "Quick, happy yes and concern for her rest."),
        stance: .init(register: .intimate, directness: .direct, sincerity: .literal),
        implied: ["You noticed she's tired and want to look after her."],
        culturalNotes: [],
        mustPreserve: ["7 pm", "mango sticky rice"],
        ambiguities: [],
        literalTranslation: "",
        speakerGender: .male,
        suggestedTone: .affectionate,
        confidence: 0.93)

    // MARK: Renders

    /// The reply in Thai, with romanization, drift notes, alternates and audio.
    public static let replyRender = Render(
        id: "r_8f2c1a9d",
        messageId: "m_reply",
        targetLang: "th",
        tone: .affectionate,
        toneAuto: true,
        register: .intimate,
        text: "ได้เลยจ้า เดี๋ยวหนึ่งทุ่มไปหานะ จะซื้อข้าวเหนียวมะม่วงไปฝาก พักผ่อนก่อนนะที่รัก",
        textForSpeech: "ได้เลยจ้า เดี๋ยวหนึ่งทุ่มไปหานะ จะซื้อข้าวเหนียวมะม่วงไปฝาก พักผ่อนก่อนนะที่รัก",
        romanization: "dâai loei jâa, dǐao nùeng thûm pai hǎa ná, jà súe khâao nǐao má-mûang pai fàak, phák phòn kòn ná thîi rák",
        backTranslation: "Sure thing, dear. I'll come see you at seven, and I'll pick up mango sticky rice for you. Rest first, darling.",
        driftNotes: ["“ซื้อ … ไปฝาก” adds that you'll buy it on the way; you only said you'd bring it."],
        choices: [
            "“หนึ่งทุ่ม” is how 7 pm is said in everyday Thai.",
            "“จ้า” and “ที่รัก” keep it sweet and intimate.",
        ],
        alternates: [
            .init(label: "Shorter", text: "ได้จ้า หนึ่งทุ่มเจอกัน เอาข้าวเหนียวมะม่วงไปด้วย พักก่อนนะ"),
            .init(label: "More playful", text: "ไปแน่นอนจ้า หนึ่งทุ่มตรง! มีข้าวเหนียวมะม่วงเป็นของขวัญ งีบรอก่อนนะคนเก่ง"),
        ],
        audioMediaId: "a_reply",
        videoCardMediaId: "v_reply",
        createdAt: "2026-11-27T09:41:00.000Z")

    /// A plain render: chosen tone, no audio, nothing to warn about.
    public static let plainRender = Render(
        id: "r_1b7e4410",
        messageId: "m_reply",
        targetLang: "th",
        tone: .sincere,
        toneAuto: false,
        register: .polite,
        text: "ขอบคุณมากครับ พรุ่งนี้ผมจะโอนค่าเช่าให้ก่อนเที่ยงนะครับ",
        textForSpeech: "ขอบคุณมากครับ พรุ่งนี้ผมจะโอนค่าเช่าให้ก่อนเที่ยงนะครับ",
        romanization: "khàwp khun mâak khráp, phrûng níi phǒm jà oon khâa châo hâi kòn thîang ná khráp",
        backTranslation: "Thank you very much. I'll transfer the rent to you before noon tomorrow.",
        createdAt: "2026-11-26T15:10:00.000Z")

    /// A render whose voice version failed.
    public static let audioFailedRender: Render = {
        var r = plainRender
        r.id = "r_c0ffee12"
        r.audioMediaId = nil
        r.audioError = "The speech service is busy. Try again in a minute."
        return r
    }()

    // MARK: Messages

    public static let understoodVoiceMessage = Message(
        id: "m_voice", contactId: nok.id, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio,
        audioMediaId: "a_src", status: .ready, intent: thaiVoiceIntent, createdAt: "2026-11-27T09:30:00.000Z")

    public static let editedVoiceMessage: Message = {
        var m = understoodVoiceMessage
        m.intentEdited = true
        m.intent = lowConfidenceIntent
        return m
    }()

    public static let readyReply = Message(
        id: "m_reply", contactId: nok.id, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text,
        inputText: replyIntent.transcript, status: .ready, intent: replyIntent, renders: [replyRender],
        createdAt: "2026-11-27T09:40:00.000Z")

    /// Stage 1 running on a voice message.
    public static let understandingVoiceMessage = Message(
        id: "m_working", contactId: nok.id, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio,
        audioMediaId: "a_src2", status: .understanding, createdAt: "2026-11-27T09:45:00.000Z")

    /// A screen recording still having its audio extracted.
    public static let extractingVideoMessage = Message(
        id: "m_video", direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .video,
        status: .extractingAudio, createdAt: "2026-11-27T09:46:00.000Z")

    /// A reply whose intent is ready and whose first render is being written.
    public static let replyAwaitingRender = Message(
        id: "m_reply2", contactId: pBoy.id, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text,
        inputText: "Thanks, I'll pay the rent tomorrow before noon", status: .ready, intent: replyIntent,
        createdAt: "2026-11-27T09:47:00.000Z")

    /// A voice message that failed before any audio could be read.
    public static let failedVoiceMessage = Message(
        id: "m_failed", contactId: nok.id, direction: .understand, sourceLang: "th", targetLang: "en", inputKind: .audio,
        status: .failed, error: "The audio track is silent. Check that the recording has sound.",
        createdAt: "2026-11-27T09:20:00.000Z")

    /// A message that failed after the intent was read (rendering failed).
    public static let failedRenderMessage = Message(
        id: "m_failed2", contactId: pBoy.id, direction: .reply, sourceLang: "en", targetLang: "th", inputKind: .text,
        inputText: "Thanks, I'll pay the rent tomorrow before noon", status: .failed,
        error: "Interrupted before it finished. Tap Try again.", intent: replyIntent, createdAt: "2026-11-27T09:10:00.000Z")

    public static let messages = [
        understoodVoiceMessage, readyReply, understandingVoiceMessage, extractingVideoMessage, replyAwaitingRender,
        failedVoiceMessage, failedRenderMessage,
    ]
}
