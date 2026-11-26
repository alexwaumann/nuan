import { ProviderError, type ReasoningProvider, type SpeechProvider, type SpeechRequest, type StructuredRequest } from "./types.js";

const ENDPOINT = "https://generativelanguage.googleapis.com/v1beta/interactions";
const MAX_REQUEST_BYTES = 19.5 * 1024 * 1024;

interface InteractionContent {
  type: string;
  text?: string;
  data?: string;
  mime_type?: string;
}
interface InteractionStep {
  type: string;
  content?: InteractionContent[];
}
interface InteractionResponse {
  status?: string;
  steps?: InteractionStep[];
  errors?: { code?: string; message?: string }[];
}

/** Thin client for the Interactions API over fetch. Never logs request bodies or the key. */
export class GeminiClient {
  constructor(
    private readonly apiKey: string,
    private readonly fetchImpl: typeof fetch = fetch,
  ) {}

  async interact(body: Record<string, unknown>, opts: { timeoutMs: number; label: string }): Promise<InteractionResponse> {
    const payload = JSON.stringify({ ...body, store: false });
    if (Buffer.byteLength(payload) > MAX_REQUEST_BYTES) {
      throw new ProviderError("Request too large for the model (over 20 MB). Try a shorter recording.");
    }
    const delays = [1500, 4000];
    for (let attempt = 0; ; attempt++) {
      try {
        return await this.once(payload, opts);
      } catch (err) {
        const retryable = err instanceof ProviderError ? err.retryable : true;
        const delay = delays[attempt];
        if (!retryable || delay === undefined) throw err;
        console.warn(`[gemini] ${opts.label}: ${(err as Error).message}; retrying in ${delay}ms`);
        await new Promise((r) => setTimeout(r, delay));
      }
    }
  }

  private async once(payload: string, opts: { timeoutMs: number; label: string }): Promise<InteractionResponse> {
    let res: Response;
    try {
      res = await this.fetchImpl(ENDPOINT, {
        method: "POST",
        headers: { "content-type": "application/json", "x-goog-api-key": this.apiKey },
        body: payload,
        signal: AbortSignal.timeout(opts.timeoutMs),
      });
    } catch (err) {
      const name = (err as Error).name;
      throw new ProviderError(name === "TimeoutError" ? `${opts.label} timed out` : `Network error calling the model (${name})`, true);
    }
    const raw = await res.text();
    if (!res.ok) {
      let msg = raw.slice(0, 300);
      try {
        const j = JSON.parse(raw) as { error?: { message?: string; status?: string } };
        if (j.error?.message) msg = `${j.error.status ?? res.status}: ${j.error.message}`;
      } catch {
        /* keep raw snippet */
      }
      const retryable = res.status === 429 || res.status >= 500;
      throw new ProviderError(`Model API error ${res.status} (${opts.label}): ${msg}`, retryable);
    }
    const json = JSON.parse(raw) as InteractionResponse;
    if (json.status && json.status !== "completed") {
      const detail = json.errors?.map((e) => e.message).filter(Boolean).join("; ");
      throw new ProviderError(`Model returned status "${json.status}" (${opts.label})${detail ? `: ${detail}` : ""}`, json.status === "failed");
    }
    return json;
  }
}

export function outputText(res: InteractionResponse): string {
  const parts: string[] = [];
  for (const step of res.steps ?? []) {
    if (step.type !== "model_output") continue;
    for (const c of step.content ?? []) if (c.type === "text" && c.text) parts.push(c.text);
  }
  return parts.join("");
}

export function outputAudio(res: InteractionResponse): { data: string; mimeType: string } | null {
  for (const step of res.steps ?? []) {
    for (const c of step.content ?? []) {
      if (c.type === "audio" && c.data) return { data: c.data, mimeType: c.mime_type ?? "audio/wav" };
    }
  }
  return null;
}

/** Parse a JSON object out of model text (tolerates a ```json fence). */
export function parseJsonText(text: string): unknown {
  const t = text.trim().replace(/^```(?:json)?\s*/i, "").replace(/\s*```$/, "");
  return JSON.parse(t);
}

export class GeminiReasoning implements ReasoningProvider {
  readonly id = "gemini";
  constructor(
    private readonly client: GeminiClient,
    private readonly models: { reasoning: string; reasoningSmart: string },
  ) {}

  async generateJson(req: StructuredRequest): Promise<unknown> {
    const input: Record<string, unknown>[] = [{ type: "text", text: req.prompt }];
    if (req.audio) input.push({ type: "audio", data: req.audio.data.toString("base64"), mime_type: req.audio.mimeType });
    const body: Record<string, unknown> = {
      model: req.smart ? this.models.reasoningSmart : this.models.reasoning,
      system_instruction: req.system,
      input,
      response_format: { type: "text", mime_type: "application/json", schema: req.schema },
    };
    if (req.effort) body.generation_config = { thinking_level: req.effort };
    const res = await this.client.interact(body, { timeoutMs: 240_000, label: req.label });
    const text = outputText(res);
    if (!text) throw new ProviderError(`Model returned no text (${req.label})`, true);
    try {
      return parseJsonText(text);
    } catch {
      throw new ProviderError(`Model returned invalid JSON (${req.label})`, true);
    }
  }
}

export class GeminiSpeech implements SpeechProvider {
  readonly id = "gemini";
  constructor(
    private readonly client: GeminiClient,
    private readonly model: string,
  ) {}

  async synthesize(req: SpeechRequest): Promise<{ wav: Buffer }> {
    const body = {
      model: this.model,
      input: [
        {
          type: "user_input",
          content: [{ type: "text", text: req.text, annotations: [{ type: "speech_metadata", style: req.style }] }],
        },
      ],
      response_format: { type: "audio" },
      generation_config: { speech_config: [{ voice: req.voice }] },
    };
    const res = await this.client.interact(body, { timeoutMs: 180_000, label: "speech" });
    const audio = outputAudio(res);
    if (!audio) throw new ProviderError("Speech model returned no audio");
    return { wav: Buffer.from(audio.data, "base64") };
  }
}
