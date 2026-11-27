import fs from "node:fs";
import path from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import type { Message, Render } from "@translate/shared";
import { fakeProviders, makeScreenRecording, makeTestApp, makeWav, tmpDir } from "./helpers.js";

const fixtures = tmpDir("translate-fixtures-");
const wav = path.join(fixtures, "tts.wav");
const rec = path.join(fixtures, "rec.mp4");
const noAudio = path.join(fixtures, "noaudio.mp4");

beforeAll(async () => {
  await makeWav(wav, 1);
  await makeScreenRecording(rec);
  await makeScreenRecording(noAudio, { audio: false });
});

const json = (body: unknown, method = "POST"): RequestInit => ({ method, headers: { "content-type": "application/json" }, body: JSON.stringify(body) });

async function settled(t: ReturnType<typeof makeTestApp>, id: string): Promise<Message> {
  await t.pipeline.jobs.settle(id);
  return (await (await t.request(`/api/messages/${id}`)).json()) as Message;
}

describe("HTTP API (fake providers)", () => {
  it("config lists tones, languages, voices, settings defaults, connectors", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const cfg = await (await t.request("/api/config")).json();
    expect(cfg.tones).toHaveLength(8);
    expect(cfg.languages.map((l: { code: string }) => l.code)).toEqual(expect.arrayContaining(["th", "en"]));
    expect(cfg.settings).toMatchObject({ ownerLang: "en", otherLang: "th", ownerGender: "male", defaultRegister: "casual", defaultWantAudio: true, confirmIntentFirst: false, retentionDays: 7, voice: "Achird" });
    expect(cfg.settings).not.toHaveProperty("defaultTone");
    expect(cfg.connectors[0]).toMatchObject({ id: "manual", capabilities: { sendText: false, sendAudio: false } });
  });

  it("settings partial update + validation", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const r = await t.request("/api/settings", json({ confirmIntentFirst: true }, "PUT"));
    expect((await r.json()).confirmIntentFirst).toBe(true);
    expect((await t.request("/api/settings", json({ voice: "Nope" }, "PUT"))).status).toBe(400);
    expect((await t.request("/api/settings", json({ ownerLang: "xx" }, "PUT"))).status).toBe(400);
  });

  it("text understand -> ready with intent, no render", async () => {
    const { providers, calls } = fakeProviders(wav);
    const t = makeTestApp(providers);
    const r = await t.request("/api/messages", json({ direction: "understand", text: "คิดถึงเหมือนกันนะ" }));
    expect(r.status).toBe(201);
    const created = (await r.json()) as Message;
    expect(created).toMatchObject({ sourceLang: "th", targetLang: "en", inputKind: "text", connectorId: "manual" });
    const m = await settled(t, created.id);
    expect(m.status).toBe("ready");
    expect(m.intent?.gist).toBe("She misses you too.");
    expect(m.renders).toHaveLength(0);
    expect(calls.reasoning.map((c) => c.label)).toEqual(["understand"]);
  });

  it("retries once on invalid model output", async () => {
    const { providers, calls } = fakeProviders(wav, { badFirstIntent: true });
    const t = makeTestApp(providers);
    const created = (await (await t.request("/api/messages", json({ direction: "understand", text: "x" }))).json()) as Message;
    const m = await settled(t, created.id);
    expect(m.status).toBe("ready");
    expect(calls.reasoning).toHaveLength(2);
    expect(calls.reasoning[1]!.prompt).toMatch(/previous answer was rejected/);
  });

  it("reply with tone auto-renders: text, speech text, back-translation, m4a, card", async () => {
    const { providers, calls } = fakeProviders(wav);
    const t = makeTestApp(providers);
    const created = (await (await t.request("/api/messages", json({ direction: "reply", text: "I had such a good day", tone: "warm" }))).json()) as Message;
    expect(created).toMatchObject({ sourceLang: "en", targetLang: "th" });
    const m = await settled(t, created.id);
    expect(m.status).toBe("ready");
    expect(m.error).toBeNull();
    expect(m.renders).toHaveLength(1);
    const r = m.renders[0]!;
    expect(r).toMatchObject({ tone: "warm", register: "casual", targetLang: "th", backTranslation: "Today was so much fun haha", driftNotes: [] });
    expect(r.textForSpeech).toBe("วันนี้สนุกมาก <laugh>");
    expect(r.romanization).toBeTruthy();
    expect(r.audioMediaId).toBeTruthy();
    expect(r.videoCardMediaId).toBeTruthy();
    expect(calls.speech).toBe(1);
    // back-translation call sees only the rendered text
    const bt = calls.reasoning.find((c) => c.label === "back-translation")!;
    expect(bt.prompt).toContain("วันนี้สนุกมากเลย 555");
    expect(bt.prompt + bt.system).not.toContain("I had");

    const audio = await t.request(`/api/media/${r.audioMediaId}`);
    expect(audio.status).toBe(200);
    expect(audio.headers.get("content-type")).toBe("audio/mp4");
    const card = await t.request(`/api/media/${r.videoCardMediaId}?download=1`, { headers: { range: "bytes=0-1" } });
    expect(card.status).toBe(206);
    expect(card.headers.get("content-type")).toBe("video/mp4");
    expect(card.headers.get("content-range")).toMatch(/^bytes 0-1\/\d+$/);
    expect(card.headers.get("content-disposition")).toMatch(/attachment/);
    expect((await card.arrayBuffer()).byteLength).toBe(2);
    expect((await t.request(`/api/media/${r.audioMediaId}`, { headers: { range: "bytes=999999999-" } })).status).toBe(416);
  });

  it("confirmIntentFirst stops after the intent; manual render works; TTS failure still returns text", async () => {
    const { providers } = fakeProviders(wav, { failSpeech: true });
    const t = makeTestApp(providers);
    await t.request("/api/settings", json({ confirmIntentFirst: true }, "PUT"));
    const created = (await (await t.request("/api/messages", json({ direction: "reply", text: "I had fun", tone: "playful" }))).json()) as Message;
    const m = await settled(t, created.id);
    expect(m.renders).toHaveLength(0);
    const patched = await t.request(`/api/messages/${m.id}/intent`, json({ gist: "edited gist" }, "PATCH"));
    expect(((await patched.json()) as Message).intentEdited).toBe(true);
    const rr = await t.request(`/api/messages/${m.id}/renders`, json({ targetLang: "th", tone: "playful", register: "polite" }));
    expect(rr.status).toBe(201);
    const render = (await rr.json()) as Render;
    expect(render).toMatchObject({ tone: "playful", register: "polite", audioMediaId: null, videoCardMediaId: null });
    expect(render.audioError).toMatch(/tts down/);
  });

  it("multipart screen recording: original deleted, only m4a kept, video kind", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const fd = new FormData();
    fd.set("direction", "understand");
    fd.set("file", new Blob([fs.readFileSync(rec)], { type: "video/mp4" }), "ScreenRecording.mp4");
    const r = await t.request("/api/messages", { method: "POST", body: fd });
    expect(r.status).toBe(201);
    const created = (await r.json()) as Message;
    expect(created.inputKind).toBe("video");
    const m = await settled(t, created.id);
    expect(m.status).toBe("ready");
    expect(m.audioMediaId).toBeTruthy();
    expect(fs.readdirSync(path.join(t.dataDir, "uploads"))).toEqual([]);
    expect(fs.readdirSync(path.join(t.dataDir, "media")).map((f) => path.extname(f))).toEqual([".m4a"]);
  });

  it("rejects a video with no audio track, and cleans up the upload", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const fd = new FormData();
    fd.set("direction", "understand");
    fd.set("file", new Blob([fs.readFileSync(noAudio)], { type: "video/mp4" }), "x.mp4");
    const r = await t.request("/api/messages", { method: "POST", body: fd });
    expect(r.status).toBe(400);
    expect((await r.json()).error).toMatch(/no audio track/);
    expect(fs.readdirSync(path.join(t.dataDir, "uploads"))).toEqual([]);
  });

  it("auth gate: Tailscale login and loopback rules", async () => {
    const t = makeTestApp(fakeProviders(wav).providers, { allowedTailscaleLogin: "owner@example.com" });
    expect((await t.request("/api/config")).status).toBe(200); // direct loopback
    expect((await t.request("/api/config", { headers: { "x-forwarded-for": "100.64.0.9" } })).status).toBe(403);
    expect((await t.request("/api/config", { headers: { "tailscale-user-login": "owner@example.com", "x-forwarded-for": "100.64.0.9" } })).status).toBe(200);
    expect((await t.request("/api/config", { headers: { "tailscale-user-login": "evil@example.com" } })).status).toBe(403);
    expect((await t.request("/api/config", undefined, { incoming: { socket: { remoteAddress: "10.0.0.5" } } })).status).toBe(403);
  });

  it("shortcut ingest: token, raw body, url from forwarded host", async () => {
    const t = makeTestApp(fakeProviders(wav).providers, { shortcutToken: "tok" });
    const body = fs.readFileSync(rec);
    expect((await t.request("/api/shortcuts/ingest", { method: "POST", headers: { "content-type": "video/mp4" }, body })).status).toBe(401);
    const r = await t.request("/api/shortcuts/ingest?direction=understand", {
      method: "POST",
      headers: { "content-type": "video/mp4", "x-app-token": "tok", host: "127.0.0.1:8787", "x-forwarded-host": "box.tail.ts.net", "x-forwarded-proto": "https" },
      body,
    });
    expect(r.status).toBe(201);
    const j = await r.json();
    expect(j.url).toBe(`https://box.tail.ts.net/m/${j.messageId}`);
    const m = await settled(t, j.messageId);
    expect(m.status).toBe("ready");
    const txt = await t.request("/api/shortcuts/ingest", { method: "POST", headers: { "content-type": "text/plain", "x-app-token": "tok" }, body: "สวัสดี" });
    expect(txt.status).toBe(201);
  });

  it("contacts CRUD, contact language drives defaults, list filter, delete", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const c = await (await t.request("/api/contacts", json({ name: "Mew", lang: "th", gender: "female", relativeAge: "younger", relationship: "friend", origin: "", defaultRegister: "intimate", defaultWantAudio: true, notes: "" }))).json();
    const upd = await (await t.request(`/api/contacts/${c.id}`, json({ notes: "likes cats" }, "PUT"))).json();
    expect(upd).toMatchObject({ id: c.id, name: "Mew", notes: "likes cats" });
    const created = (await (await t.request("/api/messages", json({ direction: "reply", contactId: c.id, text: "hi", tone: "warm" }))).json()) as Message;
    const m = await settled(t, created.id);
    expect(m.renders[0]?.register).toBe("intimate");
    await t.request("/api/messages", json({ direction: "understand", text: "other" }));
    const list = await (await t.request(`/api/messages?contactId=${c.id}`)).json();
    expect(list.items).toHaveLength(1);
    expect((await t.request(`/api/messages/${m.id}`, { method: "DELETE" })).status).toBe(200);
    expect(fs.readdirSync(path.join(t.dataDir, "media"))).toEqual([]);
    expect((await t.request(`/api/messages/${m.id}`)).status).toBe(404);
    expect((await t.request(`/api/contacts/${c.id}`, { method: "DELETE" })).status).toBe(200);
  });

  it("SSE streams snapshots and closes after the auto-render", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const created = (await (await t.request("/api/messages", json({ direction: "reply", text: "I had fun", tone: "warm" }))).json()) as Message;
    const res = await t.request(`/api/messages/${created.id}/events`);
    expect(res.headers.get("content-type")).toMatch(/text\/event-stream/);
    const text = await res.text(); // resolves only when the stream closes
    const snaps = text.split("\n").filter((l) => l.startsWith("data: ")).map((l) => JSON.parse(l.slice(6)) as Message);
    expect(snaps.length).toBeGreaterThan(1);
    const last = snaps.at(-1)!;
    expect(last.status).toBe("ready");
    expect(last.renders).toHaveLength(1);
  });

  it("startup recovery fails interrupted jobs with a clear error", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const id = t.store.insertMessage({ connectorId: "manual", contactId: null, direction: "understand", sourceLang: "th", targetLang: "en", inputKind: "audio", inputText: null, pendingUpload: "/nonexistent", autoRender: null });
    t.store.updateMessage(id, { status: "understanding" });
    t.pipeline.recoverInterrupted();
    const m = t.store.getMessage(id)!;
    expect(m.status).toBe("failed");
    expect(m.error).toMatch(/server restarted/);
    expect((await t.request(`/api/messages/${id}/reunderstand`, json({}))).status).toBe(410);
  });
});

describe("other inputs and static serving", () => {
  it("accepts a Safari-style audio/webm (Opus) mic recording as audio", async () => {
    const webm = path.join(fixtures, "mic.webm");
    const { run } = await import("../src/media/ffmpeg.js");
    await run("ffmpeg", ["-nostdin", "-loglevel", "error", "-y", "-f", "lavfi", "-i", "sine=f=500:r=48000:d=1", "-c:a", "libopus", webm]);
    const t = makeTestApp(fakeProviders(wav).providers);
    const fd = new FormData();
    fd.set("direction", "reply");
    fd.set("file", new Blob([fs.readFileSync(webm)], { type: "audio/webm" }), "mic.webm");
    const created = (await (await t.request("/api/messages", { method: "POST", body: fd })).json()) as Message;
    expect(created.inputKind).toBe("audio");
    const m = await settled(t, created.id);
    expect(m.status).toBe("ready");
    // no tone given -> auto-render with tone "auto" (falls back to warm: the fake intent has no suggestedTone)
    expect(m.renders).toHaveLength(1);
    expect(m.renders[0]).toMatchObject({ tone: "warm", toneAuto: true });
  });

  it("serves web/dist with SPA fallback, real 404s for missing assets, no traversal", async () => {
    const dist = tmpDir("translate-dist-");
    fs.mkdirSync(path.join(dist, "assets"));
    fs.writeFileSync(path.join(dist, "index.html"), "<!doctype html><title>app</title>");
    fs.writeFileSync(path.join(dist, "assets", "app.js"), "console.log(1)");
    const t = makeTestApp(fakeProviders(wav).providers, { webDist: dist });
    const spa = await t.request("/m/abc123");
    expect(spa.status).toBe(200);
    expect(await spa.text()).toContain("<title>app</title>");
    const js = await t.request("/assets/app.js");
    expect(js.headers.get("content-type")).toMatch(/javascript/);
    expect(js.headers.get("cache-control")).toMatch(/immutable/);
    expect((await t.request("/assets/missing.js")).status).toBe(404);
    expect((await t.request("/api/nope")).status).toBe(404);
    expect(await (await t.request("/../../etc/passwd")).text()).not.toMatch(/root:/);
  });
});

const contactBody = (over: Record<string, unknown> = {}) => ({
  name: "Mew", lang: "th", gender: "female", relativeAge: "younger", relationship: "friend", origin: "", defaultRegister: "casual", defaultWantAudio: true, notes: "", ...over,
});

describe("per-message tone and audio defaults", () => {
  it("tone defaults to auto and uses the intent's suggested tone", async () => {
    const { providers } = fakeProviders(wav);
    const t = makeTestApp(providers);
    await t.request("/api/settings", json({ confirmIntentFirst: true }, "PUT"));
    const created = (await (await t.request("/api/messages", json({ direction: "reply", text: "I had fun", wantAudio: false }))).json()) as Message;
    const m = await settled(t, created.id);
    // a render request without a tone uses the intent's suggestedTone
    t.store.updateMessage(m.id, { intent: { ...t.store.getMessage(m.id)!.intent!, suggestedTone: "excited" } });
    const rr = await t.request(`/api/messages/${m.id}/renders`, json({ targetLang: "th", wantAudio: false }));
    expect(rr.status).toBe(201);
    expect(await rr.json()).toMatchObject({ tone: "excited", toneAuto: true });
    const explicit = await (await t.request(`/api/messages/${m.id}/renders`, json({ targetLang: "th", tone: "sincere", wantAudio: false }))).json();
    expect(explicit.tone).toBe("sincere");
    expect(explicit).not.toHaveProperty("toneAuto");
  });

  it("audio: request > contact defaultWantAudio > settings defaultWantAudio, on every render path", async () => {
    const { providers, calls } = fakeProviders(wav);
    const t = makeTestApp(providers, { shortcutToken: "tok" });
    const quiet = await (await t.request("/api/contacts", json(contactBody({ defaultWantAudio: false })))).json();
    const loud = await (await t.request("/api/contacts", json(contactBody({ name: "Ploy", defaultWantAudio: true })))).json();
    const reply = async (body: Record<string, unknown>) => {
      const created = (await (await t.request("/api/messages", json({ direction: "reply", text: "I had fun", ...body }))).json()) as Message;
      return (await settled(t, created.id)).renders[0]!;
    };

    // POST /api/messages auto-render
    expect((await reply({ contactId: quiet.id })).audioMediaId).toBeNull(); // contact says no
    expect((await reply({ contactId: quiet.id, wantAudio: true })).audioMediaId).toBeTruthy(); // request wins
    expect((await reply({ contactId: loud.id, wantAudio: false })).audioMediaId).toBeNull();
    expect((await reply({})).audioMediaId).toBeTruthy(); // settings default: true
    await t.request("/api/settings", json({ defaultWantAudio: false }, "PUT"));
    expect((await reply({})).audioMediaId).toBeNull(); // settings default: false
    expect((await reply({ contactId: loud.id })).audioMediaId).toBeTruthy(); // contact beats settings
    expect(calls.speech).toBe(3);

    // POST /api/messages/:id/renders
    const base = (await (await t.request("/api/messages", json({ direction: "reply", contactId: quiet.id, text: "I had fun" }))).json()) as Message;
    await settled(t, base.id);
    const render = async (body: Record<string, unknown>) =>
      (await (await t.request(`/api/messages/${base.id}/renders`, json({ targetLang: "th", tone: "warm", ...body }))).json()) as Render;
    expect((await render({})).audioMediaId).toBeNull();
    expect((await render({ wantAudio: true })).audioMediaId).toBeTruthy();

    // shortcuts ingest (auto-render for replies)
    const ingest = async (query: string) => {
      const r = await t.request(`/api/shortcuts/ingest?${query}`, { method: "POST", headers: { "content-type": "text/plain", "x-app-token": "tok" }, body: "I had fun" });
      expect(r.status).toBe(201);
      return (await settled(t, (await r.json()).messageId)).renders[0]!;
    };
    expect((await ingest(`direction=reply&contactId=${quiet.id}`)).audioMediaId).toBeNull();
    expect((await ingest(`direction=reply&contactId=${quiet.id}&wantAudio=true`)).audioMediaId).toBeTruthy();
    const viaShortcut = await ingest(`direction=reply&contactId=${loud.id}`);
    expect(viaShortcut.audioMediaId).toBeTruthy();
    expect(viaShortcut.toneAuto).toBe(true);
  });
});

describe("stored data from before contact origin / audio defaults", () => {
  it("old contact and settings rows load with the new defaults and drop defaultTone", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const old = { name: "Nok", lang: "th", gender: "female", relativeAge: "peer", relationship: "friend", defaultRegister: "polite", defaultTone: "affectionate", notes: "" };
    t.sqlite.prepare("INSERT INTO contacts (id, json, created_at) VALUES (?, ?, ?)").run("old1", JSON.stringify(old), "2026-01-01T00:00:00.000Z");
    t.sqlite.prepare("INSERT INTO settings (id, json) VALUES (1, ?)").run(
      JSON.stringify({ ownerLang: "en", otherLang: "th", ownerGender: "male", defaultRegister: "polite", defaultTone: "playful", voice: "Achird", confirmIntentFirst: false, retentionDays: 3 }),
    );

    const cfg = await (await t.request("/api/config")).json();
    expect(cfg.settings).toMatchObject({ defaultRegister: "polite", defaultWantAudio: true, retentionDays: 3 });
    expect(cfg.settings).not.toHaveProperty("defaultTone");

    const { items } = await (await t.request("/api/contacts")).json();
    const { defaultTone: _dropped, ...kept } = old;
    expect(items).toEqual([{ ...kept, id: "old1", origin: "", defaultWantAudio: true }]);

    const upd = await (await t.request("/api/contacts/old1", json({ origin: "Udon Thani" }, "PUT"))).json();
    expect(upd).toMatchObject({ id: "old1", origin: "Udon Thani", defaultWantAudio: true, defaultRegister: "polite" });
    const raw = JSON.parse((t.sqlite.prepare("SELECT json FROM contacts WHERE id = 'old1'").get() as { json: string }).json);
    expect(raw).not.toHaveProperty("defaultTone");
    expect(raw).toMatchObject({ origin: "Udon Thani", defaultWantAudio: true });

    const saved = await (await t.request("/api/settings", json({ retentionDays: 5 }, "PUT"))).json();
    expect(saved).not.toHaveProperty("defaultTone");
    const rawSettings = JSON.parse((t.sqlite.prepare("SELECT json FROM settings WHERE id = 1").get() as { json: string }).json);
    expect(rawSettings).toMatchObject({ defaultWantAudio: true, retentionDays: 5 });
    expect(rawSettings).not.toHaveProperty("defaultTone");
  });

  it("creating a contact without the new fields uses the same defaults", async () => {
    const t = makeTestApp(fakeProviders(wav).providers);
    const { origin: _o, defaultWantAudio: _w, ...legacy } = contactBody();
    const r = await t.request("/api/contacts", json(legacy));
    expect(r.status).toBe(201);
    expect(await r.json()).toMatchObject({ origin: "", defaultWantAudio: true });
  });
});

describe("contact origin in prompts (end to end)", () => {
  it("goes to understand and render, never to the back-translation", async () => {
    const { providers, calls } = fakeProviders(wav);
    const t = makeTestApp(providers);
    const c = await (await t.request("/api/contacts", json(contactBody({ origin: "Pattaya, originally from Udon Thani" })))).json();
    const u = (await (await t.request("/api/messages", json({ direction: "understand", contactId: c.id, text: "บ่เป็นหยังเด้อ" }))).json()) as Message;
    await settled(t, u.id);
    const r = (await (await t.request("/api/messages", json({ direction: "reply", contactId: c.id, text: "I had fun", wantAudio: false }))).json()) as Message;
    await settled(t, r.id);
    const byLabel = (l: string) => calls.reasoning.filter((x) => x.label === l);
    expect(byLabel("understand")[0]!.prompt).toContain("From / lives in: Pattaya, originally from Udon Thani");
    expect(byLabel("understand")[0]!.system).toMatch(/Expect regional vocabulary/);
    expect(byLabel("render")[0]!.prompt).toContain("Udon Thani");
    expect(byLabel("render")[0]!.system).toMatch(/Do NOT imitate the contact's regional dialect/);
    const bt = byLabel("back-translation")[0]!;
    expect(bt.system + bt.prompt).not.toMatch(/Udon|Pattaya|regional/i);
  });
});
