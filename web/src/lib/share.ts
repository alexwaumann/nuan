/**
 * Sharing, downloading and copying.
 *
 * iOS Safari only lets navigator.share() run during "transient user activation": a slow await between
 * the tap and the share call makes it throw NotAllowedError. So media is prefetched into a File ahead of
 * time (see usePreparedFile) and shareFile() calls navigator.share synchronously inside the tap handler.
 */

export type ShareEnv = {
  hasShare: boolean;
  /** Result of navigator.canShare({ files }) for the prepared file; false when canShare is missing. */
  canShareFiles: boolean;
  fileReady: boolean;
};

/** Decide, at tap time, whether to share the prepared file or fall back to a download. */
export function decideShareAction(env: ShareEnv): "share" | "download" {
  return env.hasShare && env.fileReady && env.canShareFiles ? "share" : "download";
}

/** After navigator.share rejects: a user cancel is silent; anything else falls back to download. */
export function actionAfterShareError(err: unknown): "ignore" | "download" {
  const name = typeof err === "object" && err !== null && "name" in err ? String((err as { name: unknown }).name) : "";
  return name === "AbortError" ? "ignore" : "download";
}

/** Trigger a browser download of a URL (the server sets Content-Disposition for ?download=1). */
export function downloadUrl(url: string, filename?: string): void {
  const a = document.createElement("a");
  a.href = url;
  if (filename) a.download = filename;
  a.rel = "noopener";
  document.body.appendChild(a);
  a.click();
  a.remove();
}

/**
 * Share a prepared file, or download as a fallback. Must be called directly from a tap handler with
 * no await before it. Resolves to what happened, for UI feedback.
 */
export function shareFile(file: File | null, downloadHref: string): Promise<"shared" | "cancelled" | "downloaded"> {
  const nav = typeof navigator !== "undefined" ? navigator : undefined;
  let canShareFiles = false;
  if (file && nav && typeof nav.canShare === "function") {
    try {
      canShareFiles = nav.canShare({ files: [file] });
    } catch {
      canShareFiles = false;
    }
  }
  const action = decideShareAction({ hasShare: !!nav && typeof nav.share === "function", canShareFiles, fileReady: !!file });
  if (action === "download" || !file || !nav) {
    downloadUrl(downloadHref, file?.name);
    return Promise.resolve("downloaded");
  }
  // Call share synchronously; only handle its outcome asynchronously.
  return nav.share({ files: [file] }).then(
    () => "shared" as const,
    (err: unknown) => {
      if (actionAfterShareError(err) === "ignore") return "cancelled" as const;
      downloadUrl(downloadHref, file.name);
      return "downloaded" as const;
    },
  );
}

/** Copy text, preferring the async Clipboard API, falling back to a hidden textarea + execCommand. */
export async function copyText(text: string): Promise<boolean> {
  try {
    if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // fall through to legacy path
  }
  return legacyCopy(text);
}

function legacyCopy(text: string): boolean {
  if (typeof document === "undefined") return false;
  const ta = document.createElement("textarea");
  ta.value = text;
  ta.setAttribute("readonly", "");
  ta.style.position = "fixed";
  ta.style.top = "0";
  ta.style.left = "0";
  ta.style.opacity = "0";
  ta.style.fontSize = "16px"; // avoid iOS zoom
  document.body.appendChild(ta);
  const selection = document.getSelection();
  const previous = selection && selection.rangeCount > 0 ? selection.getRangeAt(0) : null;
  ta.select();
  ta.setSelectionRange(0, text.length);
  let ok = false;
  try {
    ok = document.execCommand("copy");
  } catch {
    ok = false;
  }
  ta.remove();
  if (previous && selection) {
    selection.removeAllRanges();
    selection.addRange(previous);
  }
  return ok;
}
