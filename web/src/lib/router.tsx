import { type AnchorHTMLAttributes, type MouseEvent, useSyncExternalStore } from "react";

/** Minimal history-API router: the app has five routes, which doesn't justify a dependency. */

export type Route =
  | { name: "compose"; query: URLSearchParams }
  | { name: "message"; id: string }
  | { name: "history"; query: URLSearchParams }
  | { name: "contacts" }
  | { name: "settings" }
  | { name: "notFound" };

export function matchRoute(pathname: string, search: string): Route {
  const query = new URLSearchParams(search);
  const path = pathname.replace(/\/+$/, "") || "/";
  if (path === "/") return { name: "compose", query };
  const m = /^\/m\/([^/]+)$/.exec(path);
  if (m) return { name: "message", id: decodeURIComponent(m[1]!) };
  if (path === "/history") return { name: "history", query };
  if (path === "/contacts") return { name: "contacts" };
  if (path === "/settings") return { name: "settings" };
  return { name: "notFound" };
}

const listeners = new Set<() => void>();
function emit() {
  for (const l of listeners) l();
}
if (typeof window !== "undefined") window.addEventListener("popstate", emit);

function subscribe(l: () => void) {
  listeners.add(l);
  return () => listeners.delete(l);
}
const getLocation = () => window.location.pathname + window.location.search;

export function useLocation(): string {
  return useSyncExternalStore(subscribe, getLocation, () => "/");
}

export function useRoute(): Route {
  const loc = useLocation();
  const q = loc.indexOf("?");
  return matchRoute(q === -1 ? loc : loc.slice(0, q), q === -1 ? "" : loc.slice(q));
}

export function navigate(to: string, opts: { replace?: boolean } = {}): void {
  if (to === getLocation()) return;
  if (opts.replace) window.history.replaceState(null, "", to);
  else window.history.pushState(null, "", to);
  window.scrollTo(0, 0);
  emit();
}

export function Link({ to, onClick, ...rest }: AnchorHTMLAttributes<HTMLAnchorElement> & { to: string }) {
  const handle = (e: MouseEvent<HTMLAnchorElement>) => {
    onClick?.(e);
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    e.preventDefault();
    navigate(to);
  };
  return <a href={to} onClick={handle} {...rest} />;
}
