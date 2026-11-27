import fs from "node:fs/promises";
import path from "node:path";
import type { z } from "zod";
import { Intent, type Contact, type IntentPatch, type Message, type Render, type RenderRequest, type SpeakerGender, type ToneId } from "@translate/shared";
import { deriveRegister, deriveTone, deriveWantAudio } from "../defaults.js";
import { HttpError } from "../errors.js";
import { prepareSpeechText, requireLanguage } from "../languages/index.js";
import { audioCard, extractAudio, maxVolumeDb, MediaError, wavToM4a } from "../media/ffmpeg.js";
import type { MediaStore } from "../media/store.js";
import { ProviderError, type Providers, type StructuredRequest } from "../providers/index.js";
import { newId, nowIso, type Store } from "../store.js";
import { DEFAULT_TONE, ttsStyleFor } from "../tones.js";
import { Jobs } from "./jobs.js";
import { backTranslationPrompt, driftPrompt, renderPrompt, understandPrompt } from "./prompts.js";
import { BackTranslation, DriftCheck, RenderDraft, SCHEMAS } from "./schemas.js";

const HISTORY_SIZE = 6;
/** Rough guard for the TTS input limit (8,192 tokens). */
const MAX_TTS_CHARS = 4000;
/** Peak below this (dBFS) means the track is effectively silent. */
const SILENCE_DB = -70;

export class Pipeline {
  readonly jobs = new Jobs();

  constructor(
    private readonly store: Store,
    private readonly media: MediaStore,
    private readonly providers: Providers,
  ) {}

  // ---------- stage 1 ----------

  /** Queue stage 1 (and the auto-render, if any) in the background. */
  enqueue(messageId: string, opts: { smart?: boolean } = {}): boolean {
    return this.jobs.start(messageId, () => this.process(messageId, opts));
  }

  private update(id: string, patch: Parameters<Store["updateMessage"]>[1]) {
    this.store.updateMessage(id, patch);
    this.jobs.changed(id);
  }

  async process(messageId: string, opts: { smart?: boolean }) {
    try {
      await this.ingest(messageId);
      await this.understand(messageId, opts);
    } catch (err) {
      this.update(messageId, { status: "failed", error: userMessage(err) });
      return;
    }
    await this.autoRender(messageId);
  }

  /** Extract compact audio from a pending upload; the original (incl. any video) is deleted right after. */
  private async ingest(messageId: string) {
    const row = this.store.getMessageRow(messageId);
    if (!row?.pendingUpload) return;
    const upload = row.pendingUpload;
    this.update(messageId, { status: "extracting_audio" });
    const out = this.media.allocate(".m4a");
    try {
      await extractAudio(upload, out.abs);
    } catch (err) {
      await fs.rm(out.abs, { force: true });
      throw new MediaError(`Could not extract audio: ${(err as Error).message}`);
    } finally {
      await fs.rm(upload, { force: true });
      this.store.updateMessage(messageId, { pendingUpload: null });
    }
    const peak = await maxVolumeDb(out.abs).catch(() => 0);
    this.media.register(out, "source_audio", messageId);
    this.update(messageId, { audioMediaId: out.id });
    if (peak < SILENCE_DB) {
      throw new MediaError("The audio track is silent. If this is a screen recording, make sure the app's sound was playing and not muted.");
    }
  }

  private async understand(messageId: string, opts: { smart?: boolean }) {
    const row = this.store.getMessageRow(messageId);
    if (!row) throw new HttpError(404, "Message not found");
    this.update(messageId, { status: "understanding", error: null });
    const settings = this.store.getSettings();
    const contact = row.contactId ? this.store.getContact(row.contactId) : null;
    const source = requireLanguage(row.sourceLang);
    const target = requireLanguage(row.targetLang);
    const owner = requireLanguage(settings.ownerLang);

    let audio: StructuredRequest["audio"];
    if (row.audioMediaId) {
      const file = this.media.resolve(row.audioMediaId);
      if (!file) throw new HttpError(410, "The source audio is no longer stored (retention), so it cannot be analyzed again.");
      audio = { data: await fs.readFile(file.path), mimeType: "audio/mp4" };
    }
    if (!audio && !row.inputText?.trim()) throw new HttpError(400, "Nothing to understand: no audio and no text.");

    const history = contact ? this.store.recentWithContact(contact.id, messageId, HISTORY_SIZE) : [];
    const p = understandPrompt({
      direction: row.direction as Message["direction"],
      settings,
      source,
      owner,
      target,
      contact,
      history,
      text: row.inputText,
      hasAudio: Boolean(audio),
    });
    const intent = await this.generateValidated(Intent, {
      ...p,
      audio,
      schema: SCHEMAS.intent,
      smart: opts.smart,
      label: "understand",
    });
    if (source.code === owner.code) intent.tokens = [];
    this.update(messageId, { intent, intentEdited: false, status: "ready", error: null });
  }

  private async autoRender(messageId: string) {
    const row = this.store.getMessageRow(messageId);
    if (!row || row.status !== "ready") return;
    const auto = this.store.autoRenderOf(row);
    if (!auto) return;
    this.store.updateMessage(messageId, { autoRender: null });
    if (row.direction !== "reply" || this.store.getSettings().confirmIntentFirst) return;
    try {
      await this.render(messageId, { targetLang: row.targetLang, tone: deriveTone(auto.tone), register: auto.register, wantAudio: auto.wantAudio, smart: false });
    } catch (err) {
      this.update(messageId, { error: `Automatic render failed: ${userMessage(err)}` });
    }
  }

  // ---------- user actions ----------

  reunderstand(messageId: string, smart: boolean) {
    const row = this.store.getMessageRow(messageId);
    if (!row) throw new HttpError(404, "Message not found");
    if (this.jobs.isBusy(messageId)) throw new HttpError(409, "This message is still being processed.");
    if (row.audioMediaId && !this.media.resolve(row.audioMediaId)) {
      throw new HttpError(410, "The source audio is no longer stored (retention), so it cannot be analyzed again.");
    }
    if (!row.audioMediaId && !row.inputText && !row.pendingUpload) {
      throw new HttpError(410, "The original upload is gone (the server restarted before it was processed). Please upload it again.");
    }
    this.update(messageId, { status: "queued", error: null });
    this.enqueue(messageId, { smart });
  }

  patchIntent(messageId: string, patch: IntentPatch) {
    const msg = this.store.getMessage(messageId);
    if (!msg) throw new HttpError(404, "Message not found");
    if (!msg.intent) throw new HttpError(409, "The intent is not ready yet.");
    const merged = Intent.parse({ ...msg.intent, ...patch });
    this.update(messageId, { intent: merged, intentEdited: true });
  }

  // ---------- stage 2/3: render ----------

  async render(messageId: string, req: RenderRequest): Promise<Render> {
    const msg = this.store.getMessage(messageId);
    if (!msg) throw new HttpError(404, "Message not found");
    if (!msg.intent) throw new HttpError(409, "The intent is not ready yet.");
    const intent = msg.intent;
    const settings = this.store.getSettings();
    const contact: Contact | null = msg.contactId ? this.store.getContact(msg.contactId) : null;
    const target = requireLanguage(req.targetLang);
    const owner = requireLanguage(settings.ownerLang);
    const register = deriveRegister(req.register, contact, settings);
    const wantAudio = deriveWantAudio(req.wantAudio, contact, settings);
    const toneAuto = req.tone === "auto";
    const tone: ToneId = req.tone === "auto" ? (intent.suggestedTone ?? DEFAULT_TONE) : req.tone;
    // Replies speak as the owner; re-rendering someone else's message keeps their voice.
    const speakerGender: SpeakerGender = msg.direction === "reply" ? settings.ownerGender : intent.speakerGender;
    const history = contact ? this.store.recentWithContact(contact.id, messageId, HISTORY_SIZE) : [];

    const draft = await this.generateValidated(RenderDraft, {
      ...renderPrompt({ intent, settings, owner, target, contact, history, tone, register, speakerGender }),
      schema: SCHEMAS.render,
      smart: req.smart,
      label: "render",
    });
    const textForSpeech = prepareSpeechText(target, draft.textForSpeech || draft.text) || draft.text;

    const checkP = this.backTranslateAndCheck({ intent, text: draft.text, tone, register, owner, target, recipientName: msg.direction === "reply" ? contact?.name : undefined });
    const audioP = wantAudio
      ? this.speak(messageId, { text: textForSpeech, style: ttsStyleFor(tone, register), voice: settings.voice, lang: target.code })
      : Promise.resolve({ audioMediaId: null, videoCardMediaId: null });
    const [check, audio] = await Promise.all([checkP, audioP]);

    const render: Render = {
      id: newId(),
      messageId,
      targetLang: target.code,
      tone,
      ...(toneAuto ? { toneAuto: true } : {}),
      register,
      text: draft.text.trim(),
      textForSpeech,
      ...(target.needsRomanization && draft.romanization.trim() ? { romanization: draft.romanization.trim() } : {}),
      backTranslation: check.backTranslation,
      driftNotes: check.driftNotes,
      choices: draft.choices,
      alternates: draft.alternates,
      audioMediaId: audio.audioMediaId,
      videoCardMediaId: audio.videoCardMediaId,
      ...("audioError" in audio && audio.audioError ? { audioError: audio.audioError } : {}),
      createdAt: nowIso(),
    };
    this.store.insertRender(render);
    this.jobs.changed(messageId);
    return render;
  }

  private async backTranslateAndCheck(a: {
    intent: Intent;
    text: string;
    tone: ToneId;
    register: ReturnType<typeof deriveRegister>;
    owner: ReturnType<typeof requireLanguage>;
    target: ReturnType<typeof requireLanguage>;
    recipientName?: string;
  }): Promise<{ backTranslation: string; driftNotes: string[] }> {
    if (a.owner.code === a.target.code) return { backTranslation: a.text, driftNotes: [] };
    let backTranslation: string;
    try {
      // This call sees ONLY the rendered text — no intent, no original.
      ({ backTranslation } = await this.generateValidated(BackTranslation, {
        ...backTranslationPrompt({ text: a.text, from: a.target, to: a.owner, recipientName: a.recipientName }),
        schema: SCHEMAS.backTranslation,
        effort: "low",
        label: "back-translation",
      }));
    } catch (err) {
      return { backTranslation: "", driftNotes: [`Back-translation unavailable: ${userMessage(err)}`] };
    }
    try {
      const { driftNotes } = await this.generateValidated(DriftCheck, {
        ...driftPrompt({ ...a, backTranslation }),
        schema: SCHEMAS.drift,
        effort: "low",
        label: "drift-check",
      });
      return { backTranslation, driftNotes };
    } catch (err) {
      return { backTranslation, driftNotes: [`Drift check unavailable: ${userMessage(err)}`] };
    }
  }

  /** TTS -> .m4a + MP4 audio card. Never throws: failures become `audioError`. */
  private async speak(
    messageId: string,
    req: { text: string; style: string; voice: string; lang: string },
  ): Promise<{ audioMediaId: string | null; videoCardMediaId: string | null; audioError?: string }> {
    if (req.text.length > MAX_TTS_CHARS) {
      return { audioMediaId: null, videoCardMediaId: null, audioError: "Text is too long for speech generation." };
    }
    const wavPath = this.media.tmpPath(".wav");
    try {
      const { wav } = await this.providers.speech.synthesize(req);
      await fs.writeFile(wavPath, wav);
      const m4a = this.media.allocate(".m4a");
      await wavToM4a(wavPath, m4a.abs);
      this.media.register(m4a, "render_audio", messageId);
      const card = this.media.allocate(".mp4");
      try {
        await audioCard(m4a.abs, card.abs, this.media.tmpDir);
        this.media.register(card, "render_card", messageId);
        return { audioMediaId: m4a.id, videoCardMediaId: card.id };
      } catch (err) {
        await fs.rm(card.abs, { force: true });
        return { audioMediaId: m4a.id, videoCardMediaId: null, audioError: `Video card failed: ${userMessage(err)}` };
      }
    } catch (err) {
      console.warn(`[speech] ${messageId}: ${(err as Error).message}`);
      return { audioMediaId: null, videoCardMediaId: null, audioError: `Speech generation failed: ${userMessage(err)}` };
    } finally {
      await fs.rm(wavPath, { force: true });
    }
  }

  /** Short audition clip for a voice in a language; generated once and cached on disk. Returns the file path. */
  async voiceSample(voice: string, langCode: string): Promise<string> {
    const lang = requireLanguage(langCode);
    const dir = path.join(path.dirname(this.media.mediaDir), "voice-samples");
    const file = path.join(dir, `${voice}-${lang.code}.m4a`);
    if (await fs.stat(file).then((s) => s.size > 0, () => false)) return file;
    const key = `${voice}-${lang.code}`;
    let pending = this.sampleJobs.get(key);
    if (!pending) {
      pending = (async () => {
        const wavPath = this.media.tmpPath(".wav");
        const partial = `${file}.${process.pid}.tmp.m4a`;
        try {
          await fs.mkdir(dir, { recursive: true });
          const { wav } = await this.providers.speech.synthesize({
            text: lang.voiceSampleText,
            style: "natural, relaxed, conversational",
            voice,
            lang: lang.code,
          });
          await fs.writeFile(wavPath, wav);
          await wavToM4a(wavPath, partial);
          await fs.rename(partial, file);
          return file;
        } finally {
          await fs.rm(wavPath, { force: true });
          await fs.rm(partial, { force: true });
          this.sampleJobs.delete(key);
        }
      })();
      this.sampleJobs.set(key, pending);
    }
    return pending;
  }
  private readonly sampleJobs = new Map<string, Promise<string>>();

  // ---------- helpers ----------

  /** Structured call validated with zod; one retry with the validation errors on invalid output. */
  async generateValidated<T extends z.ZodType>(schema: T, req: StructuredRequest): Promise<z.infer<T>> {
    let lastProblem = "";
    for (let attempt = 0; attempt < 2; attempt++) {
      const r = attempt === 0 ? req : { ...req, prompt: `${req.prompt}\n\nYour previous answer was rejected: ${lastProblem}. Return a single JSON object that matches the schema exactly.` };
      let raw: unknown;
      try {
        raw = await this.providers.reasoning.generateJson(r);
      } catch (err) {
        if (err instanceof ProviderError && /invalid JSON|no text/.test(err.message) && attempt === 0) {
          lastProblem = err.message;
          continue;
        }
        throw err;
      }
      const parsed = schema.safeParse(raw);
      if (parsed.success) return parsed.data;
      lastProblem = parsed.error.issues
        .slice(0, 5)
        .map((i) => `${i.path.join(".") || "(root)"}: ${i.message}`)
        .join("; ");
      console.warn(`[pipeline] ${req.label}: invalid output (${lastProblem})`);
    }
    throw new ProviderError(`The model returned an invalid ${req.label} result twice (${lastProblem}).`);
  }

  /** Called once at startup: anything that was mid-flight can never finish now. */
  recoverInterrupted() {
    for (const row of this.store.inFlightMessages()) {
      this.store.updateMessage(row.id, {
        status: "failed",
        error: "Interrupted: the server restarted while this message was being processed. Use re-understand to try again.",
        pendingUpload: null,
      });
    }
    for (const row of this.store.pendingAutoRenders()) {
      if (row.status === "ready") {
        this.store.updateMessage(row.id, { autoRender: null, error: "The automatic render was interrupted by a server restart. Render it again." });
      }
    }
  }
}

export function userMessage(err: unknown): string {
  if (err instanceof HttpError || err instanceof ProviderError || err instanceof MediaError) return err.message;
  return (err as Error)?.message || "Unexpected error";
}
