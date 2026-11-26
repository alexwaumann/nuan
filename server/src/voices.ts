/**
 * Prebuilt Gemini TTS voices exposed in the UI. The docs give a character
 * descriptor per voice, not a gender; the "male-sounding"/"female-sounding"
 * grouping below is by ear and is only a hint for picking.
 */
export interface Voice {
  id: string;
  label: string;
  sound: "male" | "female";
}

export const VOICES: Voice[] = [
  { id: "Achird", label: "Achird — friendly (male-sounding)", sound: "male" },
  { id: "Zubenelgenubi", label: "Zubenelgenubi — casual (male-sounding)", sound: "male" },
  { id: "Puck", label: "Puck — upbeat (male-sounding)", sound: "male" },
  { id: "Umbriel", label: "Umbriel — easy-going (male-sounding)", sound: "male" },
  { id: "Algieba", label: "Algieba — smooth (male-sounding)", sound: "male" },
  { id: "Sadachbia", label: "Sadachbia — lively (male-sounding)", sound: "male" },
  { id: "Iapetus", label: "Iapetus — clear (male-sounding)", sound: "male" },
  { id: "Charon", label: "Charon — informative (male-sounding)", sound: "male" },
  { id: "Sulafat", label: "Sulafat — warm (female-sounding)", sound: "female" },
  { id: "Callirrhoe", label: "Callirrhoe — easy-going (female-sounding)", sound: "female" },
  { id: "Vindemiatrix", label: "Vindemiatrix — gentle (female-sounding)", sound: "female" },
  { id: "Aoede", label: "Aoede — breezy (female-sounding)", sound: "female" },
  { id: "Leda", label: "Leda — youthful (female-sounding)", sound: "female" },
  { id: "Kore", label: "Kore — firm (female-sounding)", sound: "female" },
];

export const DEFAULT_VOICE = "Achird";

export const isKnownVoice = (id: string) => VOICES.some((v) => v.id === id);
