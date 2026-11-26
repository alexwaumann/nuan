import fs from "node:fs";
import path from "node:path";
import { Readable } from "node:stream";
import type { Context } from "hono";

const MIME: Record<string, string> = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json",
  ".webmanifest": "application/manifest+json",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".ico": "image/x-icon",
  ".woff2": "font/woff2",
  ".txt": "text/plain; charset=utf-8",
  ".map": "application/json",
};

/** Serve the built SPA from `root`; unknown non-file paths fall back to index.html. */
export function staticHandler(root: string) {
  const index = path.join(root, "index.html");
  return (c: Context) => {
    const urlPath = decodeURIComponent(new URL(c.req.url).pathname);
    let file = path.join(root, path.normalize(urlPath).replace(/^(\.\.[/\\])+/, ""));
    if (!file.startsWith(root)) return c.text("Not found", 404);
    let st = fs.statSync(file, { throwIfNoEntry: false });
    if (!st?.isFile()) {
      // Asset-looking paths that don't exist are real 404s; everything else is a client route.
      if (path.extname(urlPath) && !urlPath.endsWith(".html")) return c.text("Not found", 404);
      file = index;
      st = fs.statSync(file, { throwIfNoEntry: false });
      if (!st) return c.text("Not found", 404);
    }
    const immutable = file.includes(`${path.sep}assets${path.sep}`);
    const body = c.req.method === "HEAD" ? null : (Readable.toWeb(fs.createReadStream(file)) as unknown as ReadableStream);
    return new Response(body, {
      headers: {
        "content-type": MIME[path.extname(file)] ?? "application/octet-stream",
        "content-length": String(st.size),
        "cache-control": immutable ? "public, max-age=31536000, immutable" : "no-cache",
      },
    });
  };
}
