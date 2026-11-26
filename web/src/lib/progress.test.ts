import type { Message } from "@translate/shared";
import { describe, expect, it } from "vitest";
import { seedMessages } from "../../mock/data";
import { AUTO_RENDER_WAIT_MS, awaitingAutoRender, isSettled, stagesFor } from "./progress";

const seed = seedMessages();
const ploy = seed.find((m) => m.id === "m-ploy")!;
const reply = seed.find((m) => m.id === "m-reply")!;
const with_ = (m: Message, over: Partial<Message>): Message => ({ ...m, ...over });

describe("isSettled / awaitingAutoRender", () => {
  it("work in progress is not settled", () => {
    expect(isSettled(with_(ploy, { status: "understanding", intent: null }), false)).toBe(false);
  });
  it("ready understand and failed messages are settled", () => {
    expect(isSettled(ploy, false)).toBe(true);
    expect(isSettled(with_(ploy, { status: "failed" }), false)).toBe(true);
  });
  it("a ready reply without renders waits for the automatic render", () => {
    const fresh = with_(reply, { renders: [] });
    expect(awaitingAutoRender(fresh, false)).toBe(true);
    expect(isSettled(fresh, false, 1000)).toBe(false);
    expect(isSettled(fresh, false, AUTO_RENDER_WAIT_MS + 1)).toBe(true);
  });
  it("does not wait when the intent is confirmed first or was edited", () => {
    const fresh = with_(reply, { renders: [] });
    expect(awaitingAutoRender(fresh, true)).toBe(false);
    expect(awaitingAutoRender(with_(fresh, { intentEdited: true }), false)).toBe(false);
  });
});

describe("stagesFor", () => {
  const states = (m: Message, pending = false) => stagesFor(m, pending).map((s) => `${s.key}:${s.state}`);

  it("shows audio extraction for media input", () => {
    expect(states(with_(ploy, { status: "extracting_audio", intent: null }))).toEqual(["received:done", "extracting_audio:active", "understanding:todo"]);
  });
  it("skips extraction for text and adds rendering for replies", () => {
    expect(states(with_(reply, { status: "understanding", intent: null, renders: [] }))).toEqual(["received:done", "understanding:active", "rendering:todo"]);
    expect(states(with_(reply, { renders: [] }), true)).toEqual(["received:done", "understanding:done", "rendering:active"]);
    expect(states(reply)).toEqual(["received:done", "understanding:done", "rendering:done"]);
  });
  it("marks the failing stage", () => {
    expect(states(with_(ploy, { status: "failed", intent: null, audioMediaId: null }))).toEqual(["received:done", "extracting_audio:failed", "understanding:todo"]);
    expect(states(with_(ploy, { status: "failed", intent: null }))).toEqual(["received:done", "extracting_audio:done", "understanding:failed"]);
  });
});
