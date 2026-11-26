import { type Intent, IntentPatch } from "@translate/shared";

/** The editable slice of an intent, as held in the edit form. */
export type IntentDraft = Required<Pick<Intent, "gist" | "speechActs" | "emotion" | "stance" | "implied" | "mustPreserve">>;

export function draftFromIntent(i: Intent): IntentDraft {
  return {
    gist: i.gist,
    speechActs: i.speechActs.map((a) => ({ ...a })),
    emotion: { ...i.emotion },
    stance: { ...i.stance },
    implied: [...i.implied],
    mustPreserve: [...i.mustPreserve],
  };
}

const cleanList = (xs: string[]) => xs.map((x) => x.trim()).filter(Boolean);
const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);

/**
 * Build a PATCH body holding only fields that changed, with blank list items dropped and text trimmed.
 * Returns null when nothing changed. Throws a readable Error when the draft is invalid.
 */
export function buildIntentPatch(original: Intent, draft: IntentDraft): IntentPatch | null {
  const cleaned: IntentDraft = {
    gist: draft.gist.trim(),
    speechActs: draft.speechActs.map((a) => ({ ...a, content: a.content.trim() })).filter((a) => a.content),
    emotion: { ...draft.emotion, primary: draft.emotion.primary.trim(), evidence: draft.emotion.evidence.trim() },
    stance: draft.stance,
    implied: cleanList(draft.implied),
    mustPreserve: cleanList(draft.mustPreserve),
  };
  if (!cleaned.gist) throw new Error("The gist can't be empty.");
  if (!cleaned.emotion.primary) throw new Error("Name the main emotion (for example “neutral”).");

  const before = draftFromIntent(original);
  const patch: Record<string, unknown> = {};
  for (const key of Object.keys(cleaned) as (keyof IntentDraft)[]) {
    if (!same(cleaned[key], before[key])) patch[key] = cleaned[key];
  }
  if (Object.keys(patch).length === 0) return null;
  const parsed = IntentPatch.safeParse(patch);
  if (!parsed.success) throw new Error(parsed.error.issues[0]?.message ?? "Invalid edit.");
  return parsed.data;
}
