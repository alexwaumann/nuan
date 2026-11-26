import type { AppEnv } from "../config.js";
import { GeminiClient, GeminiReasoning, GeminiSpeech } from "./gemini.js";
import { ProviderError, type ReasoningProvider, type SpeechProvider } from "./types.js";

export * from "./types.js";

export interface Providers {
  reasoning: ReasoningProvider;
  speech: SpeechProvider;
}

/** Placeholder used when no API key is configured: the server still starts and reports a clear error per call. */
const missingKey = (): never => {
  throw new ProviderError("GEMINI_API_KEY is not set in .env");
};

export function createProviders(env: AppEnv): Providers {
  if (!env.geminiApiKey) {
    console.warn("[providers] GEMINI_API_KEY is not set; model calls will fail.");
    return {
      reasoning: { id: "none", generateJson: async () => missingKey() },
      speech: { id: "none", synthesize: async () => missingKey() },
    };
  }
  const client = new GeminiClient(env.geminiApiKey);
  return {
    reasoning: new GeminiReasoning(client, env.models),
    speech: new GeminiSpeech(client, env.models.tts),
  };
}
