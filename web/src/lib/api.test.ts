import { afterEach, describe, expect, it, vi } from "vitest";
import { config, contacts, seedMessages } from "../../mock/data";
import { ApiError, api, errorMessageFromBody, messageFormFields } from "./api";

function stubFetch(status: number, body: unknown, raw = false) {
  const fn = vi.fn(async () => new Response(raw ? (body as string) : JSON.stringify(body), { status }));
  vi.stubGlobal("fetch", fn);
  return fn;
}
afterEach(() => vi.unstubAllGlobals());

describe("errorMessageFromBody", () => {
  it("uses the server's { error } text", () => expect(errorMessageFromBody(400, '{"error":"File too long"}')).toBe("File too long"));
  it("accepts { error: { message } }", () => expect(errorMessageFromBody(500, '{"error":{"message":"Model down"}}')).toBe("Model down"));
  it("uses short plain text bodies", () => expect(errorMessageFromBody(502, "Bad Gateway")).toBe("Bad Gateway"));
  it("ignores HTML error pages", () => expect(errorMessageFromBody(502, "<html><body>nginx</body></html>")).toMatch(/server had a problem/));
  it("has status fallbacks", () => {
    expect(errorMessageFromBody(404, "")).toBe("Not found.");
    expect(errorMessageFromBody(413, "")).toMatch(/too large/);
  });
});

describe("api client parsing", () => {
  it("parses a valid config", async () => {
    stubFetch(200, config);
    const c = await api.config();
    expect(c.tones).toHaveLength(8);
    expect(c.settings.otherLang).toBe("th");
    expect(c.settings.defaultWantAudio).toBe(true);
    expect(c.settings).not.toHaveProperty("defaultTone");
  });

  it("parses people with origin and a voice default, and no tone default", async () => {
    stubFetch(200, { items: contacts });
    const res = await api.contacts();
    expect(res.items.map((c) => [c.origin, c.defaultWantAudio])).toEqual(contacts.map((c) => [c.origin, c.defaultWantAudio]));
    expect(res.items.every((c) => !("defaultTone" in c))).toBe(true);
  });

  it("rejects a person without the new fields", async () => {
    const { origin: _o, defaultWantAudio: _a, ...old } = contacts[0]!;
    stubFetch(200, { items: [{ ...old, defaultTone: "warm" }] });
    await expect(api.contacts()).rejects.toMatchObject({ kind: "parse" });
  });

  it("parses messages with intents and renders", async () => {
    const msgs = seedMessages();
    stubFetch(200, { items: msgs });
    const res = await api.listMessages({ contactId: "c-ploy", limit: 10 });
    expect(res.items.map((m) => m.id)).toEqual(msgs.map((m) => m.id));
  });

  it("builds the list query string", async () => {
    const fn = stubFetch(200, { items: [] });
    await api.listMessages({ contactId: "a b", limit: 30, before: "2026-11-25T00:00:00.000Z" });
    expect(fn.mock.calls[0]![0 as never]).toBe("/api/messages?contactId=a+b&limit=30&before=2026-11-25T00%3A00%3A00.000Z");
  });

  it("names the mismatched path when the shape is wrong", async () => {
    const bad = { ...seedMessages()[0]!, status: "thinking" };
    stubFetch(200, bad);
    await expect(api.message("m-ploy")).rejects.toMatchObject({ kind: "parse", message: expect.stringContaining("status") });
  });

  it("surfaces the server error text on non-2xx", async () => {
    stubFetch(409, { error: "Can't write a reply before the meaning is ready." });
    const err = await api.render("m1", { targetLang: "th", tone: "warm", wantAudio: true, smart: false }).catch((e: unknown) => e);
    expect(err).toBeInstanceOf(ApiError);
    expect((err as ApiError).status).toBe(409);
    expect((err as ApiError).message).toBe("Can't write a reply before the meaning is ready.");
  });

  it("reports network failures plainly", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => Promise.reject(new TypeError("Failed to fetch"))));
    await expect(api.contacts()).rejects.toMatchObject({ kind: "network" });
  });

  it("rejects invalid JSON", async () => {
    stubFetch(200, "not json", true);
    await expect(api.config()).rejects.toMatchObject({ kind: "parse" });
  });
});

describe("messageFormFields", () => {
  it("stringifies booleans and drops undefined", () => {
    expect(messageFormFields({ direction: "reply", tone: "auto", wantAudio: false, contactId: undefined, register: "casual" })).toEqual([
      ["direction", "reply"],
      ["tone", "auto"],
      ["wantAudio", "false"],
      ["register", "casual"],
    ]);
  });
});
