import type { Contact, Direction, Register, Settings } from "@translate/shared";

/**
 * Source/target language for a new message when the client does not say.
 * "understand": someone else's language -> the owner's. "reply": the owner's -> theirs.
 * The contact's language beats the settings default for "their" side.
 */
export function deriveLangs(
  direction: Direction,
  settings: Settings,
  contact: Pick<Contact, "lang"> | null,
  given: { sourceLang?: string; targetLang?: string },
): { sourceLang: string; targetLang: string } {
  const theirs = contact?.lang ?? settings.otherLang;
  const mine = settings.ownerLang;
  const [defSource, defTarget] = direction === "understand" ? [theirs, mine] : [mine, theirs];
  return { sourceLang: given.sourceLang ?? defSource, targetLang: given.targetLang ?? defTarget };
}

/** Register for a render: explicit request > contact default > settings default. */
export function deriveRegister(requested: Register | undefined, contact: Pick<Contact, "defaultRegister"> | null, settings: Settings): Register {
  return requested ?? contact?.defaultRegister ?? settings.defaultRegister;
}
