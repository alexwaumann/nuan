import { Message } from "@translate/shared";
import { useCallback, useEffect, useRef, useState } from "react";
import { ApiError, api, errorText, parseWith } from "./api";
import { awaitingAutoRender, isSettled } from "./progress";

export type MessageState = {
  message: Message | null;
  /** Error loading the message at all (nothing to show). */
  loadError: string | null;
  /** Transient trouble while watching (we still show the last snapshot). */
  watchError: string | null;
  /** "live" = SSE connected, "polling" = fallback, "idle" = nothing left to wait for. */
  mode: "live" | "polling" | "idle";
  /** The server is expected to produce the first render on its own. */
  autoRenderPending: boolean;
};

const POLL_MS = 2500;
/** If SSE delivered nothing for this long while work is in progress, poll as well. */
const SSE_QUIET_MS = 8000;

/**
 * Follow a message: initial GET, then SSE snapshots (`/events`) with a polling fallback, until the
 * message is settled. `replace` lets the screen apply responses from PATCH/POST calls and resumes
 * watching if the new snapshot is in progress (e.g. after "re-read").
 */
export function useMessage(id: string, confirmIntentFirst: boolean) {
  const [state, setState] = useState<MessageState>({ message: null, loadError: null, watchError: null, mode: "polling", autoRenderPending: false });
  const [watchToken, setWatchToken] = useState(0);
  const messageRef = useRef<Message | null>(null);
  const readySinceRef = useRef<number | null>(null);

  const apply = useCallback(
    (m: Message) => {
      if (m.id !== id) return;
      messageRef.current = m;
      if (awaitingAutoRender(m, confirmIntentFirst)) readySinceRef.current ??= Date.now();
      else readySinceRef.current = null;
      const waited = readySinceRef.current ? Date.now() - readySinceRef.current : 0;
      const pending = awaitingAutoRender(m, confirmIntentFirst) && !isSettled(m, confirmIntentFirst, waited);
      setState((s) => ({ ...s, message: m, loadError: null, watchError: null, autoRenderPending: pending }));
    },
    [id, confirmIntentFirst],
  );

  const settledNow = useCallback(() => {
    const m = messageRef.current;
    if (!m) return false;
    const waited = readySinceRef.current ? Date.now() - readySinceRef.current : 0;
    return isSettled(m, confirmIntentFirst, waited);
  }, [confirmIntentFirst]);

  useEffect(() => {
    let cancelled = false;
    let es: EventSource | null = null;
    let pollTimer: ReturnType<typeof setTimeout> | undefined;
    let lastEventAt = 0;
    const abort = new AbortController();

    const finish = () => {
      es?.close();
      es = null;
      clearTimeout(pollTimer);
      if (!cancelled) setState((s) => ({ ...s, mode: "idle", autoRenderPending: settledNow() ? false : s.autoRenderPending }));
    };

    const fetchOnce = async () => {
      try {
        const m = await api.message(id, abort.signal);
        if (cancelled) return;
        apply(m);
      } catch (err) {
        if (cancelled) return;
        const msg = errorText(err);
        setState((s) => (s.message ? { ...s, watchError: msg } : { ...s, loadError: msg }));
        throw err;
      }
    };

    const schedulePoll = () => {
      clearTimeout(pollTimer);
      pollTimer = setTimeout(async () => {
        if (cancelled) return;
        if (settledNow()) return finish();
        const sseHealthy = es && es.readyState === EventSource.OPEN && Date.now() - lastEventAt < SSE_QUIET_MS;
        if (!sseHealthy) {
          if (!es) setState((s) => (s.mode === "polling" ? s : { ...s, mode: "polling" }));
          await fetchOnce().catch(() => undefined);
          if (settledNow()) return finish();
        }
        schedulePoll();
      }, POLL_MS);
    };

    const openStream = () => {
      if (typeof EventSource === "undefined") return;
      try {
        es = new EventSource(`/api/messages/${encodeURIComponent(id)}/events`);
      } catch {
        es = null;
        return;
      }
      es.onopen = () => {
        lastEventAt = Date.now();
        if (!cancelled) setState((s) => ({ ...s, mode: "live" }));
      };
      es.onmessage = (ev: MessageEvent<string>) => {
        lastEventAt = Date.now();
        let data: unknown;
        try {
          data = JSON.parse(ev.data);
        } catch {
          return; // keep-alive or junk
        }
        try {
          apply(parseWith(Message, data, "message update"));
        } catch (err) {
          setState((s) => ({ ...s, watchError: errorText(err) }));
          return;
        }
        if (settledNow()) finish();
      };
      es.onerror = () => {
        // Server closed the stream (normal after completion) or the connection dropped.
        // EventSource would reconnect forever; we take over with polling instead.
        es?.close();
        es = null;
        if (cancelled) return;
        if (settledNow()) finish();
        else {
          setState((s) => ({ ...s, mode: "polling" }));
          void fetchOnce().catch(() => undefined);
        }
      };
    };

    (async () => {
      try {
        await fetchOnce();
      } catch (err) {
        if (!messageRef.current) {
          // Nothing to show yet. A 404 is final; anything else may be transient, so keep trying quietly.
          if (!(err instanceof ApiError && err.status === 404)) schedulePoll();
          return;
        }
      }
      if (cancelled) return;
      if (settledNow()) return finish();
      openStream();
      schedulePoll();
    })();

    const onVisible = () => {
      if (document.visibilityState === "visible" && !settledNow()) void fetchOnce().catch(() => undefined);
    };
    document.addEventListener("visibilitychange", onVisible);

    return () => {
      cancelled = true;
      abort.abort();
      es?.close();
      clearTimeout(pollTimer);
      document.removeEventListener("visibilitychange", onVisible);
    };
  }, [id, watchToken, apply, settledNow]);

  /** Apply a fresh snapshot from an API response; resumes watching if it is in progress. */
  const replace = useCallback(
    (m: Message) => {
      apply(m);
      const waited = readySinceRef.current ? Date.now() - readySinceRef.current : 0;
      if (!isSettled(m, confirmIntentFirst, waited)) setWatchToken((n) => n + 1);
    },
    [apply, confirmIntentFirst],
  );

  const retry = useCallback(() => {
    setState((s) => ({ ...s, loadError: null, watchError: null }));
    setWatchToken((n) => n + 1);
  }, []);

  return { ...state, replace, retry };
}
