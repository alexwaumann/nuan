/**
 * DEV-ONLY fixtures for the mock API. Never imported by the app bundle.
 * Shapes follow @translate/shared exactly; mockApi.ts validates them on startup.
 */
import type { AppConfig, Contact, Intent, Message, Render, ToneId } from "@translate/shared";

export const config: AppConfig = {
  tones: [
    { id: "warm", label: "Warm", description: "Kind and friendly", emoji: "☀️" },
    { id: "chill", label: "Chill", description: "Relaxed, low-key", emoji: "😌" },
    { id: "excited", label: "Excited", description: "Upbeat and energetic", emoji: "🎉" },
    { id: "playful", label: "Playful", description: "Light teasing, jokes", emoji: "😜" },
    { id: "affectionate", label: "Affectionate", description: "Sweet, caring", emoji: "🥰" },
    { id: "sincere", label: "Sincere", description: "Earnest, heartfelt", emoji: "🙏" },
    { id: "reassuring", label: "Reassuring", description: "Calming, supportive", emoji: "🤗" },
    { id: "direct", label: "Direct", description: "Clear and to the point", emoji: "➡️" },
  ],
  languages: [
    { code: "en", name: "English", nativeName: "English" },
    { code: "th", name: "Thai", nativeName: "ไทย" },
  ],
  voices: [
    { id: "kore", label: "Kore (female, bright)" },
    { id: "puck", label: "Puck (male, warm)" },
    { id: "charon", label: "Charon (male, calm)" },
  ],
  settings: {
    ownerLang: "en",
    otherLang: "th",
    ownerGender: "male",
    defaultRegister: "casual",
    defaultWantAudio: true,
    voice: "puck",
    confirmIntentFirst: false,
    retentionDays: 90,
  },
  connectors: [{ id: "web", displayName: "Web app", capabilities: { upload: true } }],
};

export const contacts: Contact[] = [
  {
    id: "c-ploy",
    name: "Ploy",
    lang: "th",
    gender: "female",
    relativeAge: "younger",
    relationship: "close friend",
    origin: "Bangkok, originally from Chiang Mai",
    defaultRegister: "intimate",
    defaultWantAudio: true,
    notes: "Calls me พี่. Works in Bangkok, lots of 555 and stickers.",
  },
  {
    id: "c-somchai",
    name: "Khun Somchai",
    lang: "th",
    gender: "male",
    relativeAge: "older",
    relationship: "landlord",
    origin: "",
    defaultRegister: "polite",
    defaultWantAudio: false,
    notes: "Prefers polite Thai. Rent is due on the 1st.",
  },
  {
    id: "c-nok",
    name: "Nok",
    lang: "th",
    gender: "female",
    relativeAge: "peer",
    relationship: "coworker",
    origin: "Pattaya, originally from Udon Thani",
    defaultRegister: "casual",
    defaultWantAudio: false,
    notes: "Mixes in some Isan words. Mostly texts, rarely listens to voice notes.",
  },
];

const ago = (min: number) => new Date(Date.now() - min * 60_000).toISOString();

export const ployIntent: Intent = {
  sourceLang: "th",
  transcript: "พี่คะ วันนี้เลิกงานกี่โมงคะ ถ้าไม่เหนื่อยเกินไป ไปกินหมูกระทะกันไหม หนูหิวมากเลย 555",
  tokens: [
    { surface: "พี่", romanization: "phîi", gloss: "older sibling → you (affectionate 'you')" },
    { surface: "คะ", romanization: "khá", gloss: "polite/soft particle (female, question)" },
    { surface: "วันนี้", romanization: "wan-níi", gloss: "today" },
    { surface: "เลิกงาน", romanization: "lôek-ngaan", gloss: "finish work" },
    { surface: "กี่โมง", romanization: "kìi moong", gloss: "what time" },
    { surface: "ถ้า", romanization: "thâa", gloss: "if" },
    { surface: "ไม่", romanization: "mâi", gloss: "not" },
    { surface: "เหนื่อย", romanization: "nùeai", gloss: "tired" },
    { surface: "เกินไป", romanization: "koen pai", gloss: "too (much)" },
    { surface: "ไป", romanization: "pai", gloss: "go" },
    { surface: "กิน", romanization: "kin", gloss: "eat" },
    { surface: "หมูกระทะ", romanization: "mǔu-krà-thá", gloss: "Thai grill-and-hotpot BBQ" },
    { surface: "กันไหม", romanization: "kan mǎi", gloss: "together? (invitation)" },
    { surface: "หนู", romanization: "nǔu", gloss: "'little one' → I (younger female, cute)" },
    { surface: "หิว", romanization: "hǐu", gloss: "hungry" },
    { surface: "มากเลย", romanization: "mâak loei", gloss: "so much" },
    { surface: "555", romanization: "hâa hâa hâa", gloss: "hahaha (5 = 'ha')" },
  ],
  gist: "She wants to see you tonight: she's asking when you finish work and inviting you out for mookata — and she's clearly hoping you'll say yes.",
  speechActs: [
    { type: "ask", content: "What time you finish work today", needsReply: true },
    { type: "invite", content: "To go eat mookata (Thai BBQ) together tonight", needsReply: true },
    { type: "express_feeling", content: "She's really hungry (playfully)", needsReply: false },
  ],
  emotion: {
    primary: "eager",
    intensity: 2,
    evidence: "The soft คะ particles, calling herself หนู, “หิวมากเลย” and the 555 laugh make it warm and a little cheeky, not demanding.",
  },
  stance: { register: "intimate", directness: "softened", sincerity: "playful" },
  implied: [
    "She'd like to spend the evening with you, not just eat.",
    "“If you're not too tired” is a polite out — she's giving you room to say no without awkwardness.",
  ],
  culturalNotes: [
    "พี่ (phîi) is how a younger person addresses someone a bit older they're close to — affectionate, not formal.",
    "หนู (nǔu) for “I” sounds sweet and youthful; it signals closeness and a bit of playfulness.",
    "555 is Thai for “hahaha” because 5 is pronounced “ha”.",
    "Mookata is a casual, social meal — it usually takes a couple of hours and is something friends or couples share.",
  ],
  mustPreserve: [],
  ambiguities: [
    {
      span: "ถ้าไม่เหนื่อยเกินไป",
      readings: ["A genuine check that you're up for it", "Pure politeness — she expects you to come"],
      chosen: 0,
    },
  ],
  literalTranslation: "Older sibling, today finish work what time? If not tired too much, go eat pork-pan together or not? Little one hungry very much. 555",
  speakerGender: "female",
  suggestedTone: "playful",
  confidence: 0.86,
};

export const replyIntent: Intent = {
  sourceLang: "en",
  transcript: "I get off around 7! Mookata sounds perfect, I'm starving too. Meet at the usual place at 7:30?",
  tokens: [],
  gist: "You finish around 7, you're happily in for mookata, and you suggest meeting at your usual spot at 7:30.",
  speechActs: [
    { type: "inform", content: "You finish work around 7", needsReply: false },
    { type: "invite", content: "Meet at the usual place at 7:30", needsReply: true },
  ],
  emotion: { primary: "happy", intensity: 2, evidence: "Exclamation mark, “sounds perfect”, “starving too”." },
  stance: { register: "intimate", directness: "direct", sincerity: "literal" },
  implied: ["You're glad she asked."],
  culturalNotes: [],
  mustPreserve: ["around 7", "7:30", "the usual place"],
  ambiguities: [],
  literalTranslation: "I get off around 7! Mookata sounds perfect, I'm starving too. Meet at the usual place at 7:30?",
  speakerGender: "male",
  suggestedTone: "excited",
  confidence: 0.93,
};

export function makeRender(
  messageId: string,
  tone: ToneId,
  opts: { audio: boolean; audioError?: string; drift?: boolean; register?: Render["register"]; toneAuto?: boolean; minutesAgo?: number },
): Render {
  const id = `r-${Math.random().toString(36).slice(2, 10)}`;
  const variants: Partial<Record<ToneId, string>> = {
    playful: "เลิกเจ็ดโมงอะ หมูกระทะเหรอ ไปดิ! พี่ก็หิวจะตายแล้วเหมือนกัน 555 เจอกันที่เดิมทุ่มครึ่งนะ",
    direct: "พี่เลิกงานประมาณหนึ่งทุ่มครับ ไปกินหมูกระทะกัน เจอกันที่เดิมทุ่มครึ่งนะ",
  };
  const text = variants[tone] ?? "พี่เลิกงานประมาณหนึ่งทุ่มนะ หมูกระทะดีเลย พี่ก็หิวมากเหมือนกัน เจอกันที่เดิมทุ่มครึ่งไหมจ๊ะ";
  return {
    id,
    messageId,
    targetLang: "th",
    tone,
    ...(opts.toneAuto ? { toneAuto: true } : {}),
    register: opts.register ?? "intimate",
    text,
    textForSpeech: text.replace("555", "<laugh>"),
    romanization:
      "phîi lôek-ngaan pra-maan nùeng thûm ná · mǔu-krà-thá dii loei · phîi kôr hǐu mâak mǔean-kan · joe kan thîi doem thûm khrûeng mǎi já",
    backTranslation: opts.drift
      ? "I get off around seven. Mookata's great, I'm really hungry too. Shall we meet at the old place at half past seven, dear?"
      : "I finish around seven, okay. Mookata sounds great — I'm really hungry too. Meet at our usual place at 7:30?",
    driftNotes: opts.drift
      ? [
          "“ที่เดิม” reads as “the same place as before” — fine if you've met there recently, ambiguous if “usual” meant a regular spot.",
          "จ๊ะ adds a sweet, slightly older-sibling tone that wasn't in your English.",
        ]
      : [],
    choices: [
      "Used พี่ for “I”, mirroring how she addresses you — it keeps the closeness she set up.",
      "ทุ่มครึ่ง is the everyday way to say 7:30 pm (the six-hour evening clock).",
      "Ended with a question so the meeting time is a suggestion, not an instruction.",
    ],
    alternates: [
      { label: "Shorter", text: "เลิกทุ่มนึง ไปเลย! เจอกันที่เดิมทุ่มครึ่งนะ" },
      { label: "More playful", text: "หมูกระทะ? ไม่ต้องถามเลย 555 ทุ่มครึ่งที่เดิมนะ" },
    ],
    audioMediaId: opts.audio && !opts.audioError ? "aud-" + id : null,
    videoCardMediaId: opts.audio && !opts.audioError ? "card-" + id : null,
    ...(opts.audioError ? { audioError: opts.audioError } : {}),
    createdAt: ago(opts.minutesAgo ?? 0),
  };
}

const base = (over: Partial<Message> & Pick<Message, "id" | "direction">): Message => ({
  connectorId: "web",
  contactId: null,
  sourceLang: over.direction === "understand" ? "th" : "en",
  targetLang: over.direction === "understand" ? "en" : "th",
  inputKind: "text",
  inputText: null,
  audioMediaId: null,
  status: "ready",
  error: null,
  intent: null,
  intentEdited: false,
  renders: [],
  createdAt: ago(5),
  ...over,
});

export function seedMessages(): Message[] {
  const reply = base({
    id: "m-reply",
    direction: "reply",
    contactId: "c-ploy",
    inputKind: "text",
    inputText: replyIntent.transcript,
    intent: replyIntent,
    createdAt: ago(42),
  });
  reply.renders = [
    makeRender("m-reply", "affectionate", { audio: true, drift: true, minutesAgo: 40 }),
    makeRender("m-reply", "direct", { audio: false, register: "casual", minutesAgo: 41 }),
  ];
  const replyAudioErr = base({
    id: "m-reply-noaudio",
    direction: "reply",
    contactId: "c-ploy",
    inputText: "Running 10 minutes late, sorry!",
    intent: {
      ...replyIntent,
      transcript: "Running 10 minutes late, sorry!",
      gist: "You're running about 10 minutes late and apologize.",
      speechActs: [
        { type: "inform", content: "Running about 10 minutes late", needsReply: false },
        { type: "apologize", content: "Sorry for the delay", needsReply: false },
      ],
      mustPreserve: ["10 minutes"],
      implied: [],
    },
    createdAt: ago(60 * 26),
  });
  replyAudioErr.renders = [
    {
      ...makeRender("m-reply-noaudio", "sincere", { audio: true, audioError: "The voice service timed out after 30s." }),
      text: "ขอโทษนะ พี่จะไปสายประมาณสิบนาที",
      romanization: "khǒr-thôot ná · phîi jà pai sǎai pra-maan sìp naa-thii",
      backTranslation: "Sorry — I'm going to be about ten minutes late.",
      alternates: [],
      createdAt: ago(60 * 26),
    },
  ];
  return [
    base({
      id: "m-ploy",
      direction: "understand",
      contactId: "c-ploy",
      inputKind: "video",
      audioMediaId: "src-ploy",
      intent: ployIntent,
      createdAt: ago(48),
    }),
    reply,
    base({
      id: "m-landlord",
      direction: "understand",
      contactId: "c-somchai",
      inputKind: "audio",
      audioMediaId: "src-somchai",
      createdAt: ago(60 * 5),
      intent: {
        ...ployIntent,
        transcript: "สวัสดีครับ เรื่องน้ำที่รั่วนะครับ พรุ่งนี้ช่างอาจจะเข้าไปดู ถ้าสะดวกนะครับ",
        tokens: [],
        gist: "He says a plumber might come tomorrow to look at the leak — if that's convenient for you. The timing isn't firm.",
        speechActs: [
          { type: "inform", content: "A repair person may come tomorrow about the leak", needsReply: true },
          { type: "ask", content: "Whether tomorrow is convenient", needsReply: true },
        ],
        emotion: { primary: "courteous", intensity: 1, evidence: "Repeated ครับ, “ถ้าสะดวก” (if convenient)." },
        stance: { register: "polite", directness: "indirect", sincerity: "literal" },
        implied: ["He'd like you to confirm a time so the plumber can get in."],
        culturalNotes: ["“อาจจะ” (maybe) plus “ถ้าสะดวก” is a common polite hedge — he's asking you to confirm, not telling you it's settled."],
        ambiguities: [
          { span: "พรุ่งนี้", readings: ["Tomorrow", "The audio is muffled here — could be “วันพุธ” (Wednesday)"], chosen: 0 },
          { span: "ช่าง", readings: ["Plumber", "A general repair person"], chosen: 0 },
        ],
        literalTranslation: "Hello. About the water leaking. Tomorrow the technician may go in to look, if convenient.",
        speakerGender: "male",
        confidence: 0.42,
        audioQualityNotes: "Background traffic; the second sentence is partly muffled.",
      },
    }),
    base({
      id: "m-failed",
      direction: "understand",
      inputKind: "video",
      audioMediaId: "src-failed",
      status: "failed",
      error: "Couldn't hear any speech in this recording. Was the message playing with the sound on?",
      createdAt: ago(60 * 30),
    }),
    replyAudioErr,
  ];
}
