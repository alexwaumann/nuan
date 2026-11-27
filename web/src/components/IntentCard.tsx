import type { Intent, Message } from "@translate/shared";
import { useState } from "react";
import { REGISTER_LABEL } from "../lib/format";
import { CopyButton } from "./CopyButton";
import { Icon } from "./Icon";

export const LOW_CONFIDENCE = 0.6;

type ActType = Intent["speechActs"][number]["type"];

const ACT_LABEL: Record<ActType, string> = {
  inform: "Telling you",
  ask: "Asking",
  request: "Asking you to",
  invite: "Inviting",
  apologize: "Apologizing",
  thank: "Thanking",
  tease: "Teasing",
  complain: "Complaining",
  reassure: "Reassuring",
  refuse: "Declining",
  greet: "Greeting",
  express_feeling: "Sharing a feeling",
  other: "Other",
};

/** Labels addressed to the other person when the message is the owner's own. */
const ACT_LABEL_MINE: Partial<Record<ActType, string>> = { inform: "Telling them", request: "Asking them to" };

/** What a speech act does, in plain words, from the owner's point of view. */
export function actLabel(type: ActType, whose: "theirs" | "mine"): string {
  return (whose === "mine" && ACT_LABEL_MINE[type]) || ACT_LABEL[type];
}

const INTENSITY = ["", "a little", "clearly", "strongly"];

function List({ items, className = "notes" }: { items: string[]; className?: string }) {
  return (
    <ul className={className}>
      {items.map((t, i) => (
        <li key={i}>{t}</li>
      ))}
    </ul>
  );
}

function Tokens({ tokens, lang }: { tokens: Intent["tokens"]; lang: string }) {
  const [sel, setSel] = useState<number | null>(null);
  const t = sel !== null ? tokens[sel] : undefined;
  return (
    <div className="tokens-wrap">
      <div className="tokens" lang={lang}>
        {tokens.map((tok, i) => (
          <button
            key={i}
            type="button"
            className={`token${sel === i ? " is-on" : ""}`}
            aria-pressed={sel === i}
            aria-label={`${tok.surface}: ${tok.gloss}`}
            onClick={() => setSel(sel === i ? null : i)}
          >
            {tok.surface}
          </button>
        ))}
      </div>
      {t ? (
        <div className="token-detail" aria-live="polite">
          <span className="token-surface" lang={lang}>
            {t.surface}
          </span>
          <span className="token-roman">{t.romanization}</span>
          <span className="token-gloss">{t.gloss}</span>
        </div>
      ) : (
        <p className="hint">Tap a word to see how it's said and what it means.</p>
      )}
    </div>
  );
}

/** The meaning of a message. "theirs" for Understand, "mine" for a Reply's extracted intent. */
export function IntentCard({
  message,
  intent,
  whose,
  onEdit,
  onReread,
  rereading,
}: {
  message: Message;
  intent: Intent;
  whose: "theirs" | "mine";
  onEdit: () => void;
  onReread: () => void;
  rereading: boolean;
}) {
  const low = intent.confidence < LOW_CONFIDENCE;
  const pct = Math.round(intent.confidence * 100);
  const showTranscript = intent.transcript && !(message.inputKind === "text" && whose === "mine");

  return (
    <section className="card intent" aria-label={whose === "theirs" ? "What they meant" : "What you mean"}>
      <div className="intent-top">
        <h2 className="eyebrow">{whose === "theirs" ? "What they mean" : "What you mean"}</h2>
        <span className={`confidence${low ? " is-low" : ""}`} title="How sure the reading is">
          {low && <Icon name="warning" size={16} />}
          {pct}% sure
        </span>
      </div>
      <p className="gist">{intent.gist}</p>
      {low && (
        <p className="inline-warning">
          {intent.ambiguities.length > 0
            ? "This reading is uncertain. Check “Could also mean” below, or re-read with the stronger model."
            : "This reading is uncertain. Re-read with the stronger model to double-check."}
        </p>
      )}
      {message.intentEdited && <p className="hint">Edited by you.</p>}

      <div className="feeling">
        <span className="feeling-label">
          <span className="intensity" aria-label={`Intensity ${intent.emotion.intensity} of 3`}>
            {[1, 2, 3].map((n) => (
              <span key={n} className={n <= intent.emotion.intensity ? "on" : ""} />
            ))}
          </span>
          <strong>{intent.emotion.primary}</strong>
          <span className="muted"> · {INTENSITY[intent.emotion.intensity] ?? ""}</span>
        </span>
        {intent.emotion.evidence && <p className="evidence">{intent.emotion.evidence}</p>}
      </div>

      <div className="chips" aria-label="Tone of voice">
        <span className="chip chip-cap">{REGISTER_LABEL[intent.stance.register]}</span>
        <span className="chip chip-cap">{intent.stance.directness}</span>
        <span className={`chip chip-cap${intent.stance.sincerity === "sarcastic" || intent.stance.sincerity === "unclear" ? " chip-warn" : ""}`}>{intent.stance.sincerity}</span>
        {intent.speakerGender !== "neutral" && whose === "theirs" && <span className="chip chip-quiet chip-cap">{intent.speakerGender} speaker</span>}
      </div>

      {intent.speechActs.length > 0 && (
        <div className="intent-section">
          <h3 className="eyebrow">{whose === "theirs" ? "They are" : "You are"}</h3>
          <ul className="acts">
            {intent.speechActs.map((a, i) => (
              <li key={i}>
                <span className="act-type">{actLabel(a.type, whose)}</span>
                <span>{a.content}</span>
                {a.needsReply && whose === "theirs" && <span className="tag tag-accent">needs a reply</span>}
              </li>
            ))}
          </ul>
        </div>
      )}

      {intent.implied.length > 0 && (
        <div className="intent-section">
          <h3 className="eyebrow">Between the lines</h3>
          <List items={intent.implied} />
        </div>
      )}

      {intent.culturalNotes.length > 0 && (
        <div className="intent-section">
          <h3 className="eyebrow">Worth knowing</h3>
          <List items={intent.culturalNotes} className="notes notes-culture" />
        </div>
      )}

      {intent.mustPreserve.length > 0 && whose === "mine" && (
        <div className="intent-section">
          <h3 className="eyebrow">Must keep</h3>
          <div className="chips">
            {intent.mustPreserve.map((p, i) => (
              <span key={i} className="chip">
                {p}
              </span>
            ))}
          </div>
        </div>
      )}

      {intent.ambiguities.length > 0 && (
        <div className="intent-section">
          <h3 className="eyebrow">Could also mean</h3>
          <ul className="ambiguities">
            {intent.ambiguities.map((a, i) => (
              <li key={i}>
                <span className="amb-span" lang={intent.sourceLang}>
                  “{a.span}”
                </span>
                <ol>
                  {a.readings.map((r, j) => (
                    <li key={j} className={j === a.chosen ? "is-chosen" : ""}>
                      {r}
                      {j === a.chosen && <span className="tag tag-quiet">used</span>}
                    </li>
                  ))}
                </ol>
              </li>
            ))}
          </ul>
        </div>
      )}

      {intent.audioQualityNotes && <p className="hint">Audio: {intent.audioQualityNotes}</p>}

      {showTranscript && (
        <div className="intent-section">
          <div className="section-head">
            <h3 className="eyebrow">{whose === "theirs" ? "What they said" : "What you said"}</h3>
            <CopyButton text={intent.transcript} label="Copy" className="btn btn-small btn-ghost" ariaLabel="Copy transcript" />
          </div>
          <p className="transcript selectable" lang={intent.sourceLang}>
            {intent.transcript}
          </p>
        </div>
      )}

      {intent.tokens.length > 0 && (
        <div className="intent-section">
          <h3 className="eyebrow">Word by word</h3>
          <Tokens tokens={intent.tokens} lang={intent.sourceLang} />
        </div>
      )}

      {intent.literalTranslation && (
        <details className="disclosure">
          <summary>Literal translation</summary>
          <p className="literal">{intent.literalTranslation}</p>
          <p className="hint">Word-for-word on purpose, to compare with the meaning above.</p>
        </details>
      )}

      <div className="action-row intent-actions">
        <button type="button" className="btn btn-ghost" onClick={onEdit}>
          <Icon name="edit" />
          Edit
        </button>
        <button type="button" className="btn btn-ghost" onClick={onReread} disabled={rereading}>
          <Icon name="sparkle" />
          {rereading ? "Re-reading…" : "Re-read with stronger model"}
        </button>
      </div>
    </section>
  );
}
