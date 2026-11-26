import type { LanguageInfo } from "@translate/shared";
import { english } from "./en.js";
import { thai } from "./th.js";
import type { LanguageProfile } from "./types.js";
import { HttpError } from "../errors.js";

export type { LanguageProfile, RenderContext } from "./types.js";

/** Registry of supported languages. Add a language by adding a profile file and listing it here. */
const PROFILES: LanguageProfile[] = [english, thai];

const byCode = new Map(PROFILES.map((p) => [p.code, p]));

export function getLanguage(code: string): LanguageProfile | undefined {
  return byCode.get(code) ?? byCode.get(code.split("-")[0]!.toLowerCase());
}

export function requireLanguage(code: string): LanguageProfile {
  const p = getLanguage(code);
  if (!p) throw new HttpError(400, `Unsupported language "${code}". Supported: ${[...byCode.keys()].join(", ")}`);
  return p;
}

export function listLanguages(): LanguageInfo[] {
  return PROFILES.map(({ code, name, nativeName }) => ({ code, name, nativeName }));
}

export const SPEECH_TAGS = ["<laugh>", "<sigh>", "<breath>", "<short pause>", "<long pause>"] as const;

/** Final speech-text clean-up: profile conventions, then strip anything that is not an allowed tag. */
export function prepareSpeechText(profile: LanguageProfile, text: string): string {
  const normalized = profile.normalizeForSpeech(text);
  return normalized
    .replace(/<[^>]*>/g, (tag) => ((SPEECH_TAGS as readonly string[]).includes(tag.toLowerCase()) ? tag.toLowerCase() : " "))
    .replace(/[\p{Extended_Pictographic}\u{FE0F}\u{200D}]/gu, "")
    .replace(/[ \t]{2,}/g, " ")
    .trim();
}

