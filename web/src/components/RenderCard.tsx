import { type LanguageInfo, type Render, type TonePreset, mediaPath } from "@translate/shared";
import { useState } from "react";
import { REGISTER_LABEL, relativeTime } from "../lib/format";
import { shareFile } from "../lib/share";
import { usePreparedFile } from "../lib/usePreparedFile";
import { CopyButton } from "./CopyButton";
import { Icon } from "./Icon";

function ShareButton({ mediaId, kind, baseName, label }: { mediaId: string; kind: "audio" | "video"; baseName: string; label: string }) {
  const prepared = usePreparedFile(mediaId, kind, baseName);
  const [note, setNote] = useState<string | null>(null);
  const onClick = () => {
    setNote(null);
    // No await before this call: navigator.share needs the tap's user activation.
    void shareFile(prepared.file, mediaPath(mediaId, true)).then((r) => {
      if (r === "downloaded") setNote("Saved as a download");
    });
  };
  return (
    <>
      <button type="button" className="btn" onClick={onClick} aria-busy={prepared.status === "loading"} title={prepared.status === "loading" ? "Preparing…" : undefined}>
        <Icon name="share" />
        {label}
      </button>
      {note && (
        <span className="hint action-note" role="status">
          {note}
        </span>
      )}
    </>
  );
}

function DownloadLink({ mediaId, label }: { mediaId: string; label: string }) {
  return (
    <a className="btn btn-ghost" href={mediaPath(mediaId, true)} download aria-label={label}>
      <Icon name="download" />
      <span className="btn-text-wide">Download</span>
    </a>
  );
}

export function RenderCard({ render, tones, languages, latest }: { render: Render; tones: TonePreset[]; languages: LanguageInfo[]; latest: boolean }) {
  const tone = tones.find((t) => t.id === render.tone);
  const lang = languages.find((l) => l.code === render.targetLang);
  const baseName = `reply-${render.tone}-${render.id.slice(0, 6)}`;

  return (
    <article className={`card render${latest ? " is-latest" : ""}`} aria-label={`${tone?.label ?? render.tone} version`}>
      <header className="render-head">
        <span className="tag">
          {tone?.emoji && <span aria-hidden="true">{tone.emoji} </span>}
          {render.toneAuto ? "Auto · " : ""}
          {tone?.label ?? render.tone}
        </span>
        <span className="tag tag-quiet">{REGISTER_LABEL[render.register]}</span>
        <span className="hint render-time">{relativeTime(render.createdAt)}</span>
      </header>

      <p className="render-text selectable" lang={render.targetLang}>
        {render.text}
      </p>
      {render.romanization && <p className="romanization">{render.romanization}</p>}

      <div className="render-primary">
        <CopyButton text={render.text} label="Copy text" className="btn btn-primary" />
      </div>

      <section className="render-section">
        <h3 className="eyebrow">How it reads{lang ? ` (back from ${lang.name})` : ""}</h3>
        <p className="backtranslation">“{render.backTranslation}”</p>
      </section>

      {render.driftNotes.length > 0 && (
        <section className="warning-box" aria-label="Where the meaning drifts">
          <h3 className="warning-title">
            <Icon name="warning" /> Check this
          </h3>
          <ul>
            {render.driftNotes.map((n, i) => (
              <li key={i}>{n}</li>
            ))}
          </ul>
        </section>
      )}

      {(render.audioMediaId || render.videoCardMediaId || render.audioError) && (
        <section className="render-section">
          <h3 className="eyebrow">Voice</h3>
          {render.audioMediaId && <audio controls preload="metadata" src={mediaPath(render.audioMediaId)} className="player" />}
          {render.audioError && (
            <p className="inline-warning">
              <Icon name="warning" /> Audio couldn't be made: {render.audioError}
            </p>
          )}
          <div className="action-row">
            {render.audioMediaId && (
              <>
                <ShareButton mediaId={render.audioMediaId} kind="audio" baseName={baseName} label="Share audio" />
                <DownloadLink mediaId={render.audioMediaId} label="Download audio" />
              </>
            )}
          </div>
          {render.videoCardMediaId && (
            <div className="action-row">
              <ShareButton mediaId={render.videoCardMediaId} kind="video" baseName={`${baseName}-card`} label="Share video card" />
              <DownloadLink mediaId={render.videoCardMediaId} label="Download video card" />
            </div>
          )}
        </section>
      )}

      {render.alternates.length > 0 && (
        <section className="render-section">
          <h3 className="eyebrow">Other ways to say it</h3>
          <ul className="alternates">
            {render.alternates.map((a, i) => (
              <li key={i} className="alternate">
                <div className="alternate-body">
                  <span className="alternate-label">{a.label}</span>
                  <span className="alternate-text selectable" lang={render.targetLang}>
                    {a.text}
                  </span>
                </div>
                <CopyButton text={a.text} label="Copy" className="btn btn-small" ariaLabel={`Copy “${a.label}”`} />
              </li>
            ))}
          </ul>
        </section>
      )}

      {render.choices.length > 0 && (
        <details className="disclosure">
          <summary>Why it's worded this way</summary>
          <ul className="notes">
            {render.choices.map((c, i) => (
              <li key={i}>{c}</li>
            ))}
          </ul>
        </details>
      )}
    </article>
  );
}
