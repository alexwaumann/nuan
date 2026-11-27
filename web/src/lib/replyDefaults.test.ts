import { describe, expect, it } from "vitest";
import { replyDefaults } from "./replyDefaults";

const settings = { defaultRegister: "casual" as const, defaultWantAudio: true };

describe("replyDefaults", () => {
  it("falls back to settings when no person is selected", () => {
    expect(replyDefaults(null, settings)).toEqual({ tone: "auto", register: "casual", wantAudio: true });
    expect(replyDefaults(undefined, { defaultRegister: "formal", defaultWantAudio: false })).toEqual({ tone: "auto", register: "formal", wantAudio: false });
  });

  it("uses the person's formality and voice default over settings", () => {
    expect(replyDefaults({ defaultRegister: "polite", defaultWantAudio: false }, settings)).toEqual({ tone: "auto", register: "polite", wantAudio: false });
    expect(replyDefaults({ defaultRegister: "intimate", defaultWantAudio: true }, { defaultRegister: "formal", defaultWantAudio: false })).toEqual({
      tone: "auto",
      register: "intimate",
      wantAudio: true,
    });
  });

  it("always starts tone on auto, whoever the person is", () => {
    expect(replyDefaults({ defaultRegister: "formal", defaultWantAudio: true }, settings).tone).toBe("auto");
    expect(replyDefaults(null, settings).tone).toBe("auto");
  });
});
