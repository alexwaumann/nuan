import type { Contact, Register, SpeakerGender, ToneId } from "@translate/shared";

/** Everything a render prompt knows about who is speaking to whom. */
export interface RenderContext {
  /** Gender of the person whose words are being rendered (the owner, for replies). */
  speakerGender: SpeakerGender;
  register: Register;
  tone: ToneId;
  contact: Contact | null;
}

/**
 * One file per language. Adding a language means adding a profile and
 * registering it in `languages/index.ts`; no other code may special-case a language.
 */
export interface LanguageProfile {
  code: string;
  name: string;
  nativeName: string;
  /** Non-Latin scripts get learner romanization (tokens, renders). */
  needsRomanization: boolean;
  /** How to read messages written/spoken in this language: particles, cues, chat conventions. */
  understandingGuidance: string;
  /** How to break text in this language into learner tokens and romanize them. */
  tokenGuidance: string;
  /** How to write natural messages in this language for the given speaker/register/tone. */
  renderGuidance(ctx: RenderContext): string;
  /** How to turn chat-style text in this language into a spoken-form TTS script. */
  speechGuidance: string;
  /** A short, natural sentence used to audition TTS voices in this language. */
  voiceSampleText: string;
  /** Deterministic clean-up applied to the model's speech text (chat conventions the model missed). */
  normalizeForSpeech(text: string): string;
}
