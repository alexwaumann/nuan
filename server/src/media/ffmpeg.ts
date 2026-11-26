import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";

/** Run a binary directly (never through a shell). */
export function run(bin: string, args: string[], timeoutMs = 300_000): Promise<{ stdout: string; stderr: string }> {
  return new Promise((resolve, reject) => {
    execFile(bin, args, { timeout: timeoutMs, maxBuffer: 32 * 1024 * 1024, windowsHide: true }, (err, stdout, stderr) => {
      if (err) {
        const tail = String(stderr || "").trim().split("\n").slice(-4).join(" | ");
        reject(new MediaError(`${path.basename(bin)} failed${tail ? `: ${tail}` : ` (${err.message})`}`));
      } else resolve({ stdout: String(stdout), stderr: String(stderr) });
    });
  });
}

export class MediaError extends Error {}

export interface ProbeResult {
  hasAudio: boolean;
  /** A real video track (cover art / attached pictures do not count). */
  hasVideo: boolean;
  durationSec: number | null;
  formatName: string | null;
  audioCodec: string | null;
  videoCodec: string | null;
}

interface FfprobeJson {
  streams?: { codec_type?: string; codec_name?: string; disposition?: { attached_pic?: number }; pix_fmt?: string }[];
  format?: { duration?: string; format_name?: string };
}

export function parseProbe(json: FfprobeJson): ProbeResult {
  const streams = json.streams ?? [];
  const audio = streams.find((s) => s.codec_type === "audio");
  const video = streams.find((s) => s.codec_type === "video" && !s.disposition?.attached_pic);
  const dur = Number(json.format?.duration);
  return {
    hasAudio: Boolean(audio),
    hasVideo: Boolean(video),
    durationSec: Number.isFinite(dur) ? dur : null,
    formatName: json.format?.format_name ?? null,
    audioCodec: audio?.codec_name ?? null,
    videoCodec: video?.codec_name ?? null,
  };
}

export async function probe(file: string): Promise<ProbeResult> {
  let out: string;
  try {
    ({ stdout: out } = await run("ffprobe", ["-v", "error", "-show_streams", "-show_format", "-of", "json", file], 60_000));
  } catch {
    throw new MediaError("Could not read this file as audio or video (unsupported or corrupt format).");
  }
  return parseProbe(JSON.parse(out) as FfprobeJson);
}

/** Compact mono AAC used for storage and for the model. */
export const NORMALIZED = { sampleRate: 24000, bitrate: "48k" } as const;

/** Extract the (best) audio track into compact mono AAC .m4a; video is dropped. */
export async function extractAudio(input: string, output: string): Promise<void> {
  await run("ffmpeg", [
    "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
    "-i", input,
    "-vn", "-sn", "-dn",
    "-ac", "1", "-ar", String(NORMALIZED.sampleRate),
    "-c:a", "aac", "-b:a", NORMALIZED.bitrate,
    "-movflags", "+faststart",
    output,
  ]);
}

/** Peak level in dBFS (-Infinity for digital silence). */
export async function maxVolumeDb(file: string): Promise<number> {
  const { stderr } = await run("ffmpeg", ["-nostdin", "-hide_banner", "-i", file, "-af", "volumedetect", "-vn", "-f", "null", "-"]);
  const m = /max_volume:\s*(-?[\d.]+|-inf) dB/.exec(stderr);
  if (!m) return 0;
  return m[1] === "-inf" ? -Infinity : Number(m[1]);
}

/** TTS WAV -> AAC .m4a for sharing. */
export async function wavToM4a(input: string, output: string): Promise<void> {
  await run("ffmpeg", [
    "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
    "-i", input,
    "-ac", "1", "-c:a", "aac", "-b:a", "64k",
    "-movflags", "+faststart",
    output,
  ]);
}

const CARD = { size: 720, bg: "0x1E1B2E", wave: "0xF4A261", accent: "0x2A2540" } as const;

/**
 * MP4 "audio card": a generated still (solid background + waveform of the clip)
 * with the audio, H.264 yuv420p + AAC so iPhone chat apps accept it as a video.
 */
export async function audioCard(audio: string, output: string, workDir: string): Promise<void> {
  const still = path.join(workDir, `${path.basename(output)}.wave.png`);
  const duration = (await probe(audio)).durationSec;
  try {
    await run("ffmpeg", [
      "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
      "-i", audio,
      "-filter_complex", `[0:a]aformat=channel_layouts=mono,showwavespic=s=600x220:colors=${CARD.wave}:scale=sqrt:draw=full[w]`,
      "-map", "[w]", "-frames:v", "1",
      still,
    ]);
    const s = CARD.size;
    await run("ffmpeg", [
      "-nostdin", "-hide_banner", "-loglevel", "error", "-y",
      "-f", "lavfi", "-i", `color=c=${CARD.bg}:s=${s}x${s}:r=2`,
      "-loop", "1", "-framerate", "2", "-i", still,
      "-i", audio,
      "-filter_complex",
      [
        `[0:v]drawbox=x=40:y=${s / 2 - 150}:w=${s - 80}:h=300:color=${CARD.accent}:t=fill[bg]`,
        `[bg][1:v]overlay=(W-w)/2:(H-h)/2:shortest=1,format=yuv420p[v]`,
      ].join(";"),
      "-map", "[v]", "-map", "2:a",
      "-c:v", "libx264", "-preset", "veryfast", "-tune", "stillimage", "-profile:v", "main", "-pix_fmt", "yuv420p", "-r", "2", "-g", "20",
      "-c:a", "aac", "-b:a", "64k", "-ac", "1",
      // Explicit duration (rounded up to a whole frame) so the picture lasts as long as the audio.
      ...(duration ? ["-t", (Math.ceil(duration * 2) / 2).toFixed(2)] : ["-shortest"]),
      "-movflags", "+faststart",
      output,
    ]);
  } finally {
    await fs.rm(still, { force: true });
  }
}
