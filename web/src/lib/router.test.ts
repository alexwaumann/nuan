import { describe, expect, it } from "vitest";
import { messagePath } from "@translate/shared";
import { matchRoute } from "./router";
import { registerHint, relativeTime, shortcutIngestUrl } from "./format";

describe("matchRoute", () => {
  it("routes the message path the Shortcut opens", () => {
    const p = messagePath("abc-123");
    expect(matchRoute(p, "")).toEqual({ name: "message", id: "abc-123" });
    expect(matchRoute(p + "/", "")).toEqual({ name: "message", id: "abc-123" });
  });
  it("routes the other screens", () => {
    expect(matchRoute("/", "?direction=reply").name).toBe("compose");
    expect(matchRoute("/history", "").name).toBe("history");
    expect(matchRoute("/contacts", "").name).toBe("contacts");
    expect(matchRoute("/settings", "").name).toBe("settings");
    expect(matchRoute("/nope", "").name).toBe("notFound");
  });
  it("keeps the query", () => {
    const r = matchRoute("/", "?direction=reply&contactId=c1");
    expect(r.name === "compose" && r.query.get("contactId")).toBe("c1");
  });
});

describe("format", () => {
  it("builds the shortcut URL from the origin", () => {
    expect(shortcutIngestUrl("https://pi.tail1234.ts.net/")).toBe("https://pi.tail1234.ts.net/api/shortcuts/ingest?direction=understand");
  });
  it("formats relative times", () => {
    const now = Date.parse("2026-11-25T12:00:00Z");
    expect(relativeTime("2026-11-25T11:59:40Z", now)).toBe("just now");
    expect(relativeTime("2026-11-25T11:15:00Z", now)).toBe("45 min ago");
    expect(relativeTime("2026-11-25T09:00:00Z", now)).toBe("3 h ago");
    expect(relativeTime("garbage", now)).toBe("");
  });
  it("turns a register hint into a sentence-case line", () => {
    expect(registerHint("casual")).toBe("Friends");
    expect(registerHint("polite")).toBe("Acquaintances, elders");
  });
});
