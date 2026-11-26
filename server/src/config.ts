import path from "node:path";
import { fileURLToPath } from "node:url";

/** Absolute path of the `server/` package directory. */
export const SERVER_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
export const REPO_ROOT = path.resolve(SERVER_ROOT, "..");

export interface AppEnv {
  port: number;
  host: string;
  dataDir: string;
  geminiApiKey: string | undefined;
  models: {
    reasoning: string;
    reasoningSmart: string;
    tts: string;
  };
  shortcutToken: string | undefined;
  allowedTailscaleLogin: string | undefined;
  webDist: string;
  maxUploadBytes: number;
}

const nonEmpty = (v: string | undefined) => (v && v.trim() ? v.trim() : undefined);

export function loadEnv(env: NodeJS.ProcessEnv = process.env): AppEnv {
  const dataDir = nonEmpty(env.DATA_DIR);
  return {
    port: Number(nonEmpty(env.PORT) ?? 8787),
    // Never listen on anything but loopback: remote access goes through Tailscale Serve.
    host: "127.0.0.1",
    dataDir: dataDir ? path.resolve(REPO_ROOT, dataDir) : path.join(REPO_ROOT, "data"),
    geminiApiKey: nonEmpty(env.GEMINI_API_KEY),
    models: {
      reasoning: nonEmpty(env.MODEL_REASONING) ?? "gemini-4-hydrogen",
      reasoningSmart: nonEmpty(env.MODEL_REASONING_SMART) ?? "gemini-4-neon",
      tts: nonEmpty(env.MODEL_TTS) ?? "gemini-3.8-flash-tts",
    },
    shortcutToken: nonEmpty(env.SHORTCUT_TOKEN),
    allowedTailscaleLogin: nonEmpty(env.ALLOWED_TAILSCALE_LOGIN),
    webDist: path.join(REPO_ROOT, "web", "dist"),
    maxUploadBytes: 500 * 1024 * 1024,
  };
}
