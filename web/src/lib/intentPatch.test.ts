import { describe, expect, it } from "vitest";
import { replyIntent } from "../../mock/data";
import { buildIntentPatch, draftFromIntent } from "./intentPatch";

describe("buildIntentPatch", () => {
  it("returns null when nothing changed", () => {
    expect(buildIntentPatch(replyIntent, draftFromIntent(replyIntent))).toBeNull();
  });
  it("includes only changed fields, trimmed, with blank items dropped", () => {
    const d = draftFromIntent(replyIntent);
    d.gist = "  You'll be there at 8 instead.  ";
    d.mustPreserve = ["8:00", "  ", "the usual place "];
    expect(buildIntentPatch(replyIntent, d)).toEqual({ gist: "You'll be there at 8 instead.", mustPreserve: ["8:00", "the usual place"] });
  });
  it("drops empty speech acts and keeps edits to emotion", () => {
    const d = draftFromIntent(replyIntent);
    d.speechActs = [...d.speechActs, { type: "thank", content: "   ", needsReply: false }];
    d.emotion = { ...d.emotion, intensity: 3 };
    expect(buildIntentPatch(replyIntent, d)).toEqual({ emotion: { ...replyIntent.emotion, intensity: 3 } });
  });
  it("rejects an empty gist", () => {
    const d = draftFromIntent(replyIntent);
    d.gist = " ";
    expect(() => buildIntentPatch(replyIntent, d)).toThrow(/gist/);
  });
});
