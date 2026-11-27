import { type IntentPatch, type Message, type Register, type ToneChoice, mediaPath } from "@translate/shared";
import { useEffect, useMemo, useRef, useState } from "react";
import { ErrorBox } from "../components/ErrorBox";
import { Icon } from "../components/Icon";
import { IntentCard } from "../components/IntentCard";
import { IntentEditor } from "../components/IntentEditor";
import { RegisterSelect, Toggle, ToneSelect } from "../components/Pickers";
import { RenderCard } from "../components/RenderCard";
import { api, errorText } from "../lib/api";
import { useConfig } from "../lib/config";
import { fullTime, languageName, relativeTime } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { type Stage, stagesFor } from "../lib/progress";
import { replyDefaults } from "../lib/replyDefaults";
import { Link, navigate } from "../lib/router";
import { useMessage } from "../lib/useMessage";

function StageList({ stages }: { stages: Stage[] }) {
  return (
    <ol className="stages" aria-label="Progress">
      {stages.map((s) => (
        <li key={s.key} className={`stage is-${s.state}`} aria-current={s.state === "active" ? "step" : undefined}>
          <span className="stage-dot" aria-hidden="true">
            {s.state === "done" ? <Icon name="check" size={14} /> : s.state === "failed" ? <Icon name="close" size={14} /> : null}
          </span>
          <span>{s.label}</span>
          {s.state === "active" && <span className="visually-hidden"> (in progress)</span>}
        </li>
      ))}
    </ol>
  );
}

export function MessageView({ id }: { id: string }) {
  const { config } = useConfig();
  const { settings, tones, languages } = config;
  const msg = useMessage(id, settings.confirmIntentFirst);
  const contacts = useAsync(() => api.contacts(), []);
  const m = msg.message;
  const contact = contacts.data?.items.find((c) => c.id === m?.contactId) ?? null;

  const [editing, setEditing] = useState(false);
  const [rereading, setRereading] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [intentChanged, setIntentChanged] = useState(false);

  // Render controls: tone starts on "auto"; formality and the voice version from the person, else settings.
  const sortedRenders = useMemo(() => (m ? [...m.renders].sort((a, b) => Date.parse(b.createdAt) - Date.parse(a.createdAt)) : []), [m]);
  const latest = sortedRenders[0];
  const initial = replyDefaults(null, settings);
  const [tone, setTone] = useState<ToneChoice>(initial.tone);
  const [register, setRegister] = useState<Register>(initial.register);
  const [smart, setSmart] = useState(false);
  const [wantAudio, setWantAudio] = useState(initial.wantAudio);
  const [rendering, setRendering] = useState(false);
  const [renderError, setRenderError] = useState<string | null>(null);
  const initialized = useRef(false);
  useEffect(() => {
    // Wait until the message's person (if any) is known, then apply their defaults once.
    if (initialized.current || !m || (m.contactId && !contacts.data)) return;
    const d = replyDefaults(contact, settings);
    setTone(d.tone);
    setRegister(d.register);
    setWantAudio(d.wantAudio);
    initialized.current = true;
  }, [m, contact, contacts.data, settings]);

  if (msg.loadError && !m) {
    return (
      <main className="page">
        <BackLink />
        <ErrorBox error={msg.loadError} onRetry={msg.retry} />
      </main>
    );
  }
  if (!m) {
    return (
      <main className="page">
        <BackLink />
        <div className="boot" aria-busy="true">
          <div className="spinner" aria-hidden="true" />
          <p className="muted">Opening message…</p>
        </div>
      </main>
    );
  }

  const isReply = m.direction === "reply";
  const working = m.status !== "ready" && m.status !== "failed";
  const readyError = m?.status === "ready" ? m.error : null;
  const renderPending = (msg.autoRenderPending && !readyError) || rendering;

  const saveIntent = async (patch: IntentPatch) => {
    try {
      const updated = await api.patchIntent(m.id, patch);
      msg.replace(updated);
      setEditing(false);
      if (isReply) setIntentChanged(true);
      return true;
    } catch (err) {
      setActionError(errorText(err));
      return false;
    }
  };

  const reread = async (smartModel: boolean) => {
    setRereading(true);
    setActionError(null);
    try {
      msg.replace(await api.reunderstand(m.id, smartModel));
      if (isReply) setIntentChanged(true);
    } catch (err) {
      setActionError(errorText(err));
    } finally {
      setRereading(false);
    }
  };

  const requestRender = async () => {
    setRendering(true);
    setRenderError(null);
    try {
      const r = await api.render(m.id, { targetLang: m.targetLang, tone, register, wantAudio, smart });
      const next: Message = { ...m, renders: [r, ...m.renders.filter((x) => x.id !== r.id)] };
      msg.replace(next);
      setIntentChanged(false);
      window.scrollTo({ top: 0, behavior: "smooth" });
    } catch (err) {
      setRenderError(errorText(err));
    } finally {
      setRendering(false);
    }
  };

  const intentSection =
    m.intent &&
    (editing ? (
      <IntentEditor intent={m.intent} whose={isReply ? "mine" : "theirs"} onCancel={() => setEditing(false)} onSave={saveIntent} />
    ) : (
      <IntentCard message={m} intent={m.intent} whose={isReply ? "mine" : "theirs"} onEdit={() => setEditing(true)} onReread={() => reread(true)} rereading={rereading} />
    ));

  const renderControls = isReply && m.intent && (
      <section className="card render-controls" aria-label="Make a version">
        <h2 className="eyebrow">{latest ? "Try another version" : "Write the reply"}</h2>
        {intentChanged && latest && <p className="inline-note">You changed the meaning — regenerate to update the wording.</p>}
        <div className="row-pair">
          <div className="field">
            <label className="label" htmlFor="rc-tone">
              Tone
            </label>
            <ToneSelect id="rc-tone" tones={tones} value={tone} onChange={setTone} disabled={rendering} />
          </div>
          <div className="field">
            <label className="label" htmlFor="rc-register">
              Formality
            </label>
            <RegisterSelect id="rc-register" value={register} onChange={setRegister} disabled={rendering} />
          </div>
        </div>
        <div className="toggles">
          <Toggle checked={wantAudio} onChange={setWantAudio} label="Generate audio" disabled={rendering} />
          <Toggle checked={smart} onChange={setSmart} label="Stronger model" hint="Slower, more careful" disabled={rendering} />
        </div>
        {renderError && <ErrorBox error={renderError} onRetry={requestRender} />}
        <button type="button" className="btn btn-primary btn-block" onClick={requestRender} disabled={rendering}>
          {rendering ? (
            <>
              <span className="spinner spinner-small" aria-hidden="true" /> Writing… (a few seconds)
            </>
          ) : (
            <>
              <Icon name="refresh" /> {latest ? "Regenerate" : `Write it in ${languageName(m.targetLang, languages)}`}
            </>
          )}
        </button>
      </section>
  );

  // Hidden while correcting the reading, so it does not compete with Save.
  const showReplyDock = !isReply && Boolean(m.intent) && !editing;
  const replyHref = `/?direction=reply${m.contactId ? `&contactId=${encodeURIComponent(m.contactId)}` : ""}&replyTo=${encodeURIComponent(m.id)}`;
  const who = contact?.name ?? (isReply ? "Your reply" : "Their message");

  return (
    <main className={`page message${showReplyDock ? " has-dock" : ""}`}>
      <BackLink />
      <header className="message-head">
        <span className="eyebrow">{isReply ? `Reply · ${languageName(m.sourceLang, languages)} → ${languageName(m.targetLang, languages)}` : `From ${languageName(m.sourceLang, languages)}`}</span>
        <h1 className="message-title">{contact ? `${isReply ? "To" : "From"} ${contact.name}` : who}</h1>
        <time className="hint" dateTime={m.createdAt} title={fullTime(m.createdAt)}>
          {relativeTime(m.createdAt)}
        </time>
      </header>

      {(working || m.status === "failed" || (isReply && renderPending && !latest)) && (
        <section className="card progress-card" aria-live="polite">
          <StageList stages={stagesFor(m, renderPending)} />
          {working && <p className="hint">{m.inputKind === "video" ? "Long screen recordings take a little longer." : "This usually takes a few seconds."}</p>}
          {msg.mode === "polling" && working && <p className="hint">Checking for updates…</p>}
        </section>
      )}

      {m.status === "failed" && (
        <ErrorBox error={m.error ?? "Something went wrong while processing this message."} onRetry={() => reread(false)} retryLabel={rereading ? "Retrying…" : "Try again"} busy={rereading} />
      )}
      {readyError && <ErrorBox error={readyError} />}
      {msg.watchError && <ErrorBox error={msg.watchError} onRetry={msg.retry} retryLabel="Reconnect" />}
      {actionError && <ErrorBox error={actionError} />}

      {m.inputText && !m.intent && (
        <section className="card source">
          <h2 className="eyebrow">{isReply ? "What you wrote" : "Their message"}</h2>
          <p className="transcript selectable" lang={m.sourceLang}>
            {m.inputText}
          </p>
        </section>
      )}

      {isReply && latest && <RenderCard key={latest.id} render={latest} tones={tones} languages={languages} latest />}

      {/* Once a version exists, trying another one is the likely next step, so it sits right under it. */}
      {latest && renderControls}
      {intentSection}
      {!latest && renderControls}

      {m.audioMediaId && (
        <section className="card source">
          <h2 className="eyebrow">{isReply ? "Your recording" : "Original voice message"}</h2>
          <audio controls preload="metadata" src={mediaPath(m.audioMediaId)} className="player" />
          <a className="btn btn-ghost btn-small" href={mediaPath(m.audioMediaId, true)} download>
            <Icon name="download" /> Download
          </a>
        </section>
      )}
      {(isReply ? sortedRenders.slice(1) : sortedRenders).length > 0 && (
        <section className="renders" aria-label={isReply ? "Earlier versions" : "Versions"}>
          <h2 className="eyebrow renders-title">{isReply ? "Earlier versions" : "Versions, newest first"}</h2>
          {(isReply ? sortedRenders.slice(1) : sortedRenders).map((r, i) => (
            <RenderCard key={r.id} render={r} tones={tones} languages={languages} latest={!isReply && i === 0} />
          ))}
        </section>
      )}

      {showReplyDock && (
        <div className="action-dock">
          <button type="button" className="btn btn-primary btn-block" onClick={() => navigate(replyHref)}>
            <Icon name="reply" /> Reply to this
          </button>
        </div>
      )}
    </main>
  );
}

function BackLink() {
  return (
    <Link to="/history" className="back-link">
      <Icon name="back" size={18} /> History
    </Link>
  );
}
