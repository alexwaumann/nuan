import { mediaPath } from "@translate/shared";
import { useEffect, useState } from "react";
import { shareFileSpec } from "./media";

export type PreparedFile = { status: "idle" | "loading" | "ready" | "error"; file: File | null };

/**
 * Prefetch a media item into a File as soon as it is displayed, so a later tap can call
 * navigator.share synchronously (iOS drops the user activation across a slow fetch).
 */
export function usePreparedFile(mediaId: string | null, kind: "audio" | "video", baseName: string): PreparedFile {
  const [state, setState] = useState<PreparedFile>({ status: "idle", file: null });

  useEffect(() => {
    if (!mediaId) {
      setState({ status: "idle", file: null });
      return;
    }
    const ctrl = new AbortController();
    setState({ status: "loading", file: null });
    (async () => {
      try {
        const res = await fetch(mediaPath(mediaId), { signal: ctrl.signal });
        if (!res.ok) throw new Error(String(res.status));
        const blob = await res.blob();
        const spec = shareFileSpec(kind, blob.type || res.headers.get("content-type"), baseName);
        const file = new File([blob], spec.name, { type: spec.type, lastModified: Date.now() });
        if (!ctrl.signal.aborted) setState({ status: "ready", file });
      } catch {
        if (!ctrl.signal.aborted) setState({ status: "error", file: null });
      }
    })();
    return () => ctrl.abort();
  }, [mediaId, kind, baseName]);

  return state;
}
