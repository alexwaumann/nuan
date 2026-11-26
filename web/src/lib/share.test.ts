import { describe, expect, it } from "vitest";
import { actionAfterShareError, decideShareAction } from "./share";

describe("decideShareAction", () => {
  it("shares only when share exists, the file is ready and canShare accepts it", () => {
    expect(decideShareAction({ hasShare: true, canShareFiles: true, fileReady: true })).toBe("share");
  });
  it.each([
    { hasShare: false, canShareFiles: true, fileReady: true },
    { hasShare: true, canShareFiles: false, fileReady: true },
    { hasShare: true, canShareFiles: true, fileReady: false },
  ])("downloads otherwise (%o)", (env) => expect(decideShareAction(env)).toBe("download"));
});

describe("actionAfterShareError", () => {
  it("ignores a user cancel", () => expect(actionAfterShareError(new DOMException("cancel", "AbortError"))).toBe("ignore"));
  it("falls back to download for other failures", () => {
    expect(actionAfterShareError(new DOMException("no activation", "NotAllowedError"))).toBe("download");
    expect(actionAfterShareError(new TypeError("bad"))).toBe("download");
    expect(actionAfterShareError("weird")).toBe("download");
  });
});
