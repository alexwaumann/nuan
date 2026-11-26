import type { Message, MessageStatus } from "@translate/shared";

/** Longest we keep watching a ready reply for its automatic first render before giving up. */
export const AUTO_RENDER_WAIT_MS = 120_000;

/**
 * A reply that finished stage 1 with no render yet, and where the server will render automatically
 * (the web app always sends a tone when creating a reply; the server skips this when confirmIntentFirst).
 */
export function awaitingAutoRender(m: Message, confirmIntentFirst: boolean): boolean {
  return m.direction === "reply" && m.status === "ready" && m.renders.length === 0 && !confirmIntentFirst && !m.intentEdited;
}

/** Whether nothing more will change on the server without the user doing something. */
export function isSettled(m: Message, confirmIntentFirst: boolean, waitedForRenderMs = 0): boolean {
  if (m.status === "failed") return true;
  if (m.status !== "ready") return false;
  if (awaitingAutoRender(m, confirmIntentFirst)) return waitedForRenderMs > AUTO_RENDER_WAIT_MS;
  return true;
}

export type StageState = "done" | "active" | "todo" | "failed";
export type Stage = { key: "received" | "extracting_audio" | "understanding" | "rendering"; label: string; state: StageState };

const ORDER: MessageStatus[] = ["queued", "extracting_audio", "understanding", "ready"];

/** The staged progress list shown while a message is being processed. */
export function stagesFor(m: Message, renderPending: boolean): Stage[] {
  const hasMedia = m.inputKind !== "text";
  const reply = m.direction === "reply";
  const idx = ORDER.indexOf(m.status);
  const failed = m.status === "failed";

  const stages: Stage[] = [{ key: "received", label: hasMedia ? "Uploaded" : "Received", state: "done" }];
  if (hasMedia) stages.push({ key: "extracting_audio", label: "Extracting audio", state: "todo" });
  stages.push({ key: "understanding", label: reply ? "Working out what you mean" : "Understanding", state: "todo" });
  if (reply) stages.push({ key: "rendering", label: "Writing it in their language", state: "todo" });

  for (const s of stages) {
    if (s.key === "received") continue;
    if (s.key === "rendering") {
      if (m.renders.length > 0) s.state = "done";
      else if (m.status === "ready") s.state = renderPending ? "active" : "todo";
      continue;
    }
    const stageIdx = ORDER.indexOf(s.key);
    if (failed) continue;
    if (idx > stageIdx) s.state = "done";
    else if (idx === stageIdx) s.state = "active";
  }

  if (failed) {
    // Mark the first unfinished stage as the one that failed. Without finer info, assume the
    // furthest stage that has no output yet.
    const target = m.intent
      ? stages.find((s) => s.key === "rendering")
      : stages.find((s) => s.key === "understanding");
    if (hasMedia && !m.audioMediaId && !m.intent) {
      const ex = stages.find((s) => s.key === "extracting_audio");
      if (ex) ex.state = "failed";
    } else if (target) {
      target.state = "failed";
      for (const s of stages) {
        if (s === target) break;
        s.state = "done";
      }
    }
  }
  return stages;
}

export const STATUS_LABEL: Record<MessageStatus, string> = {
  queued: "Waiting",
  extracting_audio: "Extracting audio",
  understanding: "Understanding",
  ready: "Ready",
  failed: "Failed",
};
