import { type CreateMessageBody, type Direction, type Register, type ToneChoice, messagePath } from "@translate/shared";
import { type DragEvent, useEffect, useLayoutEffect, useRef, useState } from "react";
import { ErrorBox } from "../components/ErrorBox";
import { Icon } from "../components/Icon";
import { ContactSelect, RegisterSelect, Toggle, ToneSelect } from "../components/Pickers";
import { Recorder } from "../components/Recorder";
import { api, errorText, type UploadProgress, uploadMessage } from "../lib/api";
import { useConfig } from "../lib/config";
import { languageName, messageSummary, registerHint } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { classifyFile, formatBytes, formatDuration } from "../lib/media";
import { replyDefaults } from "../lib/replyDefaults";
import { navigate } from "../lib/router";

type Attachment = { file: File; source: "picked" | "recorded"; seconds?: number; url: string };

export function Compose({ query }: { query: URLSearchParams }) {
  const { config } = useConfig();
  const { settings, tones, languages } = config;
  const contacts = useAsync(() => api.contacts(), []);
  const contactList = contacts.data?.items ?? [];

  const replyTo = query.get("replyTo");
  const [direction, setDirection] = useState<Direction>(query.get("direction") === "reply" ? "reply" : "understand");
  const [contactId, setContactIdRaw] = useState<string | null>(query.get("contactId"));
  // Once the person is set by hand (or by the URL), the "last used person" default must not override it.
  const contactChosen = useRef(query.has("contactId"));
  const setContactId = (id: string | null) => {
    contactChosen.current = true;
    setContactIdRaw(id);
  };
  const contact = contactList.find((c) => c.id === contactId) ?? null;

  const [text, setText] = useState("");
  const [attachment, setAttachment] = useState<Attachment | null>(null);
  const initial = replyDefaults(null, settings);
  // Tone is per message: it starts on "auto" and picking a person does not change it.
  const [tone, setTone] = useState<ToneChoice>(initial.tone);
  const [register, setRegister] = useState<Register>(initial.register);
  const [wantAudio, setWantAudio] = useState(initial.wantAudio);
  const [dragging, setDragging] = useState(false);
  const [fileError, setFileError] = useState<string | null>(null);

  const [submitting, setSubmitting] = useState(false);
  const [progress, setProgress] = useState<UploadProgress | null>(null);
  const [submitError, setSubmitError] = useState<string | null>(null);
  const abortRef = useRef<AbortController | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  const textRef = useRef<HTMLTextAreaElement>(null);

  // Reset when the URL changes (e.g. "Reply to this" from a message while already on compose).
  const qs = query.toString();
  const firstQs = useRef(qs);
  useEffect(() => {
    if (qs === firstQs.current) return;
    firstQs.current = qs;
    setDirection(query.get("direction") === "reply" ? "reply" : "understand");
    if (query.has("contactId")) setContactId(query.get("contactId"));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [qs]);

  // Default to the last used person: whoever the most recent message was with.
  useEffect(() => {
    if (contactChosen.current) return;
    let cancelled = false;
    api
      .listMessages({ limit: 1 })
      .then((r) => {
        const last = r.items[0]?.contactId ?? null;
        if (!cancelled && !contactChosen.current && last) setContactIdRaw(last);
      })
      .catch(() => {
        /* no default is fine */
      });
    return () => {
      cancelled = true;
    };
  }, []);

  // The person's defaults (else the settings) for formality and the voice version; still overridable per message.
  useEffect(() => {
    const d = replyDefaults(contact, settings);
    setRegister(d.register);
    setWantAudio(d.wantAudio);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [contact?.id, contact?.defaultRegister, contact?.defaultWantAudio, settings.defaultRegister, settings.defaultWantAudio]);

  // Grow the text box with its content; CSS caps the height, after which it scrolls.
  const hasAttachment = attachment !== null;
  useLayoutEffect(() => {
    const el = textRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${el.scrollHeight + (el.offsetHeight - el.clientHeight)}px`;
  }, [text, direction, hasAttachment]);

  useEffect(() => () => abortRef.current?.abort(), []);
  useEffect(() => () => (attachment ? URL.revokeObjectURL(attachment.url) : undefined), [attachment]);

  const original = useAsync(() => (replyTo ? api.message(replyTo) : Promise.resolve(null)), [replyTo]);

  const otherLang = contact?.lang ?? settings.otherLang;
  const sourceLang = direction === "understand" ? otherLang : settings.ownerLang;
  const targetLang = direction === "understand" ? settings.ownerLang : otherLang;

  const setFile = (file: File, source: Attachment["source"], seconds?: number) => {
    setFileError(null);
    const kind = classifyFile(file);
    if (kind === "unknown") {
      setFileError("That doesn't look like an audio or video file.");
      return;
    }
    setAttachment({ file, source, seconds, url: URL.createObjectURL(file) });
  };

  const onDrop = (e: DragEvent) => {
    e.preventDefault();
    setDragging(false);
    const f = e.dataTransfer.files[0];
    if (f) setFile(f, "picked");
  };

  const canSubmit = !submitting && (attachment !== null || text.trim().length > 0);

  const submit = async () => {
    if (!canSubmit) return;
    setSubmitting(true);
    setSubmitError(null);
    const body: CreateMessageBody = {
      direction,
      sourceLang,
      targetLang,
      ...(contactId ? { contactId } : {}),
      ...(direction === "reply" ? { tone, register, wantAudio } : {}),
    };
    try {
      let created;
      if (attachment) {
        const ctrl = new AbortController();
        abortRef.current = ctrl;
        created = await uploadMessage(body, attachment.file, setProgress, ctrl.signal);
      } else {
        created = await api.createTextMessage({ ...body, text: text.trim() });
      }
      navigate(messagePath(created.id));
    } catch (err) {
      setSubmitError(errorText(err));
      setSubmitting(false);
      setProgress(null);
    } finally {
      abortRef.current = null;
    }
  };

  const cancelUpload = () => abortRef.current?.abort();
  const isReply = direction === "reply";
  const kind = attachment ? classifyFile(attachment.file) : null;

  return (
    <main className="page compose" onDragOver={(e) => (e.preventDefault(), setDragging(true))} onDragLeave={() => setDragging(false)} onDrop={onDrop}>
      <div className="direction-switch" role="tablist" aria-label="What do you want to do?">
        <button type="button" role="tab" aria-selected={!isReply} className={!isReply ? "is-on" : ""} onClick={() => setDirection("understand")}>
          Understand
        </button>
        <button type="button" role="tab" aria-selected={isReply} className={isReply ? "is-on" : ""} onClick={() => setDirection("reply")}>
          Reply
        </button>
      </div>

      {isReply && replyTo && original.data && (
        <blockquote className="reply-quote">
          <span className="eyebrow">Replying to</span>
          <span className="clamp-2">{messageSummary(original.data)}</span>
        </blockquote>
      )}

      <section className="card compose-card">
        <div className="field">
          <label className="label" htmlFor="contact">
            {isReply ? "To" : "From"}
          </label>
          {contacts.status === "error" && !contacts.data ? (
            <ErrorBox error={contacts.error} onRetry={contacts.reload} />
          ) : (
            <ContactSelect id="contact" contacts={contactList} value={contactId} onChange={setContactId} emptyLabel={contacts.status === "loading" ? "Loading…" : "No one in particular"} />
          )}
          <p className="hint">
            {languageName(sourceLang, languages)} → {languageName(targetLang, languages)}
          </p>
        </div>

        {attachment ? (
          <div className="attachment">
            <div className="attachment-head">
              <Icon name={kind === "video" ? "video" : "audio"} />
              <div className="attachment-meta">
                <span className="attachment-name">{attachment.source === "recorded" ? "Your recording" : attachment.file.name}</span>
                <span className="hint">
                  {attachment.seconds !== undefined ? `${formatDuration(attachment.seconds)} · ` : ""}
                  {formatBytes(attachment.file.size)}
                </span>
              </div>
              <button type="button" className="icon-btn" onClick={() => setAttachment(null)} aria-label="Remove attachment" disabled={submitting}>
                <Icon name="close" />
              </button>
            </div>
            {kind === "audio" && <audio controls preload="metadata" src={attachment.url} className="player" />}
            {kind === "video" && <video controls playsInline preload="metadata" src={attachment.url} className="player-video" />}
          </div>
        ) : (
          <>
            <div className="field">
              <label className="label" htmlFor="text">
                {isReply ? "What do you want to say?" : "Their message"}
              </label>
              <textarea
                id="text"
                className={`textarea textarea-auto${isReply ? "" : " lang-other"}`}
                ref={textRef}
                rows={2}
                value={text}
                onChange={(e) => setText(e.target.value)}
                placeholder={isReply ? "Type it the way you'd say it in English…" : "Paste their text, or attach the voice message below"}
                lang={sourceLang}
              />
            </div>
            <div className="input-row">
              <button type="button" className="btn btn-input" onClick={() => fileInput.current?.click()}>
                <Icon name="file" />
                {isReply ? "Attach audio" : "Attach recording"}
              </button>
              <Recorder onRecorded={(f, s) => setFile(f, "recorded", s)} disabled={submitting} />
            </div>
            <input
              ref={fileInput}
              type="file"
              accept="audio/*,video/*"
              className="visually-hidden"
              tabIndex={-1}
              aria-hidden="true"
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) setFile(f, "picked");
                e.target.value = "";
              }}
            />
            {!isReply && <p className="hint">A screen recording of the chat playing the voice message works well. Or drop a file here.</p>}
            {fileError && (
              <p className="field-error" role="alert">
                {fileError}
              </p>
            )}
          </>
        )}

        {isReply && (
          <>
            <div className="row-pair">
              <div className="field">
                <label className="label" htmlFor="tone">
                  Tone
                </label>
                <ToneSelect id="tone" tones={tones} value={tone} onChange={setTone} />
              </div>
              <div className="field">
                <label className="label" htmlFor="register">
                  Formality
                </label>
                <RegisterSelect id="register" value={register} onChange={setRegister} />
                <p className="hint">{registerHint(register)}</p>
              </div>
            </div>
            <Toggle checked={wantAudio} onChange={setWantAudio} label="Make a voice version" hint="Audio and a video card for apps that can't attach audio" />
          </>
        )}
      </section>

      {dragging && <div className="drop-overlay">Drop the file to attach it</div>}

      <div className="action-dock">
        {submitError && <ErrorBox error={submitError} onRetry={submit} />}
        {progress && submitting ? (
          <div className="upload">
            <div className="upload-row">
              <span>
                {progress.phase === "processing"
                  ? "Uploaded — starting…"
                  : progress.fraction !== null
                    ? `Uploading ${Math.round(progress.fraction * 100)}%`
                    : "Uploading…"}
              </span>
              <span className="hint">
                {formatBytes(progress.loaded)} / {formatBytes(progress.total)}
              </span>
            </div>
            <div className="progress" role="progressbar" aria-label="Upload progress" aria-valuemin={0} aria-valuemax={100} aria-valuenow={Math.round((progress.fraction ?? 0) * 100)}>
              <div className="progress-bar" style={{ width: `${(progress.fraction ?? 0) * 100}%` }} />
            </div>
            {progress.phase === "uploading" && (
              <button type="button" className="btn btn-ghost btn-small" onClick={cancelUpload}>
                Cancel upload
              </button>
            )}
          </div>
        ) : (
          <button type="button" className="btn btn-primary btn-block" onClick={submit} disabled={!canSubmit}>
            {submitting ? "Sending…" : isReply ? `Write it in ${languageName(targetLang, languages)}` : "What did they mean?"}
          </button>
        )}
      </div>
    </main>
  );
}
