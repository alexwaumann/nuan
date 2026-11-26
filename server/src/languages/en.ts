import type { LanguageProfile } from "./types.js";

const REGISTER_GUIDE = {
  intimate: "INTIMATE: how you'd text a partner or very close friend — short, affectionate, pet names only if the intent implies them.",
  casual: "CASUAL: relaxed, conversational texting; contractions, everyday words, light punctuation.",
  polite: "POLITE: friendly but a bit more careful; full sentences, no slang.",
  formal: "FORMAL: courteous and complete; no slang, no emoji.",
} as const;

export const english: LanguageProfile = {
  code: "en",
  name: "English",
  nativeName: "English",
  voiceSampleText: "Hey, how was your day? I've been thinking about you. I'll call you tonight.",
  needsRomanization: false,

  understandingGuidance: `
Reading English messages: notice hedges ("kind of", "maybe"), intensifiers, sarcasm markers, emoji and punctuation as tone evidence; "haha/lol" signal laughter or softening. Infer speaker gender only from evidence in the message (or the voice); use "neutral" otherwise.`.trim(),

  tokenGuidance: "Tokens are rarely useful for English; return an empty array unless the owner is learning English.",

  renderGuidance(ctx) {
    return [
      "Write natural, conversational English that a native speaker would actually send — same intent, feelings and tone, not a literal translation. Keep every mustPreserve item.",
      REGISTER_GUIDE[ctx.register],
      ctx.contact ? `Address the contact as "${ctx.contact.name}" only where natural.` : "",
    ]
      .filter(Boolean)
      .join("\n\n");
  },

  speechGuidance: `
textForSpeech is read verbatim by a TTS voice. Convert chat conventions to spoken form: haha/lol/lmao → <laugh>; elongated spellings → normal (sooo → so); remove emoji; expand abbreviations that would be read oddly. Allowed inline tags only: <laugh>, <sigh>, <breath>, <short pause>, <long pause>.`.trim(),

  normalizeForSpeech(text) {
    return text
      .replace(/\b(?:ha){2,}h?\b|\blo+l\b|\blmao\b/gi, " <laugh> ")
      .replace(/([a-z])\1{2,}/gi, "$1");
  },
};
