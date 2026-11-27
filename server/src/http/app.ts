import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import { Readable } from "node:stream";
import { getConnInfo } from "@hono/node-server/conninfo";
import { Hono, type Context } from "hono";
import { streamSSE } from "hono/streaming";
import { z, ZodError } from "zod";
import {
  ContactInput,
  CreateMessageBody,
  IntentPatch,
  RenderRequest,
  Settings,
  ToneChoice,
  messagePath,
  type AppConfig,
  type Message,
} from "@translate/shared";
import type { AppEnv } from "../config.js";
import { DEFAULT_CONNECTOR_ID, type ConnectorRegistry } from "../connectors/index.js";
import { deriveLangs, deriveTone } from "../defaults.js";
import { HttpError } from "../errors.js";
import { listLanguages, requireLanguage } from "../languages/index.js";
import { MediaError, probe } from "../media/ffmpeg.js";
import type { MediaStore } from "../media/store.js";
import { userMessage, type Pipeline } from "../pipeline/index.js";
import { CONTACT_FIELD_DEFAULTS, type Store } from "../store.js";
import { tonePresets } from "../tones.js";
import { VOICES, isKnownVoice } from "../voices.js";
import { checkAccess, publicOrigin, tokenMatches } from "./auth.js";
import { parseRange } from "./range.js";
import { staticHandler } from "./static.js";
import { receiveMultipart, receiveRaw, type ReceivedFile } from "./upload.js";

export interface AppDeps {
  env: AppEnv;
  store: Store;
  media: MediaStore;
  pipeline: Pipeline;
  connectors: ConnectorRegistry;
}

type CreateInput = z.infer<typeof CreateMessageBody>;

/** RenderRequest as received: tone may be omitted and then means "auto". */
const RenderRequestBody = RenderRequest.extend({ tone: ToneChoice.optional() });

/** Multipart/query values are strings; turn them into a CreateMessageBody candidate. */
export function formToCreateBody(fields: Record<string, string | undefined>): unknown {
  const out: Record<string, unknown> = {};
  for (const [k, v] of Object.entries(fields)) {
    if (v === undefined || v === "") continue;
    out[k] = k === "wantAudio" ? v === "true" || v === "1" : v;
  }
  return out;
}

function parseOr400<T extends z.ZodType>(schema: T, value: unknown): z.infer<T> {
  const r = schema.safeParse(value);
  if (!r.success) throw new HttpError(400, r.error.issues.map((i) => `${i.path.join(".") || "body"}: ${i.message}`).join("; "));
  return r.data;
}

async function readJson(c: Context): Promise<unknown> {
  try {
    return await c.req.json();
  } catch {
    throw new HttpError(400, "Body must be JSON.");
  }
}

/** Serve a file with HTTP Range support (iOS Safari requires it for media). */
function sendFile(c: Context, file: string, size: number, headers: Record<string, string>): Response {
  const range = parseRange(c.req.header("range"), size);
  if (range.kind === "unsatisfiable") {
    return new Response(null, { status: 416, headers: { ...headers, "content-range": `bytes */${size}` } });
  }
  const [start, end, status] = range.kind === "partial" ? [range.start, range.end, 206] : [0, size - 1, 200];
  headers["content-length"] = String(size === 0 ? 0 : end - start + 1);
  if (range.kind === "partial") headers["content-range"] = `bytes ${start}-${end}/${size}`;
  const body =
    c.req.method === "HEAD" || size === 0
      ? null
      : (Readable.toWeb(fs.createReadStream(file, { start, end })) as unknown as ReadableStream);
  return new Response(body, { status, headers });
}

export function createApp(deps: AppDeps) {
  const { env, store, media, pipeline, connectors } = deps;
  const app = new Hono();

  app.onError((err, c) => {
    if (err instanceof HttpError) return c.json({ error: err.message }, err.status as 400);
    if (err instanceof ZodError) return c.json({ error: err.issues.map((i) => i.message).join("; ") }, 400);
    if (err instanceof MediaError) return c.json({ error: err.message }, 422);
    console.error("[http]", err);
    return c.json({ error: userMessage(err) }, 500);
  });

  // ---------- access control ----------
  app.use("/api/*", async (c, next) => {
    let remote: string | undefined;
    try {
      remote = getConnInfo(c).remote.address;
    } catch {
      remote = undefined;
    }
    const access = checkAccess({ allowedLogin: env.allowedTailscaleLogin, remoteAddr: remote, header: (n) => c.req.header(n) });
    if (!access.ok) return c.json({ error: access.reason }, 403);
    await next();
  });

  // ---------- config & settings ----------
  app.get("/api/config", (c) => {
    const cfg: AppConfig = {
      tones: tonePresets(),
      languages: listLanguages(),
      voices: VOICES.map(({ id, label }) => ({ id, label })),
      settings: store.getSettings(),
      connectors: connectors.describe(),
    };
    return c.json(cfg);
  });

  app.put("/api/settings", async (c) => {
    const patch = parseOr400(Settings.partial(), await readJson(c));
    const next = parseOr400(Settings, { ...store.getSettings(), ...patch });
    requireLanguage(next.ownerLang);
    requireLanguage(next.otherLang);
    if (!isKnownVoice(next.voice)) throw new HttpError(400, `Unknown voice "${next.voice}".`);
    store.saveSettings(next);
    if (patch.retentionDays !== undefined) void media.sweep(next.retentionDays);
    return c.json(next);
  });

  // ---------- messages ----------
  async function createMessage(input: CreateInput, file: ReceivedFile | null, connectorId = DEFAULT_CONNECTOR_ID): Promise<Message> {
    try {
      const settings = store.getSettings();
      const contact = input.contactId ? store.getContact(input.contactId) : null;
      if (input.contactId && !contact) throw new HttpError(400, "Unknown contactId.");
      const langs = deriveLangs(input.direction, settings, contact, input);
      requireLanguage(langs.sourceLang);
      requireLanguage(langs.targetLang);
      const text = input.text?.trim() || null;
      let inputKind: Message["inputKind"] = "text";
      if (file) {
        const info = await probe(file.path);
        if (!info.hasAudio) throw new HttpError(400, info.hasVideo ? "This video has no audio track, so there is nothing to translate." : "This file has no audio track.");
        inputKind = info.hasVideo ? "video" : "audio";
      } else if (!text) {
        throw new HttpError(400, "Provide text or an audio/video file.");
      }
      const id = store.insertMessage({
        connectorId,
        contactId: contact?.id ?? null,
        direction: input.direction,
        sourceLang: langs.sourceLang,
        targetLang: langs.targetLang,
        inputKind,
        inputText: text,
        pendingUpload: file?.path ?? null,
        // Replies always render once the intent is ready; tone, register and audio resolve at render time.
        autoRender: input.direction === "reply" ? { tone: input.tone, register: input.register, wantAudio: input.wantAudio } : null,
      });
      pipeline.enqueue(id);
      return store.getMessage(id)!;
    } catch (err) {
      if (file) await fsp.rm(file.path, { force: true });
      throw err;
    }
  }

  app.post("/api/messages", async (c) => {
    const ct = c.req.header("content-type") ?? "";
    if (ct.startsWith("multipart/form-data")) {
      const { fields, file } = await receiveMultipart(c.req.raw, () => media.uploadPath(), env.maxUploadBytes);
      let body: CreateInput;
      try {
        body = parseOr400(CreateMessageBody, formToCreateBody(fields));
      } catch (err) {
        if (file) await fsp.rm(file.path, { force: true });
        throw err;
      }
      return c.json(await createMessage(body, file), 201);
    }
    const body = parseOr400(CreateMessageBody, await readJson(c));
    return c.json(await createMessage(body, null), 201);
  });

  app.get("/api/messages", (c) => {
    const limit = c.req.query("limit");
    const items = store.listMessages({
      contactId: c.req.query("contactId") || undefined,
      limit: limit ? Number(limit) || undefined : undefined,
      before: c.req.query("before") || undefined,
    });
    return c.json({ items });
  });

  const mustGet = (id: string) => {
    const m = store.getMessage(id);
    if (!m) throw new HttpError(404, "Message not found");
    return m;
  };

  app.get("/api/messages/:id", (c) => c.json(mustGet(c.req.param("id"))));

  app.get("/api/messages/:id/events", (c) => {
    const id = c.req.param("id");
    mustGet(id);
    c.header("x-accel-buffering", "no");
    return streamSSE(c, async (stream) => {
      let dirty = true;
      let aborted = false;
      let wake: (() => void) | null = null;
      const unsubscribe = pipeline.jobs.subscribe(id, () => {
        dirty = true;
        wake?.();
      });
      stream.onAbort(() => {
        aborted = true;
        wake?.();
      });
      try {
        while (!aborted) {
          if (dirty) {
            dirty = false;
            const m = store.getMessage(id);
            if (!m) break;
            await stream.writeSSE({ data: JSON.stringify(m) });
            if ((m.status === "ready" || m.status === "failed") && !pipeline.jobs.isBusy(id)) break;
            continue;
          }
          const timedOut = await new Promise<boolean>((resolve) => {
            const t = setTimeout(() => resolve(true), 15_000);
            wake = () => {
              clearTimeout(t);
              resolve(false);
            };
          });
          wake = null;
          if (timedOut && !aborted) await stream.write(": keepalive\n\n");
        }
      } finally {
        unsubscribe();
      }
    });
  });

  app.patch("/api/messages/:id/intent", async (c) => {
    const id = c.req.param("id");
    pipeline.patchIntent(id, parseOr400(IntentPatch, await readJson(c)));
    return c.json(mustGet(id));
  });

  app.post("/api/messages/:id/reunderstand", async (c) => {
    const id = c.req.param("id");
    const raw = c.req.header("content-length") === "0" ? {} : await c.req.json().catch(() => ({}));
    const { smart } = parseOr400(z.object({ smart: z.boolean().optional() }), raw);
    pipeline.reunderstand(id, smart ?? false);
    return c.json(mustGet(id));
  });

  app.post("/api/messages/:id/renders", async (c) => {
    const id = c.req.param("id");
    const req = parseOr400(RenderRequestBody, await readJson(c));
    return c.json(await pipeline.render(id, { ...req, tone: deriveTone(req.tone) }), 201);
  });

  app.delete("/api/messages/:id", async (c) => {
    const id = c.req.param("id");
    mustGet(id);
    if (pipeline.jobs.isBusy(id)) await pipeline.jobs.settle(id);
    await media.deleteForMessage(id);
    store.deleteMessage(id);
    return c.json({ ok: true });
  });

  // ---------- media ----------
  app.get("/api/media/:id", (c) => {
    const f = media.resolve(c.req.param("id"));
    if (!f) throw new HttpError(404, "Media not found (it may have been removed by the retention policy).");
    const headers: Record<string, string> = {
      "content-type": f.mime,
      "accept-ranges": "bytes",
      "cache-control": "private, max-age=86400",
    };
    if (c.req.query("download")) {
      const ext = path.extname(f.path);
      headers["content-disposition"] = `attachment; filename="translate-${c.req.param("id")}${ext}"`;
    }
    return sendFile(c, f.path, f.size, headers);
  });

  // Audition clip for a voice (generated on first request, then cached).
  app.get("/api/voices/:id/sample", async (c) => {
    const voice = c.req.param("id");
    if (!isKnownVoice(voice)) throw new HttpError(404, "Unknown voice.");
    const lang = c.req.query("lang") ?? store.getSettings().otherLang;
    const file = await pipeline.voiceSample(voice, lang);
    const { size } = await fsp.stat(file);
    return sendFile(c, file, size, { "content-type": "audio/mp4", "accept-ranges": "bytes", "cache-control": "private, max-age=86400" });
  });

  // ---------- contacts ----------
  app.get("/api/contacts", (c) => c.json({ items: store.listContacts() }));

  app.post("/api/contacts", async (c) => {
    // Fields added after the first release default like stored rows do, so an older (cached) client can still create contacts.
    const input = parseOr400(ContactInput, { ...CONTACT_FIELD_DEFAULTS, ...((await readJson(c)) as object) });
    requireLanguage(input.lang);
    return c.json(store.createContact(input), 201);
  });

  app.put("/api/contacts/:id", async (c) => {
    const id = c.req.param("id");
    const existing = store.getContact(id);
    if (!existing) throw new HttpError(404, "Contact not found");
    const patch = parseOr400(ContactInput.partial(), await readJson(c));
    const { id: _ignored, ...rest } = existing;
    const next = parseOr400(ContactInput, { ...rest, ...patch });
    requireLanguage(next.lang);
    return c.json(store.updateContact(id, next));
  });

  app.delete("/api/contacts/:id", (c) => {
    const id = c.req.param("id");
    if (!store.getContact(id)) throw new HttpError(404, "Contact not found");
    store.deleteContact(id);
    return c.json({ ok: true });
  });

  // ---------- iOS Shortcut ingest ----------
  app.post("/api/shortcuts/ingest", async (c) => {
    if (!tokenMatches(env.shortcutToken, c.req.header("x-app-token"))) throw new HttpError(401, "Missing or wrong X-App-Token.");
    const q = {
      direction: c.req.query("direction") || "understand",
      sourceLang: c.req.query("sourceLang"),
      targetLang: c.req.query("targetLang"),
      contactId: c.req.query("contactId"),
      tone: c.req.query("tone"),
      register: c.req.query("register"),
      wantAudio: c.req.query("wantAudio"),
    };
    const ct = (c.req.header("content-type") ?? "").toLowerCase();
    let file: ReceivedFile | null = null;
    let fields: Record<string, string | undefined> = { ...q };
    if (ct.startsWith("multipart/form-data")) {
      const r = await receiveMultipart(c.req.raw, () => media.uploadPath(), env.maxUploadBytes);
      file = r.file;
      fields = { ...r.fields, ...Object.fromEntries(Object.entries(q).filter(([, v]) => v !== undefined)) };
    } else if (ct.startsWith("text/plain")) {
      fields.text = await c.req.text();
    } else if (ct.startsWith("application/json")) {
      const j = (await readJson(c)) as Record<string, unknown>;
      fields = { ...Object.fromEntries(Object.entries(j).map(([k, v]) => [k, typeof v === "string" ? v : String(v)])), ...Object.fromEntries(Object.entries(q).filter(([, v]) => v !== undefined)) };
    } else {
      file = await receiveRaw(c.req.raw, media.uploadPath(), env.maxUploadBytes);
    }
    let body: CreateInput;
    try {
      body = parseOr400(CreateMessageBody, formToCreateBody(fields));
    } catch (err) {
      if (file) await fsp.rm(file.path, { force: true });
      throw err;
    }
    const msg = await createMessage(body, file);
    const origin = publicOrigin((n) => c.req.header(n), `${env.host}:${env.port}`);
    return c.json({ messageId: msg.id, url: `${origin}${messagePath(msg.id)}` }, 201);
  });

  app.all("/api/*", (c) => c.json({ error: "Not found" }, 404));

  // ---------- built web app ----------
  if (fs.existsSync(path.join(env.webDist, "index.html"))) {
    const serve = staticHandler(env.webDist);
    app.get("*", serve);
  }

  return app;
}
