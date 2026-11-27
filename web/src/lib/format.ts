import type { LanguageInfo, Message, Register } from "@translate/shared";

export function languageName(code: string, languages: LanguageInfo[]): string {
  const base = code.toLowerCase();
  const hit = languages.find((l) => l.code.toLowerCase() === base) ?? languages.find((l) => base.startsWith(l.code.toLowerCase() + "-"));
  return hit?.name ?? code.toUpperCase();
}

/** "just now", "5 min ago", "2 h ago", "yesterday", then a short date. */
export function relativeTime(iso: string, now = Date.now()): string {
  const t = Date.parse(iso);
  if (Number.isNaN(t)) return "";
  const diff = Math.max(0, now - t);
  const min = Math.floor(diff / 60_000);
  if (min < 1) return "just now";
  if (min < 60) return `${min} min ago`;
  const h = Math.floor(min / 60);
  if (h < 24) return `${h} h ago`;
  const d = new Date(t);
  const today = new Date(now);
  const yesterday = new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1);
  if (d >= yesterday) return "yesterday";
  const sameYear = d.getFullYear() === today.getFullYear();
  return d.toLocaleDateString(undefined, { month: "short", day: "numeric", ...(sameYear ? {} : { year: "numeric" }) });
}

export function fullTime(iso: string): string {
  const t = Date.parse(iso);
  return Number.isNaN(t) ? "" : new Date(t).toLocaleString();
}

/** One line to represent a message in a list. */
export function messageSummary(m: Message): string {
  if (m.intent?.gist) return m.intent.gist;
  if (m.direction === "reply" && m.renders[0]) return m.renders[0].text;
  if (m.inputText) return m.inputText;
  if (m.status === "failed") return m.error ?? "Failed";
  return m.inputKind === "video" ? "Screen recording" : m.inputKind === "audio" ? "Voice message" : "Message";
}

export const REGISTER_LABEL: Record<Register, string> = {
  intimate: "Intimate",
  casual: "Casual",
  polite: "Polite",
  formal: "Formal",
};

export const REGISTER_HINT: Record<Register, string> = {
  intimate: "partner, closest friends",
  casual: "friends",
  polite: "acquaintances, elders",
  formal: "official, strangers",
};

/** The register hint as a sentence-case line, e.g. "Acquaintances, elders". */
export function registerHint(r: Register): string {
  const h = REGISTER_HINT[r];
  return h.charAt(0).toUpperCase() + h.slice(1);
}

/** The URL an iOS Shortcut posts shared media to. */
export function shortcutIngestUrl(origin: string, direction: "understand" | "reply" = "understand"): string {
  return `${origin.replace(/\/+$/, "")}/api/shortcuts/ingest?direction=${direction}`;
}
