/**
 * Shared contract between server and web. Both sides import from here; neither
 * redefines these shapes. Languages and tones are data, never hardcoded pairs.
 */
import { z } from "zod";

// ---------- primitives ----------

/** BCP-47 language tag, e.g. "th", "en". */
export const LangCode = z.string().min(2);
export type LangCode = z.infer<typeof LangCode>;

export const Register = z.enum(["intimate", "casual", "polite", "formal"]);
export type Register = z.infer<typeof Register>;

export const ToneId = z.enum([
  "warm",
  "chill",
  "excited",
  "playful",
  "affectionate",
  "sincere",
  "reassuring",
  "direct",
]);
export type ToneId = z.infer<typeof ToneId>;

/** A tone, or "auto": use the tone that best matches the mood of the message itself (`Intent.suggestedTone`). */
export const ToneChoice = z.union([ToneId, z.literal("auto")]);
export type ToneChoice = z.infer<typeof ToneChoice>;

/** "understand": someone else's message, explained to the owner. "reply": the owner's message, rendered for someone else. */
export const Direction = z.enum(["understand", "reply"]);
export type Direction = z.infer<typeof Direction>;

export const SpeakerGender = z.enum(["male", "female", "neutral"]);
export type SpeakerGender = z.infer<typeof SpeakerGender>;

// ---------- intent (stage 1 output, user-editable) ----------

export const SpeechAct = z.object({
  type: z.enum([
    "inform", "ask", "request", "invite", "apologize", "thank", "tease",
    "complain", "reassure", "refuse", "greet", "express_feeling", "other",
  ]),
  /** What is being done, in the owner's language. */
  content: z.string(),
  needsReply: z.boolean(),
});
export type SpeechAct = z.infer<typeof SpeechAct>;

export const Intent = z.object({
  sourceLang: LangCode,
  /** Verbatim transcript (or the original text) in the source language. */
  transcript: z.string(),
  /** Word-level breakdown for languages the owner is learning; empty when not useful. */
  tokens: z.array(z.object({ surface: z.string(), romanization: z.string(), gloss: z.string() })),
  /** One or two sentences: what the speaker means, in the owner's language. */
  gist: z.string(),
  speechActs: z.array(SpeechAct),
  emotion: z.object({
    primary: z.string(),
    intensity: z.number().int().min(1).max(3),
    /** What in the wording or the voice supports this reading. */
    evidence: z.string(),
  }),
  stance: z.object({
    register: Register,
    directness: z.enum(["direct", "softened", "indirect"]),
    sincerity: z.enum(["literal", "playful", "sarcastic", "unclear"]),
  }),
  /** Unsaid but meant. */
  implied: z.array(z.string()),
  /** Particles, kinship terms, cultural cues worth knowing, in the owner's language. */
  culturalNotes: z.array(z.string()),
  /** Things a reply rendering must keep (names, times, amounts, specific commitments). */
  mustPreserve: z.array(z.string()),
  ambiguities: z.array(z.object({ span: z.string(), readings: z.array(z.string()), chosen: z.number().int() })),
  /** Deliberately bare translation into the owner's language, for contrast with the gist. */
  literalTranslation: z.string(),
  /** Speaker gender as revealed by the message itself (particles, pronouns, voice); "neutral" when not evident. */
  speakerGender: SpeakerGender,
  /** The tone preset that best matches the mood of the message as expressed; used when a render asks for tone "auto". */
  suggestedTone: ToneId.optional(),
  confidence: z.number().min(0).max(1),
  audioQualityNotes: z.string().optional(),
});
export type Intent = z.infer<typeof Intent>;

/** Fields the user may edit before rendering. */
export const IntentPatch = Intent.pick({
  gist: true, speechActs: true, emotion: true, stance: true, implied: true, mustPreserve: true,
}).partial();
export type IntentPatch = z.infer<typeof IntentPatch>;

// ---------- render (stage 2/3 output) ----------

export const RenderRequest = z.object({
  targetLang: LangCode,
  tone: ToneChoice,
  /** Overrides the contact's default register when set. */
  register: Register.optional(),
  /** When omitted: the contact's `defaultWantAudio`, else the settings default. */
  wantAudio: z.boolean().optional(),
  /** Use the stronger reasoning model. */
  smart: z.boolean().default(false),
});
export type RenderRequest = z.infer<typeof RenderRequest>;

export const Render = z.object({
  id: z.string(),
  messageId: z.string(),
  targetLang: LangCode,
  /** The tone actually used (never "auto"). */
  tone: ToneId,
  /** True when the tone was picked automatically from the message's mood. */
  toneAuto: z.boolean().optional(),
  register: Register,
  /** Canonical text to copy and send. */
  text: z.string(),
  /** Variant for speech: chat conventions turned into spoken form, inline tags like <laugh>. */
  textForSpeech: z.string(),
  romanization: z.string().optional(),
  /** Honest, idiomatic back-translation into the owner's language, produced by a separate call that sees only `text`. */
  backTranslation: z.string(),
  /** Where the back-translation drifts from the intent; empty when faithful. */
  driftNotes: z.array(z.string()),
  /** Why specific wording was chosen (particles, pronouns, register). */
  choices: z.array(z.string()),
  alternates: z.array(z.object({ label: z.string(), text: z.string() })),
  /** Media ids; null when audio was not requested or failed. */
  audioMediaId: z.string().nullable(),
  /** MP4 "audio card" (still image + audio) for apps that cannot attach audio files. */
  videoCardMediaId: z.string().nullable(),
  audioError: z.string().optional(),
  createdAt: z.string(),
});
export type Render = z.infer<typeof Render>;

// ---------- messages, contacts ----------

export const MessageStatus = z.enum(["queued", "extracting_audio", "understanding", "ready", "failed"]);
export type MessageStatus = z.infer<typeof MessageStatus>;

export const Message = z.object({
  id: z.string(),
  connectorId: z.string(),
  contactId: z.string().nullable(),
  direction: Direction,
  sourceLang: LangCode,
  targetLang: LangCode,
  inputKind: z.enum(["text", "audio", "video"]),
  inputText: z.string().nullable(),
  /** Normalized source audio, when the input was audio or video. */
  audioMediaId: z.string().nullable(),
  status: MessageStatus,
  error: z.string().nullable(),
  intent: Intent.nullable(),
  /** True once the user has edited the intent. */
  intentEdited: z.boolean(),
  renders: z.array(Render),
  createdAt: z.string(),
});
export type Message = z.infer<typeof Message>;

export const Contact = z.object({
  id: z.string(),
  name: z.string(),
  /** Language this person writes/speaks to the owner in. */
  lang: LangCode,
  gender: SpeakerGender,
  relativeAge: z.enum(["older", "peer", "younger", "unknown"]),
  relationship: z.string(),
  /**
   * Free text: where this person is from and/or lives (e.g. "Pattaya, originally from Udon Thani").
   * Used to read regional wording and accent; empty when unknown.
   */
  origin: z.string(),
  defaultRegister: Register,
  /** Whether replies to this person get a voice version unless the message says otherwise. */
  defaultWantAudio: z.boolean(),
  notes: z.string(),
});
export type Contact = z.infer<typeof Contact>;
export const ContactInput = Contact.omit({ id: true });
export type ContactInput = z.infer<typeof ContactInput>;

// ---------- config ----------

export const TonePreset = z.object({
  id: ToneId,
  label: z.string(),
  description: z.string(),
  emoji: z.string(),
});
export type TonePreset = z.infer<typeof TonePreset>;

export const LanguageInfo = z.object({ code: LangCode, name: z.string(), nativeName: z.string() });
export type LanguageInfo = z.infer<typeof LanguageInfo>;

export const Settings = z.object({
  /** The owner's own language; gists and notes are written in it. */
  ownerLang: LangCode,
  /** Default language of the people the owner talks to. */
  otherLang: LangCode,
  ownerGender: SpeakerGender,
  /** Formality when the contact has none (no contact selected). */
  defaultRegister: Register,
  /** Whether replies get a voice version when no contact is selected. */
  defaultWantAudio: z.boolean(),
  voice: z.string(),
  /** false = run straight through to a render; true = stop after the intent for review. */
  confirmIntentFirst: z.boolean(),
  retentionDays: z.number().int().min(0),
});
export type Settings = z.infer<typeof Settings>;

export const AppConfig = z.object({
  tones: z.array(TonePreset),
  languages: z.array(LanguageInfo),
  voices: z.array(z.object({ id: z.string(), label: z.string() })),
  settings: Settings,
  connectors: z.array(z.object({ id: z.string(), displayName: z.string(), capabilities: z.record(z.string(), z.unknown()) })),
});
export type AppConfig = z.infer<typeof AppConfig>;

// ---------- HTTP API ----------
//
// All routes are JSON unless noted. Errors: non-2xx with { error: string }.
//
// GET    /api/config                      -> AppConfig
// PUT    /api/settings                    Settings (partial)            -> Settings
//
// POST   /api/messages                    multipart/form-data: fields below, optional `file` (audio or video)
//                                         OR application/json CreateMessageBody (text only)
//                                                                         -> Message (status "queued" or later)
// GET    /api/messages?contactId=&limit=&before=                         -> { items: Message[] }
// GET    /api/messages/:id                                               -> Message
// GET    /api/messages/:id/events         text/event-stream; each event `data:` is a Message snapshot.
//                                         Closes after status "ready"/"failed" and any auto-render finishes.
// PATCH  /api/messages/:id/intent         IntentPatch                   -> Message
// POST   /api/messages/:id/reunderstand   { smart?: boolean }           -> Message (re-runs stage 1)
// POST   /api/messages/:id/renders        RenderRequest                 -> Render (synchronous; may take several seconds)
// DELETE /api/messages/:id                                               -> { ok: true }
//
// GET    /api/media/:id                   binary, supports Range. ?download=1 sets Content-Disposition.
//
// GET    /api/contacts                                                   -> { items: Contact[] }
// POST   /api/contacts                    ContactInput                  -> Contact
// PUT    /api/contacts/:id                ContactInput (partial)        -> Contact
// DELETE /api/contacts/:id                                               -> { ok: true }
//
// POST   /api/shortcuts/ingest            raw body or multipart `file`; header X-App-Token.
//                                         Query: direction, sourceLang, targetLang, contactId (all optional).
//                                                                         -> { messageId, url }  (url opens the message in the web app)

export const CreateMessageBody = z.object({
  direction: Direction,
  sourceLang: LangCode.optional(),
  targetLang: LangCode.optional(),
  contactId: z.string().optional(),
  text: z.string().optional(),
  /**
   * For direction "reply": render automatically once the intent is ready (unless confirmIntentFirst).
   * Tone is per message and defaults to "auto"; there is no per-contact or app-wide tone default.
   */
  tone: ToneChoice.optional(),
  /** Default: the contact's `defaultRegister`, else the settings default. */
  register: Register.optional(),
  /** Default: the contact's `defaultWantAudio`, else the settings default. */
  wantAudio: z.boolean().optional(),
});
export type CreateMessageBody = z.infer<typeof CreateMessageBody>;

/** Web app route for a single message; the Shortcut opens this. */
export const messagePath = (id: string) => `/m/${id}`;
export const mediaPath = (id: string, download = false) => `/api/media/${id}${download ? "?download=1" : ""}`;
