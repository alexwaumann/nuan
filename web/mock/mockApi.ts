/**
 * DEV-ONLY mock of the server API (see the contract in shared/src/index.ts), as a Vite middleware.
 *
 * Mode (env MOCK_API):
 *   unset / "auto"  use the real server at 127.0.0.1:8787 when it answers /api/config, otherwise mock
 *   "1"             always mock
 *   "0"             never mock (plain proxy)
 *
 * Simulated behavior, to exercise every UI state:
 *   - new messages walk queued → extracting_audio (media only) → understanding → ready over ~8s
 *   - text containing "fail" fails during understanding
 *   - replies auto-render (unless confirmIntentFirst) ~3s after ready
 *   - renders take ~2.5s (smart: ~4.5s); tone "playful" with audio returns an audioError
 *   - same fallbacks as the server: tone absent → "auto" (the intent's suggestedTone); register and
 *     wantAudio absent → the person's default, then the settings default
 *   - SSE /events pushes a snapshot whenever something changes, closes once settled
 */
import { readFileSync } from "node:fs";
import type { IncomingMessage, ServerResponse } from "node:http";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  AppConfig,
  Contact,
  ContactInput,
  CreateMessageBody,
  IntentPatch,
  Message,
  messagePath,
  RenderRequest,
  Settings,
  type ToneChoice,
} from "@translate/shared";
import { config as seedConfig, contacts as seedContacts, makeRender, ployIntent, replyIntent, seedMessages } from "./data.ts";

const FIXTURES = join(dirname(fileURLToPath(import.meta.url)), "fixtures");

type RenderChoice = { tone?: ToneChoice; register?: CreateMessageBody["register"]; wantAudio?: boolean };
type Sim = { createdAt: number; failAt?: boolean; intent?: Message["intent"]; autoRender?: RenderChoice; autoRenderDone?: boolean };

const state = {
  config: structuredClone(seedConfig),
  contacts: structuredClone(seedContacts),
  messages: seedMessages(),
  sims: new Map<string, Sim>(),
  uploads: new Map<string, { type: string; data: Buffer }>(),
};

// Fail fast if the fixtures drift from the contract.
AppConfig.parse(state.config);
state.contacts.forEach((c) => Contact.parse(c));
state.messages.forEach((m) => Message.parse(m));

// ---------- simulation ----------

/** The server's fallbacks: tone absent → "auto"; register and wantAudio absent → the person's default, then settings. */
function resolveRender(m: Message, req: RenderChoice) {
  const s = state.config.settings;
  const contact = state.contacts.find((c) => c.id === m.contactId);
  const choice = req.tone ?? "auto";
  return {
    tone: choice === "auto" ? (m.intent?.suggestedTone ?? "warm") : choice,
    toneAuto: choice === "auto",
    register: req.register ?? contact?.defaultRegister ?? s.defaultRegister,
    wantAudio: req.wantAudio ?? contact?.defaultWantAudio ?? s.defaultWantAudio,
  };
}

function mockRender(m: Message, req: RenderChoice) {
  const r = resolveRender(m, req);
  return makeRender(m.id, r.tone, {
    audio: r.wantAudio,
    register: r.register,
    toneAuto: r.toneAuto,
    drift: r.tone === "affectionate",
    audioError: r.wantAudio && r.tone === "playful" ? "TTS quota exceeded (simulated)." : undefined,
  });
}

function advance(m: Message): Message {
  const sim = state.sims.get(m.id);
  if (!sim) return m;
  const t = Date.now() - sim.createdAt;
  const media = m.inputKind !== "text";
  const tExtract = 1500;
  const tUnderstand = media ? 4000 : 1500;
  const tReady = tUnderstand + 4000;
  if (m.status === "ready" || m.status === "failed") {
    // fall through to auto-render
  } else if (t < tExtract) m.status = "queued";
  else if (t < tUnderstand && media) m.status = "extracting_audio";
  else if (t < tReady) {
    m.status = "understanding";
    if (media && !m.audioMediaId) m.audioMediaId = `upl-${m.id}`;
  } else if (sim.failAt) {
    m.status = "failed";
    m.error = "The language model couldn't make sense of this message (simulated failure: the text contained “fail”).";
  } else {
    m.status = "ready";
    m.intent = sim.intent ?? makeIntent(m);
  }
  if (m.status === "ready" && sim.autoRender && !sim.autoRenderDone && t > tReady + 3000) {
    sim.autoRenderDone = true;
    m.renders.unshift(mockRender(m, sim.autoRender));
  }
  return m;
}

function settled(m: Message): boolean {
  const sim = state.sims.get(m.id);
  if (m.status === "failed") return true;
  if (m.status !== "ready") return false;
  return !sim?.autoRender || !!sim.autoRenderDone;
}

function makeIntent(m: Message) {
  if (m.direction === "reply") {
    const text = m.inputText ?? replyIntent.transcript;
    return { ...replyIntent, transcript: text, literalTranslation: text, gist: m.inputText ? `You want to say: ${m.inputText}` : replyIntent.gist };
  }
  if (m.inputText) return { ...ployIntent, transcript: m.inputText, tokens: ployIntent.tokens.slice(0, 6), confidence: 0.74 };
  return ployIntent;
}

// ---------- helpers ----------

function send(res: ServerResponse, status: number, body: unknown) {
  res.statusCode = status;
  res.setHeader("Content-Type", "application/json; charset=utf-8");
  res.setHeader("X-Mock-Api", "1");
  res.end(JSON.stringify(body));
}
const fail = (res: ServerResponse, status: number, error: string) => send(res, status, { error });

function readBody(req: IncomingMessage): Promise<Buffer> {
  return new Promise((resolve, reject) => {
    const chunks: Buffer[] = [];
    req.on("data", (c: Buffer) => chunks.push(c));
    req.on("end", () => resolve(Buffer.concat(chunks)));
    req.on("error", reject);
  });
}
async function readJson(req: IncomingMessage): Promise<unknown> {
  const b = await readBody(req);
  return b.length ? JSON.parse(b.toString("utf8")) : {};
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const newId = (p: string) => `${p}-${Date.now().toString(36)}${Math.random().toString(36).slice(2, 6)}`;

function serveFile(req: IncomingMessage, res: ServerResponse, path: string, type: string, download: boolean, name: string) {
  const data = readFileSync(path);
  serveBuffer(req, res, data, type, download, name);
}
function serveBuffer(req: IncomingMessage, res: ServerResponse, data: Buffer, type: string, download: boolean, name: string) {
  res.setHeader("Content-Type", type);
  res.setHeader("Accept-Ranges", "bytes");
  if (download) res.setHeader("Content-Disposition", `attachment; filename="${name}"`);
  const range = /bytes=(\d*)-(\d*)/.exec(req.headers.range ?? "");
  if (range) {
    const start = range[1] ? Number(range[1]) : 0;
    const end = range[2] ? Math.min(Number(range[2]), data.length - 1) : data.length - 1;
    res.statusCode = 206;
    res.setHeader("Content-Range", `bytes ${start}-${end}/${data.length}`);
    res.setHeader("Content-Length", String(end - start + 1));
    res.end(data.subarray(start, end + 1));
    return;
  }
  res.setHeader("Content-Length", String(data.length));
  res.end(data);
}

async function createMessage(body: CreateMessageBody, file: { type: string; name: string } | null, connectorId = "web"): Promise<Message> {
  const s = state.config.settings;
  const contact = state.contacts.find((c) => c.id === body.contactId);
  const other = contact?.lang ?? s.otherLang;
  const kind: Message["inputKind"] = file ? (file.type.startsWith("video/") || /\.(mov|mp4|m4v)$/i.test(file.name) ? "video" : "audio") : "text";
  const m: Message = {
    id: newId("m"),
    connectorId,
    contactId: body.contactId ?? null,
    direction: body.direction,
    sourceLang: body.sourceLang ?? (body.direction === "understand" ? other : s.ownerLang),
    targetLang: body.targetLang ?? (body.direction === "understand" ? s.ownerLang : other),
    inputKind: kind,
    inputText: body.text ?? null,
    audioMediaId: null,
    status: "queued",
    error: null,
    intent: null,
    intentEdited: false,
    renders: [],
    createdAt: new Date().toISOString(),
  };
  state.messages.unshift(m);
  state.sims.set(m.id, {
    createdAt: Date.now(),
    failAt: /fail/i.test(body.text ?? ""),
    autoRender: body.direction === "reply" && !s.confirmIntentFirst ? { tone: body.tone, register: body.register, wantAudio: body.wantAudio } : undefined,
  });
  return m;
}

async function parseMultipart(req: IncomingMessage) {
  const buf = await readBody(req);
  const form = await new Request("http://mock.local/", { method: "POST", headers: { "content-type": req.headers["content-type"] ?? "" }, body: new Uint8Array(buf) }).formData();
  const fields: Record<string, unknown> = {};
  let file: File | null = null;
  for (const [k, v] of form.entries()) {
    if (typeof v === "string") fields[k] = v === "true" ? true : v === "false" ? false : v;
    else if (k === "file") file = v;
  }
  return { fields, file };
}

// ---------- router ----------

async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
  const url = new URL(req.url ?? "/", "http://mock.local");
  const p = url.pathname;
  const method = req.method ?? "GET";
  let mm: RegExpExecArray | null;

  if (p === "/api/config" && method === "GET") return send(res, 200, state.config);

  if (p === "/api/settings" && method === "PUT") {
    const patch = Settings.partial().safeParse(await readJson(req));
    if (!patch.success) return fail(res, 400, "Invalid settings.");
    state.config.settings = { ...state.config.settings, ...patch.data };
    return send(res, 200, state.config.settings);
  }

  if (p === "/api/messages" && method === "GET") {
    const contactId = url.searchParams.get("contactId");
    const limit = Number(url.searchParams.get("limit") ?? 50);
    const before = url.searchParams.get("before");
    let items = state.messages.map(advance);
    if (contactId) items = items.filter((m) => m.contactId === contactId);
    if (before) items = items.filter((m) => m.createdAt < before);
    items.sort((a, b) => b.createdAt.localeCompare(a.createdAt));
    return send(res, 200, { items: items.slice(0, limit) });
  }

  if (p === "/api/messages" && method === "POST") {
    const ct = req.headers["content-type"] ?? "";
    if (ct.startsWith("multipart/form-data")) {
      const { fields, file } = await parseMultipart(req);
      const body = CreateMessageBody.safeParse(fields);
      if (!body.success) return fail(res, 400, `Invalid fields: ${body.error.issues[0]?.message}`);
      if (!file && !body.data.text) return fail(res, 400, "Send a file or text.");
      const m = await createMessage(body.data, file ? { type: file.type, name: file.name } : null);
      if (file) state.uploads.set(`upl-${m.id}`, { type: file.type || "application/octet-stream", data: Buffer.from(await file.arrayBuffer()) });
      return send(res, 201, m);
    }
    const body = CreateMessageBody.safeParse(await readJson(req));
    if (!body.success) return fail(res, 400, `Invalid body: ${body.error.issues[0]?.message}`);
    if (!body.data.text?.trim()) return fail(res, 400, "Text is empty.");
    return send(res, 201, await createMessage(body.data, null));
  }

  if ((mm = /^\/api\/messages\/([^/]+)(\/[a-z]+)?$/.exec(p))) {
    const id = decodeURIComponent(mm[1]!);
    const sub = mm[2] ?? "";
    const m = state.messages.find((x) => x.id === id);
    if (!m) return fail(res, 404, "Message not found.");
    advance(m);

    if (sub === "" && method === "GET") return send(res, 200, m);
    if (sub === "" && method === "DELETE") {
      state.messages = state.messages.filter((x) => x.id !== id);
      return send(res, 200, { ok: true });
    }
    if (sub === "/events" && method === "GET") {
      res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-cache", Connection: "keep-alive", "X-Mock-Api": "1" });
      let last = "";
      const tick = () => {
        const cur = state.messages.find((x) => x.id === id);
        if (!cur) return res.end();
        const snap = JSON.stringify(advance(cur));
        if (snap !== last) {
          res.write(`data: ${snap}\n\n`);
          last = snap;
        }
        if (settled(cur)) {
          clearInterval(timer);
          res.end();
        }
      };
      const timer = setInterval(tick, 600);
      req.on("close", () => clearInterval(timer));
      tick();
      return;
    }
    if (sub === "/intent" && method === "PATCH") {
      const patch = IntentPatch.safeParse(await readJson(req));
      if (!patch.success) return fail(res, 400, `Invalid intent edit: ${patch.error.issues[0]?.message}`);
      if (!m.intent) return fail(res, 409, "This message has no intent yet.");
      await sleep(400);
      m.intent = { ...m.intent, ...patch.data };
      m.intentEdited = true;
      return send(res, 200, m);
    }
    if (sub === "/reunderstand" && method === "POST") {
      const body = (await readJson(req)) as { smart?: boolean };
      m.status = "understanding";
      m.error = null;
      m.intentEdited = false;
      const prevIntent = m.intent;
      m.intent = null;
      state.sims.set(m.id, {
        createdAt: Date.now() - (m.inputKind === "text" ? 1500 : 4000),
        failAt: m.id === "m-failed",
        // The stronger model reads the same message with more confidence.
        intent: prevIntent ? { ...prevIntent, confidence: body.smart ? Math.min(0.97, prevIntent.confidence + 0.3) : prevIntent.confidence } : undefined,
      });
      return send(res, 200, m);
    }
    if (sub === "/renders" && method === "POST") {
      const r = RenderRequest.safeParse(await readJson(req));
      if (!r.success) return fail(res, 400, `Invalid render request: ${r.error.issues[0]?.message}`);
      if (!m.intent) return fail(res, 409, "Can't write a reply before the meaning is ready.");
      await sleep(r.data.smart ? 4500 : 2500);
      const render = mockRender(m, r.data);
      m.renders.unshift(render);
      return send(res, 201, render);
    }
    return fail(res, 405, "Method not allowed.");
  }

  if ((mm = /^\/api\/media\/([^/]+)$/.exec(p)) && method === "GET") {
    const id = decodeURIComponent(mm[1]!);
    const dl = url.searchParams.get("download") === "1";
    const up = state.uploads.get(id);
    if (up && up.type.startsWith("audio/")) return serveBuffer(req, res, up.data, up.type, dl, `${id}`);
    if (id.startsWith("card-")) return serveFile(req, res, join(FIXTURES, "card.mp4"), "video/mp4", dl, `${id}.mp4`);
    if (id.startsWith("aud-")) return serveFile(req, res, join(FIXTURES, "reply.m4a"), "audio/mp4", dl, `${id}.m4a`);
    if (id.startsWith("src-") || id.startsWith("upl-")) return serveFile(req, res, join(FIXTURES, "source.m4a"), "audio/mp4", dl, `${id}.m4a`);
    return fail(res, 404, "Media not found.");
  }

  if (p === "/api/contacts" && method === "GET") return send(res, 200, { items: state.contacts });
  if (p === "/api/contacts" && method === "POST") {
    const c = ContactInput.safeParse(await readJson(req));
    if (!c.success) return fail(res, 400, `Invalid contact: ${c.error.issues[0]?.message}`);
    const created = { id: newId("c"), ...c.data };
    state.contacts.push(created);
    return send(res, 201, created);
  }
  if ((mm = /^\/api\/contacts\/([^/]+)$/.exec(p))) {
    const id = decodeURIComponent(mm[1]!);
    const idx = state.contacts.findIndex((c) => c.id === id);
    if (idx < 0) return fail(res, 404, "Contact not found.");
    if (method === "PUT") {
      const c = ContactInput.partial().safeParse(await readJson(req));
      if (!c.success) return fail(res, 400, `Invalid contact: ${c.error.issues[0]?.message}`);
      state.contacts[idx] = { ...state.contacts[idx]!, ...c.data };
      return send(res, 200, state.contacts[idx]);
    }
    if (method === "DELETE") {
      state.contacts.splice(idx, 1);
      return send(res, 200, { ok: true });
    }
  }

  if (p === "/api/shortcuts/ingest" && method === "POST") {
    const ct = req.headers["content-type"] ?? "";
    let file: { type: string; name: string } = { type: ct || "video/mp4", name: "shared.mov" };
    if (ct.startsWith("multipart/form-data")) {
      const parsed = await parseMultipart(req);
      if (parsed.file) file = { type: parsed.file.type, name: parsed.file.name };
    } else await readBody(req);
    const direction = url.searchParams.get("direction") === "reply" ? "reply" : "understand";
    const m = await createMessage({ direction, contactId: url.searchParams.get("contactId") ?? undefined }, file, "shortcut");
    const origin = `http://${req.headers.host ?? "localhost:5173"}`;
    return send(res, 201, { messageId: m.id, url: origin + messagePath(m.id) });
  }

  return fail(res, 404, `No mock route for ${method} ${p}`);
}

// ---------- mode + plugin ----------

let probe: { at: number; up: boolean } | null = null;
async function realServerUp(REAL: string): Promise<boolean> {
  if (probe && Date.now() - probe.at < 5000) return probe.up;
  let up = false;
  try {
    const r = await fetch(`${REAL}/api/config`, { signal: AbortSignal.timeout(600) });
    up = r.ok;
  } catch {
    up = false;
  }
  if (!probe || probe.up !== up) console.log(`[mock-api] real server ${up ? "reachable → proxying /api" : "not reachable → serving mock /api"}`);
  probe = { at: Date.now(), up };
  return up;
}

export function mockApiPlugin(mode: string | undefined, apiTarget = "http://127.0.0.1:8787") {
  const setting = (mode ?? "auto").toLowerCase();
  const middleware = async (req: IncomingMessage, res: ServerResponse, next: () => void) => {
    if (!req.url?.startsWith("/api/")) return next();
    if (setting === "0" || setting === "off") return next();
    if (setting !== "1" && setting !== "on" && (await realServerUp(apiTarget))) return next();
    try {
      await handle(req, res);
    } catch (err) {
      console.error("[mock-api]", err);
      if (!res.headersSent) fail(res, 500, "Mock API crashed: " + String(err));
    }
  };
  return {
    name: "translate-mock-api",
    apply: "serve" as const,
    configureServer(server: { middlewares: { use: (fn: typeof middleware) => void } }) {
      console.log(`[mock-api] mode: ${setting} (set MOCK_API=1 to force, 0 to disable)`);
      server.middlewares.use(middleware);
    },
    configurePreviewServer(server: { middlewares: { use: (fn: typeof middleware) => void } }) {
      server.middlewares.use(middleware);
    },
  };
}

