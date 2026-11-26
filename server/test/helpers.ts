import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import type { AppEnv } from "../src/config.js";
import { createConnectors } from "../src/connectors/index.js";
import { openDb } from "../src/db/index.js";
import { createApp } from "../src/http/app.js";
import { run } from "../src/media/ffmpeg.js";
import { MediaStore } from "../src/media/store.js";
import { Pipeline } from "../src/pipeline/index.js";
import type { Providers, StructuredRequest } from "../src/providers/index.js";
import { Store } from "../src/store.js";

export function tmpDir(prefix = "translate-test-") {
  return fs.mkdtempSync(path.join(os.tmpdir(), prefix));
}

/** A short "screen recording": H.264 video + stereo 44.1 kHz AAC tone. */
export async function makeScreenRecording(file: string, opts: { audio?: boolean; silent?: boolean } = {}) {
  const args = ["-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "testsrc=s=320x240:r=10:d=2"];
  if (opts.audio !== false) {
    args.push("-f", "lavfi", "-i", opts.silent ? "anullsrc=r=44100:cl=stereo:d=2" : "sine=f=440:r=44100:d=2");
    args.push("-ac", "2", "-c:a", "aac", "-shortest");
  }
  args.push("-c:v", "libx264", "-pix_fmt", "yuv420p", file);
  await run("ffmpeg", args);
}

export async function makeWav(file: string, seconds = 1) {
  await run("ffmpeg", ["-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", `sine=f=300:r=24000:d=${seconds}`, "-ac", "1", "-c:a", "pcm_s16le", file]);
}

export const fakeIntent = (overrides: Record<string, unknown> = {}) => ({
  sourceLang: "th",
  transcript: "คิดถึงเหมือนกันนะ",
  tokens: [{ surface: "คิดถึง", romanization: "khít-thǔeng", gloss: "miss" }],
  gist: "She misses you too.",
  speechActs: [{ type: "express_feeling", content: "misses you too", needsReply: false }],
  emotion: { primary: "affection", intensity: 2, evidence: "นะ softens" },
  stance: { register: "casual", directness: "direct", sincerity: "literal" },
  implied: [],
  culturalNotes: ["นะ softens"],
  mustPreserve: [],
  ambiguities: [],
  literalTranslation: "Miss same too na",
  speakerGender: "female",
  confidence: 0.9,
  ...overrides,
});

export interface FakeCalls {
  reasoning: StructuredRequest[];
  speech: number;
}

export function fakeProviders(wavFile: string, opts: { failSpeech?: boolean; badFirstIntent?: boolean } = {}): { providers: Providers; calls: FakeCalls } {
  const calls: FakeCalls = { reasoning: [], speech: 0 };
  let intentCalls = 0;
  const providers: Providers = {
    reasoning: {
      id: "fake",
      async generateJson(req) {
        calls.reasoning.push(req);
        switch (req.label) {
          case "understand":
            intentCalls++;
            if (opts.badFirstIntent && intentCalls === 1) return { gist: 42 };
            return fakeIntent(req.prompt.includes("I had") ? { sourceLang: "en", transcript: "I had fun" } : {});
          case "render":
            return { text: "วันนี้สนุกมากเลย 555", textForSpeech: "วันนี้สนุกมากกก 555", romanization: "wan-níi sà-nùk mâak loei", choices: ["เลย adds warmth"], alternates: [{ label: "shorter", text: "สนุกมาก" }] };
          case "back-translation":
            return { backTranslation: "Today was so much fun haha" };
          case "drift-check":
            return { driftNotes: [] };
          default:
            throw new Error(`unexpected ${req.label}`);
        }
      },
    },
    speech: {
      id: "fake",
      async synthesize() {
        calls.speech++;
        if (opts.failSpeech) throw new Error("tts down");
        return { wav: fs.readFileSync(wavFile) };
      },
    },
  };
  return { providers, calls };
}

export function makeTestApp(providers: Providers, envOverrides: Partial<AppEnv> = {}) {
  const dataDir = tmpDir();
  const env: AppEnv = {
    port: 0,
    host: "127.0.0.1",
    dataDir,
    geminiApiKey: undefined,
    models: { reasoning: "r", reasoningSmart: "rs", tts: "t" },
    shortcutToken: undefined,
    allowedTailscaleLogin: undefined,
    webDist: path.join(dataDir, "no-web"),
    maxUploadBytes: 500 * 1024 * 1024,
    ...envOverrides,
  };
  const { db, sqlite } = openDb(dataDir);
  const store = new Store(db);
  const media = new MediaStore(dataDir, store);
  const pipeline = new Pipeline(store, media, providers);
  const app = createApp({ env, store, media, pipeline, connectors: createConnectors(store, media) });
  /** Simulates @hono/node-server bindings for a direct loopback connection. */
  const loopback = { incoming: { socket: { remoteAddress: "127.0.0.1" } } };
  const request = (p: string, init?: RequestInit, bindings: unknown = loopback) => app.request(p, init, bindings as never);
  return { env, store, media, pipeline, app, sqlite, dataDir, request };
}
