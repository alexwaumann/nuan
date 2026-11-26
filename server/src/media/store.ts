import fs from "node:fs";
import fsp from "node:fs/promises";
import path from "node:path";
import { newId, nowIso, type Store } from "../store.js";

export type MediaKind = "source_audio" | "render_audio" | "render_card";

const EXT_MIME: Record<string, string> = { ".m4a": "audio/mp4", ".mp4": "video/mp4", ".wav": "audio/wav" };

/** Files under DATA_DIR/media (kept, subject to retention) and DATA_DIR/uploads (transient). */
export class MediaStore {
  readonly mediaDir: string;
  readonly uploadsDir: string;
  readonly tmpDir: string;

  constructor(
    dataDir: string,
    private readonly store: Store,
  ) {
    this.mediaDir = path.join(dataDir, "media");
    this.uploadsDir = path.join(dataDir, "uploads");
    this.tmpDir = path.join(dataDir, "tmp");
    for (const d of [this.mediaDir, this.uploadsDir, this.tmpDir]) fs.mkdirSync(d, { recursive: true });
  }

  /** A fresh path for an incoming upload. */
  uploadPath(): string {
    return path.join(this.uploadsDir, `${newId()}.upload`);
  }

  tmpPath(ext: string): string {
    return path.join(this.tmpDir, `${newId()}${ext}`);
  }

  /** Reserve an id + path for a new media file; call `register` once the file is written. */
  allocate(ext: ".m4a" | ".mp4" | ".wav"): { id: string; abs: string; rel: string } {
    const id = newId();
    const rel = `${id}${ext}`;
    return { id, rel, abs: path.join(this.mediaDir, rel) };
  }

  register(a: { id: string; rel: string; abs: string }, kind: MediaKind, messageId: string) {
    const size = fs.statSync(a.abs).size;
    const mime = EXT_MIME[path.extname(a.rel)] ?? "application/octet-stream";
    this.store.insertMedia({ id: a.id, file: a.rel, mime, kind, size, messageId, createdAt: nowIso() });
  }

  /** Resolve a media id to a live file, or null when unknown/purged/missing. */
  resolve(id: string): { path: string; mime: string; size: number; kind: string } | null {
    const row = this.store.getMedia(id);
    if (!row || row.purgedAt) return null;
    const abs = path.join(this.mediaDir, row.file);
    try {
      const st = fs.statSync(abs);
      return { path: abs, mime: row.mime, size: st.size, kind: row.kind };
    } catch {
      return null;
    }
  }

  async deleteForMessage(messageId: string) {
    for (const row of this.store.mediaForMessage(messageId)) {
      await fsp.rm(path.join(this.mediaDir, row.file), { force: true });
    }
    this.store.deleteMediaRows(messageId);
  }

  /**
   * Retention: remove media files older than `retentionDays` (0 = keep forever);
   * text stays. Transient uploads/tmp files older than a few hours always go.
   */
  async sweep(retentionDays: number, now = Date.now()): Promise<number> {
    let removed = 0;
    if (retentionDays > 0) {
      const cutoff = now - retentionDays * 86_400_000;
      for (const row of this.store.liveMedia()) {
        if (Date.parse(row.createdAt) < cutoff) {
          await fsp.rm(path.join(this.mediaDir, row.file), { force: true });
          this.store.markMediaPurged(row.id);
          removed++;
        }
      }
    }
    for (const dir of [this.uploadsDir, this.tmpDir]) {
      for (const name of await fsp.readdir(dir).catch(() => [] as string[])) {
        const p = path.join(dir, name);
        const st = await fsp.stat(p).catch(() => null);
        if (st && now - st.mtimeMs > 6 * 3_600_000) await fsp.rm(p, { force: true, recursive: true });
      }
    }
    return removed;
  }

  /** At startup nothing can still be using transient files. */
  async clearTransient() {
    for (const dir of [this.uploadsDir, this.tmpDir]) {
      for (const name of await fsp.readdir(dir).catch(() => [] as string[])) await fsp.rm(path.join(dir, name), { force: true, recursive: true });
    }
  }
}
