import type { Contact, Register, Settings, ToneChoice } from "@translate/shared";

export type ReplyDefaults = { tone: ToneChoice; register: Register; wantAudio: boolean };

/**
 * Starting values for a reply's controls (compose and a message's re-render controls).
 * Tone is per message and always starts on "auto". Formality and the voice version come from
 * the person when there is one, else from the app-wide settings.
 */
export function replyDefaults(
  contact: Pick<Contact, "defaultRegister" | "defaultWantAudio"> | null | undefined,
  settings: Pick<Settings, "defaultRegister" | "defaultWantAudio">,
): ReplyDefaults {
  return {
    tone: "auto",
    register: contact?.defaultRegister ?? settings.defaultRegister,
    wantAudio: contact?.defaultWantAudio ?? settings.defaultWantAudio,
  };
}
