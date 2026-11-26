import { useEffect, useRef, useState } from "react";
import { formatDuration, micErrorMessage, pickRecorderMime, recordingFileName } from "../lib/media";
import { Icon } from "./Icon";

/** Auto-stop after this long so a forgotten recording doesn't grow forever. */
const MAX_SECONDS = 10 * 60;

type Phase = { kind: "idle" } | { kind: "starting" } | { kind: "recording"; startedAt: number } | { kind: "error"; message: string };

/**
 * Microphone recorder. Starts only from a tap (iOS requirement), shows a live timer and a big stop
 * control, releases the mic on stop, and hands back a File with an extension matching recorder.mimeType.
 */
export function Recorder({ onRecorded, disabled }: { onRecorded: (file: File, seconds: number) => void; disabled?: boolean }) {
  const [phase, setPhase] = useState<Phase>({ kind: "idle" });
  const [elapsed, setElapsed] = useState(0);
  const recRef = useRef<MediaRecorder | null>(null);
  const streamRef = useRef<MediaStream | null>(null);
  const chunksRef = useRef<Blob[]>([]);
  const startRef = useRef(0);
  const onRecordedRef = useRef(onRecorded);
  onRecordedRef.current = onRecorded;

  const release = () => {
    streamRef.current?.getTracks().forEach((t) => t.stop());
    streamRef.current = null;
  };

  // Release the mic if the component goes away mid-recording.
  useEffect(
    () => () => {
      const r = recRef.current;
      if (r && r.state !== "inactive") {
        r.ondataavailable = null;
        r.onstop = null;
        try {
          r.stop();
        } catch {
          /* ignore */
        }
      }
      release();
    },
    [],
  );

  useEffect(() => {
    if (phase.kind !== "recording") return;
    const t = setInterval(() => {
      const s = (Date.now() - phase.startedAt) / 1000;
      setElapsed(s);
      if (s >= MAX_SECONDS) stop();
    }, 250);
    return () => clearInterval(t);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [phase]);

  const start = async () => {
    const secure = typeof window !== "undefined" && window.isSecureContext;
    if (!secure || !navigator.mediaDevices?.getUserMedia || typeof MediaRecorder === "undefined") {
      setPhase({ kind: "error", message: micErrorMessage(null, secure) });
      return;
    }
    setPhase({ kind: "starting" });
    let stream: MediaStream;
    try {
      stream = await navigator.mediaDevices.getUserMedia({ audio: { echoCancellation: true, noiseSuppression: true } });
    } catch (err) {
      setPhase({ kind: "error", message: micErrorMessage(err, true) });
      return;
    }
    streamRef.current = stream;
    const mimeType = pickRecorderMime(MediaRecorder.isTypeSupported?.bind(MediaRecorder));
    let rec: MediaRecorder;
    try {
      rec = mimeType ? new MediaRecorder(stream, { mimeType }) : new MediaRecorder(stream);
    } catch (err) {
      release();
      setPhase({ kind: "error", message: micErrorMessage(err, true) });
      return;
    }
    chunksRef.current = [];
    rec.ondataavailable = (e) => {
      if (e.data && e.data.size > 0) chunksRef.current.push(e.data);
    };
    rec.onstop = () => {
      release();
      const type = rec.mimeType || mimeType || chunksRef.current[0]?.type || "audio/mp4";
      const blob = new Blob(chunksRef.current, { type });
      const seconds = (Date.now() - startRef.current) / 1000;
      chunksRef.current = [];
      recRef.current = null;
      setPhase({ kind: "idle" });
      setElapsed(0);
      if (blob.size > 0) onRecordedRef.current(new File([blob], recordingFileName(type), { type }), seconds);
      else setPhase({ kind: "error", message: "Nothing was recorded. Try again." });
    };
    rec.onerror = () => {
      release();
      setPhase({ kind: "error", message: "Recording stopped unexpectedly." });
    };
    recRef.current = rec;
    startRef.current = Date.now();
    // A timeslice makes Safari deliver data periodically instead of one blob at the end.
    rec.start(1000);
    setElapsed(0);
    setPhase({ kind: "recording", startedAt: startRef.current });
  };

  const stop = () => {
    const r = recRef.current;
    if (r && r.state !== "inactive") r.stop();
    else release();
  };

  if (phase.kind === "recording") {
    return (
      <div className="recorder is-recording">
        <span className="rec-dot" aria-hidden="true" />
        <span className="rec-time" role="timer" aria-live="off">
          {formatDuration(elapsed)}
        </span>
        <span className="rec-label">Recording…</span>
        <button type="button" className="btn btn-stop" onClick={stop} aria-label="Stop recording">
          <Icon name="stop" />
          Stop
        </button>
      </div>
    );
  }

  return (
    <div className="recorder">
      <button type="button" className="btn btn-input" onClick={start} disabled={disabled || phase.kind === "starting"}>
        <Icon name="mic" />
        {phase.kind === "starting" ? "Allow the microphone…" : "Record"}
      </button>
      {phase.kind === "error" && (
        <p className="field-error" role="alert">
          {phase.message}
        </p>
      )}
    </div>
  );
}
