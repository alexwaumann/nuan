import type { Register, TonePreset, ToneId } from "@translate/shared";

export interface Tone extends TonePreset {
  /** How the wording should feel (fed to the render prompt). */
  textStyle: string;
  /** Delivery instruction for TTS (`speech_metadata.style`). Never mentions gender, age or accent. */
  ttsStyle: string;
}

/** Tone presets: data, not code paths. `warm` is the fallback when "auto" finds nothing stronger. */
export const TONES: Tone[] = [
  {
    id: "warm",
    label: "Warm",
    description: "Friendly and caring.",
    emoji: "☺️",
    textStyle: "Friendly, caring and relaxed. Soft particles, nothing over the top.",
    ttsStyle: "warm and gentle, smiling, casual, relaxed pace",
  },
  {
    id: "chill",
    label: "Chill",
    description: "Laid-back, low-key, no big deal.",
    emoji: "😎",
    textStyle: "Laid-back and low-key. Short, easygoing phrasing; understatement over enthusiasm.",
    ttsStyle: "relaxed and easygoing, unhurried, slightly lazy casual delivery",
  },
  {
    id: "excited",
    label: "Excited",
    description: "Upbeat and enthusiastic.",
    emoji: "🤩",
    textStyle: "Upbeat and enthusiastic. Energetic word choice and intensifiers; an exclamation or elongated word is fine.",
    ttsStyle: "excited and upbeat, bright energetic voice, a little faster",
  },
  {
    id: "playful",
    label: "Playful",
    description: "Teasing, fun, a wink in it.",
    emoji: "😜",
    textStyle: "Playful and teasing, light-hearted; a little cheeky wordplay or a laugh is welcome, never mean.",
    ttsStyle: "playful and teasing, grinning, light bouncy delivery with a hint of laughter",
  },
  {
    id: "affectionate",
    label: "Affectionate",
    description: "Sweet and tender, for someone special.",
    emoji: "🥰",
    textStyle: "Sweet, tender and affectionate. Cute softening particles and endearing phrasing fit here.",
    ttsStyle: "soft, tender and affectionate, intimate and sweet, slow and warm",
  },
  {
    id: "sincere",
    label: "Sincere",
    description: "Earnest and heartfelt, no joking.",
    emoji: "🙏",
    textStyle: "Earnest and heartfelt. Plain, genuine wording; no jokes, no chat-speak.",
    ttsStyle: "sincere and heartfelt, calm, earnest and steady",
  },
  {
    id: "reassuring",
    label: "Reassuring",
    description: "Calming, it's-all-okay.",
    emoji: "🤗",
    textStyle: "Calming and reassuring. Gentle, supportive phrasing that takes pressure off.",
    ttsStyle: "calm, soothing and reassuring, gentle slow pace",
  },
  {
    id: "direct",
    label: "Direct",
    description: "Clear and to the point, still friendly.",
    emoji: "👉",
    textStyle: "Clear and to the point, friendly but without extra softeners or filler.",
    ttsStyle: "clear and matter-of-fact, friendly, even pace",
  },
];

const byId = new Map(TONES.map((t) => [t.id, t]));

export function getTone(id: ToneId): Tone {
  return byId.get(id) ?? byId.get("warm")!;
}

export function tonePresets(): TonePreset[] {
  return TONES.map(({ id, label, description, emoji }) => ({ id, label, description, emoji }));
}

/** Register descriptions shared by prompts (language-neutral; profiles add language specifics). */
export const REGISTER_DESCRIPTIONS: Record<Register, string> = {
  intimate: "intimate (partner / very close friend)",
  casual: "casual (someone close; everyday spoken language)",
  polite: "polite (friendly but respectful)",
  formal: "formal (respectful, service or business)",
};

export function ttsStyleFor(toneId: ToneId, register: Register): string {
  const tone = getTone(toneId);
  const reg = register === "formal" || register === "polite" ? "polite, natural conversational" : "natural conversational, like talking to someone close";
  return `${tone.ttsStyle}; ${reg}`;
}

export const DEFAULT_TONE: ToneId = "warm";
