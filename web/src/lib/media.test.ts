import { describe, expect, it } from "vitest";
import { classifyFile, extensionForMime, formatBytes, formatDuration, micErrorMessage, pickRecorderMime, recordingFileName, shareFileSpec } from "./media";

describe("pickRecorderMime", () => {
  it("prefers audio/mp4 (iOS Safari)", () => {
    expect(pickRecorderMime((t) => t === "audio/mp4" || t.startsWith("audio/webm"))).toBe("audio/mp4");
  });
  it("falls back to webm/opus (Chrome, Firefox)", () => {
    expect(pickRecorderMime((t) => t === "audio/webm;codecs=opus")).toBe("audio/webm;codecs=opus");
  });
  it("returns undefined when nothing is supported or the check is missing", () => {
    expect(pickRecorderMime(() => false)).toBeUndefined();
    expect(pickRecorderMime(undefined)).toBeUndefined();
  });
  it("treats a throwing isTypeSupported as unsupported", () => {
    expect(
      pickRecorderMime((t) => {
        if (t === "audio/mp4") throw new Error("boom");
        return t === "audio/webm";
      }),
    ).toBe("audio/webm");
  });
});

describe("extensionForMime", () => {
  it.each([
    ["audio/mp4", "m4a"],
    ["audio/mp4;codecs=mp4a.40.2", "m4a"],
    ["audio/webm;codecs=opus", "webm"],
    ["AUDIO/OGG; codecs=opus", "ogg"],
    ["audio/mpeg", "mp3"],
    ["video/quicktime", "mov"],
    ["video/mp4", "mp4"],
    ["video/x-unknown", "mp4"],
    ["", "m4a"],
    [undefined, "m4a"],
  ])("%s -> %s", (mime, ext) => expect(extensionForMime(mime)).toBe(ext));
});

describe("recordingFileName", () => {
  it("stamps the time and matches the recorder's type", () => {
    const d = new Date(2026, 10, 25, 9, 5, 7);
    expect(recordingFileName("audio/webm;codecs=opus", d)).toBe("recording-20261125-090507.webm");
    expect(recordingFileName("audio/mp4", d)).toBe("recording-20261125-090507.m4a");
  });
});

describe("classifyFile", () => {
  it("uses MIME type first", () => {
    expect(classifyFile({ name: "x.bin", type: "video/quicktime" })).toBe("video");
    expect(classifyFile({ name: "x.bin", type: "audio/x-m4a" })).toBe("audio");
  });
  it("falls back to the extension when iOS leaves the type empty", () => {
    expect(classifyFile({ name: "RPReplay_Final1700.MP4", type: "" })).toBe("video");
    expect(classifyFile({ name: "Voice 12.m4a", type: "" })).toBe("audio");
    expect(classifyFile({ name: "notes.pdf", type: "application/pdf" })).toBe("unknown");
  });
});

describe("shareFileSpec", () => {
  it("presents mp4-ish audio as audio/mp4 .m4a", () => {
    expect(shareFileSpec("audio", "audio/mp4", "reply")).toEqual({ type: "audio/mp4", name: "reply.m4a" });
    expect(shareFileSpec("audio", "", "reply")).toEqual({ type: "audio/mp4", name: "reply.m4a" });
    expect(shareFileSpec("audio", "application/octet-stream", "reply")).toEqual({ type: "audio/mp4", name: "reply.m4a" });
  });
  it("keeps other concrete audio formats so the file isn't mislabeled", () => {
    expect(shareFileSpec("audio", "audio/mpeg", "reply")).toEqual({ type: "audio/mpeg", name: "reply.mp3" });
  });
  it("presents video as video/mp4", () => {
    expect(shareFileSpec("video", "video/mp4", "card")).toEqual({ type: "video/mp4", name: "card.mp4" });
    expect(shareFileSpec("video", null, "card")).toEqual({ type: "video/mp4", name: "card.mp4" });
  });
});

describe("formatting", () => {
  it("formats durations and sizes", () => {
    expect(formatDuration(0)).toBe("0:00");
    expect(formatDuration(65.9)).toBe("1:05");
    expect(formatBytes(512)).toBe("512 B");
    expect(formatBytes(150 * 1024 * 1024)).toBe("150.0 MB");
  });
});

describe("micErrorMessage", () => {
  it("explains insecure contexts", () => expect(micErrorMessage(null, false)).toMatch(/https/));
  it("explains denial plainly", () => expect(micErrorMessage({ name: "NotAllowedError" }, true)).toMatch(/denied/));
  it("has a generic fallback", () => expect(micErrorMessage(new Error("x"), true)).toMatch(/attach a file/));
});
