/**
 * Pure helpers for recording and media files. No DOM access here so they can be unit-tested.
 */

/** MediaRecorder MIME types to try, in order. Safari on iOS records audio/mp4; Chrome/Firefox webm/opus. */
export const RECORDER_MIME_CANDIDATES = [
  "audio/mp4",
  "audio/webm;codecs=opus",
  "audio/webm",
  "audio/ogg;codecs=opus",
] as const;

/**
 * Choose the first MIME type the browser can record. Returns undefined when none is supported,
 * in which case the recorder should be created without a mimeType and the browser picks.
 */
export function pickRecorderMime(isTypeSupported: ((type: string) => boolean) | undefined): string | undefined {
  if (!isTypeSupported) return undefined;
  for (const type of RECORDER_MIME_CANDIDATES) {
    try {
      if (isTypeSupported(type)) return type;
    } catch {
      // Some engines throw on unknown types; treat as unsupported.
    }
  }
  return undefined;
}

/** Base MIME type without parameters, lowercased: "audio/webm;codecs=opus" -> "audio/webm". */
export function baseMime(mime: string | null | undefined): string {
  return (mime ?? "").split(";")[0]!.trim().toLowerCase();
}

const EXTENSIONS: Record<string, string> = {
  "audio/mp4": "m4a",
  "audio/x-m4a": "m4a",
  "audio/m4a": "m4a",
  "audio/aac": "aac",
  "audio/mpeg": "mp3",
  "audio/mp3": "mp3",
  "audio/webm": "webm",
  "audio/ogg": "ogg",
  "audio/opus": "opus",
  "audio/wav": "wav",
  "audio/x-wav": "wav",
  "audio/wave": "wav",
  "audio/flac": "flac",
  "video/mp4": "mp4",
  "video/quicktime": "mov",
  "video/webm": "webm",
  "video/x-m4v": "m4v",
};

/** File extension (no dot) for a MIME type. Falls back by top-level type. */
export function extensionForMime(mime: string | null | undefined): string {
  const base = baseMime(mime);
  const known = EXTENSIONS[base];
  if (known) return known;
  if (base.startsWith("video/")) return "mp4";
  // Unknown or empty recorder type: Safari's default container is mp4.
  return "m4a";
}

/** Filename for a fresh recording, e.g. "recording-20261125-1432.m4a". */
export function recordingFileName(mime: string | null | undefined, now = new Date()): string {
  const pad = (n: number) => String(n).padStart(2, "0");
  const stamp = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}-${pad(now.getHours())}${pad(now.getMinutes())}${pad(now.getSeconds())}`;
  return `recording-${stamp}.${extensionForMime(mime)}`;
}

/** What kind of media a picked file is, using MIME type first and extension as a fallback (iOS sometimes leaves type empty). */
export function classifyFile(file: { name: string; type: string }): "audio" | "video" | "unknown" {
  const base = baseMime(file.type);
  if (base.startsWith("audio/")) return "audio";
  if (base.startsWith("video/")) return "video";
  const ext = file.name.toLowerCase().split(".").pop() ?? "";
  if (["m4a", "mp3", "aac", "wav", "ogg", "opus", "flac", "caf", "amr", "webm"].includes(ext)) return "audio";
  if (["mp4", "mov", "m4v", "3gp"].includes(ext)) return "video";
  return "unknown";
}

/**
 * Type and filename for sharing a media blob. Audio is presented as audio/mp4 + .m4a and video as
 * video/mp4 + .mp4, which is what iOS share targets accept most reliably, unless the server says it
 * is some other concrete format (then we keep that format so the file isn't mislabeled).
 */
export function shareFileSpec(
  kind: "audio" | "video",
  blobType: string | null | undefined,
  baseName: string,
): { type: string; name: string } {
  const base = baseMime(blobType);
  if (kind === "video") {
    if (base.startsWith("video/") && base !== "video/mp4") return { type: base, name: `${baseName}.${extensionForMime(base)}` };
    return { type: "video/mp4", name: `${baseName}.mp4` };
  }
  const mp4ish = base === "" || base === "audio/mp4" || base === "audio/x-m4a" || base === "audio/m4a" || base === "application/octet-stream";
  if (!mp4ish && base.startsWith("audio/")) return { type: base, name: `${baseName}.${extensionForMime(base)}` };
  return { type: "audio/mp4", name: `${baseName}.m4a` };
}

/** "1:05" from seconds. */
export function formatDuration(totalSeconds: number): string {
  const s = Math.max(0, Math.floor(totalSeconds));
  const m = Math.floor(s / 60);
  return `${m}:${String(s % 60).padStart(2, "0")}`;
}

/** "12.4 MB" style size. */
export function formatBytes(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return "";
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(0)} KB`;
  return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
}

/** Plain-language message for a getUserMedia / MediaRecorder failure. */
export function micErrorMessage(err: unknown, secure: boolean): string {
  if (!secure) return "Recording needs a secure (https) connection. Open the app over https, or attach a file instead.";
  const name = typeof err === "object" && err !== null && "name" in err ? String((err as { name: unknown }).name) : "";
  switch (name) {
    case "NotAllowedError":
    case "PermissionDeniedError":
    case "SecurityError":
      return "Microphone access was denied. To allow it on iPhone: Settings → Safari → Microphone (or tap “aA” in the address bar → Website Settings).";
    case "NotFoundError":
    case "DevicesNotFoundError":
      return "No microphone was found.";
    case "NotReadableError":
    case "TrackStartError":
      return "The microphone is busy in another app. Close it and try again.";
    case "AbortError":
      return "Recording was interrupted. Try again.";
    default:
      return "Couldn't start recording on this device. You can attach a file instead.";
  }
}
