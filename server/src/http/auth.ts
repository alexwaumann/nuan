import { timingSafeEqual } from "node:crypto";

/** Headers that indicate the request came through a proxy (e.g. Tailscale Serve). */
const FORWARDING_HEADERS = ["x-forwarded-for", "x-forwarded-host", "x-forwarded-proto", "forwarded", "x-real-ip", "tailscale-user-login"];

export function isLoopback(addr: string | undefined): boolean {
  if (!addr) return false;
  return addr === "127.0.0.1" || addr === "::1" || addr === "::ffff:127.0.0.1" || addr.startsWith("127.");
}

/**
 * Access gate for /api/*. With ALLOWED_TAILSCALE_LOGIN set, the request must carry
 * a matching `Tailscale-User-Login` (injected by Tailscale Serve) — except a direct
 * loopback request with no forwarding headers at all (local dev / curl).
 */
export function checkAccess(opts: {
  allowedLogin: string | undefined;
  remoteAddr: string | undefined;
  header: (name: string) => string | undefined;
}): { ok: true } | { ok: false; reason: string } {
  if (!opts.allowedLogin) return { ok: true };
  const login = opts.header("tailscale-user-login");
  if (login !== undefined) {
    return login.trim().toLowerCase() === opts.allowedLogin.trim().toLowerCase() ? { ok: true } : { ok: false, reason: "This Tailscale user is not allowed." };
  }
  const forwarded = FORWARDING_HEADERS.some((h) => opts.header(h) !== undefined);
  if (!forwarded && isLoopback(opts.remoteAddr)) return { ok: true };
  return { ok: false, reason: "Not authorized." };
}

export function tokenMatches(expected: string | undefined, given: string | undefined): boolean {
  if (!expected) return true;
  if (!given) return false;
  const a = Buffer.from(expected);
  const b = Buffer.from(given);
  return a.length === b.length && timingSafeEqual(a, b);
}

/** Public origin of a request as seen by the client (honours proxy headers). */
export function publicOrigin(header: (name: string) => string | undefined, fallbackHost: string): string {
  const first = (v: string | undefined) => v?.split(",")[0]?.trim() || undefined;
  const host = first(header("x-forwarded-host")) ?? first(header("host")) ?? fallbackHost;
  const proto = first(header("x-forwarded-proto")) ?? "http";
  return `${proto}://${host}`;
}
