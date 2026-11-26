/**
 * Provider seams. The pipeline only talks to these interfaces; Gemini is the
 * one implementation today (providers/gemini.ts).
 */

export interface AudioInput {
  /** Raw bytes of a compact audio file. */
  data: Buffer;
  mimeType: string;
}

export interface StructuredRequest {
  /** Stable instructions (role, rules, safety). */
  system: string;
  /** Per-call content (context + the material to analyze). */
  prompt: string;
  audio?: AudioInput;
  /** JSON Schema (provider-agnostic subset) describing the output object. */
  schema: Record<string, unknown>;
  /** Use the stronger model. */
  smart?: boolean;
  /** Hint for how much the model should deliberate. */
  effort?: "low" | "medium" | "high";
  /** Short label for logs. */
  label: string;
}

export interface ReasoningProvider {
  readonly id: string;
  /** Returns the parsed JSON object (unvalidated; callers validate with zod). */
  generateJson(req: StructuredRequest): Promise<unknown>;
}

export interface SpeechRequest {
  /** Text read verbatim, may contain inline tags like <laugh>. */
  text: string;
  /** Delivery instruction (never read aloud). */
  style: string;
  voice: string;
  lang: string;
}

export interface SpeechProvider {
  readonly id: string;
  /** Returns a complete WAV file. */
  synthesize(req: SpeechRequest): Promise<{ wav: Buffer }>;
}

export class ProviderError extends Error {
  constructor(
    message: string,
    readonly retryable = false,
  ) {
    super(message);
  }
}
