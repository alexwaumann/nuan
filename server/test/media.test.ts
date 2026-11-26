import fs from "node:fs";
import path from "node:path";
import { beforeAll, describe, expect, it } from "vitest";
import { audioCard, extractAudio, maxVolumeDb, probe, run, wavToM4a } from "../src/media/ffmpeg.js";
import { MediaStore } from "../src/media/store.js";
import { openMemoryDb } from "../src/db/index.js";
import { Store } from "../src/store.js";
import { makeScreenRecording, makeWav, tmpDir } from "./helpers.js";

async function streams(file: string) {
  const { stdout } = await run("ffprobe", ["-v", "error", "-show_streams", "-of", "json", file]);
  return (JSON.parse(stdout) as { streams: Record<string, unknown>[] }).streams;
}

describe("ffmpeg media", () => {
  const dir = tmpDir();
  const rec = path.join(dir, "rec.mp4");
  beforeAll(async () => {
    await makeScreenRecording(rec);
  });

  it("probes a screen recording as video with audio", async () => {
    const p = await probe(rec);
    expect(p).toMatchObject({ hasAudio: true, hasVideo: true, audioCodec: "aac", videoCodec: "h264" });
  });

  it("detects files with no audio", async () => {
    const f = path.join(dir, "noaudio.mp4");
    await makeScreenRecording(f, { audio: false });
    expect((await probe(f)).hasAudio).toBe(false);
  });

  it("rejects non-media", async () => {
    const f = path.join(dir, "x.txt");
    fs.writeFileSync(f, "hello");
    await expect(probe(f)).rejects.toThrow(/Could not read/);
  });

  it("extracts compact mono AAC without video", async () => {
    const out = path.join(dir, "out.m4a");
    await extractAudio(rec, out);
    const s = await streams(out);
    expect(s).toHaveLength(1);
    expect(s[0]).toMatchObject({ codec_type: "audio", codec_name: "aac", channels: 1, sample_rate: "24000" });
    expect(await maxVolumeDb(out)).toBeGreaterThan(-30);
  });

  it("flags silence", async () => {
    const f = path.join(dir, "silent.mp4");
    await makeScreenRecording(f, { silent: true });
    const out = path.join(dir, "silent.m4a");
    await extractAudio(f, out);
    expect(await maxVolumeDb(out)).toBeLessThan(-70);
  });

  it("builds m4a + iPhone-friendly audio card from a WAV", async () => {
    const wav = path.join(dir, "tts.wav");
    await makeWav(wav, 2);
    const m4a = path.join(dir, "tts.m4a");
    await wavToM4a(wav, m4a);
    const card = path.join(dir, "card.mp4");
    await audioCard(m4a, card, dir);
    const s = await streams(card);
    const v = s.find((x) => x.codec_type === "video");
    const a = s.find((x) => x.codec_type === "audio");
    expect(v).toMatchObject({ codec_name: "h264", pix_fmt: "yuv420p" });
    expect(a).toMatchObject({ codec_name: "aac" });
    expect(fs.statSync(card).size).toBeLessThan(200_000);
    expect(fs.readdirSync(dir).some((n) => n.endsWith(".wave.png"))).toBe(false);
  });
});

describe("retention sweep", () => {
  it("removes old media files but keeps rows, never touches fresh ones; 0 keeps forever", async () => {
    const dir = tmpDir();
    const { db, sqlite } = openMemoryDb();
    const store = new Store(db);
    const media = new MediaStore(dir, store);
    const oldF = media.allocate(".m4a");
    fs.writeFileSync(oldF.abs, "old");
    media.register(oldF, "source_audio", "m1");
    const newF = media.allocate(".m4a");
    fs.writeFileSync(newF.abs, "new");
    media.register(newF, "source_audio", "m1");
    const tenDays = Date.now() + 10 * 86_400_000;
    // Pretend the "new" file was created right before the sweep time.
    sqlite.prepare("UPDATE media SET created_at = ? WHERE id = ?").run(new Date(tenDays - 1000).toISOString(), newF.id);

    expect(await media.sweep(0, tenDays)).toBe(0);
    expect(fs.existsSync(oldF.abs)).toBe(true);

    expect(await media.sweep(7, tenDays)).toBe(1);
    expect(fs.existsSync(oldF.abs)).toBe(false);
    expect(fs.existsSync(newF.abs)).toBe(true);
    expect(media.resolve(oldF.id)).toBeNull();
    expect(store.getMedia(oldF.id)?.purgedAt).toBeTruthy();
  });
});
