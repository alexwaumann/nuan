import { z } from "zod";
import { Intent, ToneId } from "@translate/shared";

/**
 * Convert a zod schema to the JSON Schema subset the model API accepts:
 * keep only supported keywords, drop `$schema`, and turn `"const"` into a one-value enum.
 */
const KEEP = new Set([
  "type", "properties", "required", "additionalProperties", "enum", "format",
  "minimum", "maximum", "items", "prefixItems", "minItems", "maxItems", "title", "description",
]);

export function toModelSchema(schema: z.ZodType): Record<string, unknown> {
  const json = z.toJSONSchema(schema, { target: "draft-2020-12", unrepresentable: "any" }) as Record<string, unknown>;
  return clean(json) as Record<string, unknown>;
}

function clean(node: unknown): unknown {
  if (Array.isArray(node)) return node.map(clean);
  if (!node || typeof node !== "object") return node;
  const src = node as Record<string, unknown>;
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(src)) {
    if (k === "const") {
      out.enum = [v];
      continue;
    }
    if (!KEEP.has(k)) continue;
    if (k === "properties") {
      out.properties = Object.fromEntries(Object.entries(v as Record<string, unknown>).map(([pk, pv]) => [pk, clean(pv)]));
    } else if ((k === "minimum" || k === "maximum") && Math.abs(v as number) >= Number.MAX_SAFE_INTEGER) {
      // zod emits +-MAX_SAFE_INTEGER bounds for .int(); they add nothing.
      continue;
    } else {
      out[k] = clean(v);
    }
  }
  return out;
}

// ---------- model output shapes ----------

export const RenderDraft = z.object({
  text: z.string().min(1),
  textForSpeech: z.string().min(1),
  romanization: z.string(),
  choices: z.array(z.string()),
  alternates: z.array(z.object({ label: z.string(), text: z.string() })),
});
export type RenderDraft = z.infer<typeof RenderDraft>;

export const BackTranslation = z.object({ backTranslation: z.string().min(1) });
export const DriftCheck = z.object({ driftNotes: z.array(z.string()) });

export const SCHEMAS = {
  // The model must always pick a tone, even though stored intents from before this field may lack it.
  intent: toModelSchema(Intent.extend({ suggestedTone: ToneId })),
  render: toModelSchema(RenderDraft),
  backTranslation: toModelSchema(BackTranslation),
  drift: toModelSchema(DriftCheck),
};
