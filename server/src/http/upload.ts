import fs from "node:fs";
import fsp from "node:fs/promises";
import { Readable, Transform } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { ReadableStream as WebReadableStream } from "node:stream/web";
import busboy from "busboy";
import { HttpError } from "../errors.js";

export interface ReceivedFile {
  path: string;
  filename: string | null;
  mime: string;
  size: number;
}

const tooLarge = (max: number) => new HttpError(413, `File is too large (limit ${Math.round(max / 1024 / 1024)} MB).`);

function checkDeclaredLength(req: Request, maxBytes: number) {
  const len = Number(req.headers.get("content-length"));
  if (Number.isFinite(len) && len > maxBytes + 1024 * 1024) throw tooLarge(maxBytes);
}

function nodeStream(req: Request): Readable {
  if (!req.body) throw new HttpError(400, "Request body is empty.");
  return Readable.fromWeb(req.body as unknown as WebReadableStream<Uint8Array>);
}

/** Stream a multipart body to disk: text fields in memory, the single `file` part to `destPath()`. */
export async function receiveMultipart(
  req: Request,
  destPath: () => string,
  maxBytes: number,
): Promise<{ fields: Record<string, string>; file: ReceivedFile | null }> {
  checkDeclaredLength(req, maxBytes);
  const contentType = req.headers.get("content-type") ?? "";
  let bb: busboy.Busboy;
  try {
    bb = busboy({ headers: { "content-type": contentType }, limits: { fileSize: maxBytes, files: 1, fields: 30, fieldSize: 200_000 } });
  } catch {
    throw new HttpError(400, "Malformed multipart request.");
  }
  const fields: Record<string, string> = {};
  let file: ReceivedFile | null = null;
  let fileWrite: Promise<void> = Promise.resolve();
  let problem: HttpError | null = null;

  bb.on("field", (name, value) => {
    fields[name] = value;
  });
  bb.on("file", (name, stream, info) => {
    if (name !== "file" || file) {
      stream.resume();
      return;
    }
    const f: ReceivedFile = { path: destPath(), filename: info.filename ?? null, mime: info.mimeType || "application/octet-stream", size: 0 };
    file = f;
    stream.on("data", (chunk: Buffer) => {
      f.size += chunk.length;
    });
    stream.on("limit", () => {
      problem = tooLarge(maxBytes);
    });
    fileWrite = pipeline(stream, fs.createWriteStream(f.path));
  });

  try {
    await pipeline(nodeStream(req), bb);
    await fileWrite;
  } catch (err) {
    const f = file as ReceivedFile | null;
    if (f) await fsp.rm(f.path, { force: true });
    throw err instanceof HttpError ? err : new HttpError(400, "Upload was interrupted or malformed.");
  }
  const f = file as ReceivedFile | null;
  if (problem || (f && f.size === 0)) {
    if (f) await fsp.rm(f.path, { force: true });
    if (problem) throw problem;
    return { fields, file: null };
  }
  return { fields, file: f };
}

/** Stream a raw request body to `path` with a size cap. */
export async function receiveRaw(req: Request, path: string, maxBytes: number): Promise<ReceivedFile> {
  checkDeclaredLength(req, maxBytes);
  let size = 0;
  const limiter = new Transform({
    transform(chunk: Buffer, _enc, cb) {
      size += chunk.length;
      if (size > maxBytes) cb(tooLarge(maxBytes));
      else cb(null, chunk);
    },
  });
  try {
    await pipeline(nodeStream(req), limiter, fs.createWriteStream(path));
  } catch (err) {
    await fsp.rm(path, { force: true });
    throw err instanceof HttpError ? err : new HttpError(400, "Upload was interrupted.");
  }
  if (size === 0) {
    await fsp.rm(path, { force: true });
    throw new HttpError(400, "Request body is empty.");
  }
  return { path, filename: null, mime: req.headers.get("content-type") ?? "application/octet-stream", size };
}
