import { type Intent, type IntentPatch, Register, SpeechAct } from "@translate/shared";
import { useState } from "react";
import { REGISTER_LABEL } from "../lib/format";
import { buildIntentPatch, draftFromIntent, type IntentDraft } from "../lib/intentPatch";
import { ErrorBox } from "./ErrorBox";
import { Icon } from "./Icon";

function StringList({ label, items, onChange, placeholder }: { label: string; items: string[]; onChange: (xs: string[]) => void; placeholder: string }) {
  return (
    <fieldset className="field">
      <legend className="label">{label}</legend>
      {items.map((v, i) => (
        <div key={i} className="list-row">
          <input className="input" value={v} placeholder={placeholder} aria-label={`${label} ${i + 1}`} onChange={(e) => onChange(items.map((x, j) => (j === i ? e.target.value : x)))} />
          <button type="button" className="icon-btn" aria-label={`Remove ${label.toLowerCase()} ${i + 1}`} onClick={() => onChange(items.filter((_, j) => j !== i))}>
            <Icon name="close" />
          </button>
        </div>
      ))}
      <button type="button" className="btn btn-small btn-ghost" onClick={() => onChange([...items, ""])}>
        <Icon name="plus" /> Add
      </button>
    </fieldset>
  );
}

export function IntentEditor({
  intent,
  whose,
  onCancel,
  onSave,
}: {
  intent: Intent;
  whose: "theirs" | "mine";
  onCancel: () => void;
  onSave: (patch: IntentPatch) => Promise<boolean>;
}) {
  const [d, setD] = useState<IntentDraft>(() => draftFromIntent(intent));
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const set = <K extends keyof IntentDraft>(k: K, v: IntentDraft[K]) => setD((p) => ({ ...p, [k]: v }));

  const save = async () => {
    setError(null);
    let patch: IntentPatch | null;
    try {
      patch = buildIntentPatch(intent, d);
    } catch (err) {
      setError((err as Error).message);
      return;
    }
    if (!patch) {
      onCancel();
      return;
    }
    setSaving(true);
    const ok = await onSave(patch);
    setSaving(false);
    if (!ok) setError("Couldn't save. Your edits are still here — try again.");
  };

  return (
    <section className="card intent-editor" aria-label="Edit the meaning">
      <h2 className="eyebrow">{whose === "mine" ? "Edit what you mean" : "Correct the reading"}</h2>

      <div className="field">
        <label className="label" htmlFor="gist">
          Gist
        </label>
        <textarea id="gist" className="textarea" rows={3} value={d.gist} onChange={(e) => set("gist", e.target.value)} />
      </div>

      <StringList label="Must keep" items={d.mustPreserve} onChange={(v) => set("mustPreserve", v)} placeholder="A name, time, amount, promise…" />

      <fieldset className="field">
        <legend className="label">Emotion</legend>
        <div className="row-2">
          <input className="input" aria-label="Main emotion" value={d.emotion.primary} onChange={(e) => set("emotion", { ...d.emotion, primary: e.target.value })} />
          <div className="segmented segmented-small" role="radiogroup" aria-label="Intensity">
            {[1, 2, 3].map((n) => (
              <button key={n} type="button" role="radio" aria-checked={d.emotion.intensity === n} className={d.emotion.intensity === n ? "is-on" : ""} onClick={() => set("emotion", { ...d.emotion, intensity: n })}>
                {"●".repeat(n)}
              </button>
            ))}
          </div>
        </div>
        <input className="input" aria-label="Why (evidence)" placeholder="Why — what shows it" value={d.emotion.evidence} onChange={(e) => set("emotion", { ...d.emotion, evidence: e.target.value })} />
      </fieldset>

      <fieldset className="field">
        <legend className="label">Stance</legend>
        <div className="row-3">
          <select className="select" aria-label="Register" value={d.stance.register} onChange={(e) => set("stance", { ...d.stance, register: e.target.value as Register })}>
            {Register.options.map((r) => (
              <option key={r} value={r}>
                {REGISTER_LABEL[r]}
              </option>
            ))}
          </select>
          <select className="select" aria-label="Directness" value={d.stance.directness} onChange={(e) => set("stance", { ...d.stance, directness: e.target.value as IntentDraft["stance"]["directness"] })}>
            <option value="direct">Direct</option>
            <option value="softened">Softened</option>
            <option value="indirect">Indirect</option>
          </select>
          <select className="select" aria-label="Sincerity" value={d.stance.sincerity} onChange={(e) => set("stance", { ...d.stance, sincerity: e.target.value as IntentDraft["stance"]["sincerity"] })}>
            <option value="literal">Literal</option>
            <option value="playful">Playful</option>
            <option value="sarcastic">Sarcastic</option>
            <option value="unclear">Unclear</option>
          </select>
        </div>
      </fieldset>

      <fieldset className="field">
        <legend className="label">Speech acts</legend>
        {d.speechActs.map((a, i) => (
          <div key={i} className="act-edit">
            <div className="list-row">
              <select
                className="select"
                aria-label={`Act ${i + 1} type`}
                value={a.type}
                onChange={(e) => set("speechActs", d.speechActs.map((x, j) => (j === i ? { ...x, type: e.target.value as SpeechAct["type"] } : x)))}
              >
                {SpeechAct.shape.type.options.map((t) => (
                  <option key={t} value={t}>
                    {t.replace("_", " ")}
                  </option>
                ))}
              </select>
              <button type="button" className="icon-btn" aria-label={`Remove act ${i + 1}`} onClick={() => set("speechActs", d.speechActs.filter((_, j) => j !== i))}>
                <Icon name="close" />
              </button>
            </div>
            <input
              className="input"
              aria-label={`Act ${i + 1} content`}
              value={a.content}
              onChange={(e) => set("speechActs", d.speechActs.map((x, j) => (j === i ? { ...x, content: e.target.value } : x)))}
            />
            <label className="check">
              <input type="checkbox" checked={a.needsReply} onChange={(e) => set("speechActs", d.speechActs.map((x, j) => (j === i ? { ...x, needsReply: e.target.checked } : x)))} />
              Needs a reply
            </label>
          </div>
        ))}
        <button type="button" className="btn btn-small btn-ghost" onClick={() => set("speechActs", [...d.speechActs, { type: "inform", content: "", needsReply: false }])}>
          <Icon name="plus" /> Add
        </button>
      </fieldset>

      <StringList label="Implied" items={d.implied} onChange={(v) => set("implied", v)} placeholder="Something meant but not said" />

      {error && <ErrorBox error={error} />}
      <div className="action-row form-actions">
        <button type="button" className="btn btn-ghost" onClick={onCancel} disabled={saving}>
          Cancel
        </button>
        <button type="button" className="btn btn-primary" onClick={save} disabled={saving}>
          {saving ? "Saving…" : "Save"}
        </button>
      </div>
    </section>
  );
}
