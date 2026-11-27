import { type Contact, Register, ToneChoice, type TonePreset } from "@translate/shared";
import { REGISTER_HINT, REGISTER_LABEL } from "../lib/format";

const AUTO_TONE = { id: "auto" as const, label: "Auto", emoji: "✨", description: "Match the mood of what you wrote or said." };

/** Tone dropdown: "Auto" first, then the presets, each with its emoji. */
export function ToneSelect({ tones, value, onChange, id, disabled }: { tones: TonePreset[]; value: ToneChoice; onChange: (t: ToneChoice) => void; id?: string; disabled?: boolean }) {
  return (
    <select id={id} className="select" value={value} onChange={(e) => onChange(ToneChoice.parse(e.target.value))} disabled={disabled}>
      {[AUTO_TONE, ...tones].map((t) => (
        <option key={t.id} value={t.id} title={t.description}>
          {t.emoji} {t.label}
        </option>
      ))}
    </select>
  );
}

/** Formality dropdown over the four registers. */
export function RegisterSelect({ value, onChange, id, disabled }: { value: Register; onChange: (r: Register) => void; id?: string; disabled?: boolean }) {
  return (
    <select id={id} className="select" value={value} onChange={(e) => onChange(Register.parse(e.target.value))} disabled={disabled}>
      {Register.options.map((r) => (
        <option key={r} value={r} title={REGISTER_HINT[r]}>
          {REGISTER_LABEL[r]}
        </option>
      ))}
    </select>
  );
}

export function ContactSelect({
  contacts,
  value,
  onChange,
  id,
  emptyLabel = "No one in particular",
}: {
  contacts: Contact[];
  value: string | null;
  onChange: (id: string | null) => void;
  id?: string;
  emptyLabel?: string;
}) {
  return (
    <select id={id} className="select" value={value ?? ""} onChange={(e) => onChange(e.target.value || null)}>
      <option value="">{emptyLabel}</option>
      {contacts.map((c) => (
        <option key={c.id} value={c.id}>
          {c.name}
        </option>
      ))}
    </select>
  );
}

export function Toggle({ checked, onChange, label, hint, disabled }: { checked: boolean; onChange: (v: boolean) => void; label: string; hint?: string; disabled?: boolean }) {
  return (
    <label className="toggle">
      <input type="checkbox" role="switch" checked={checked} onChange={(e) => onChange(e.target.checked)} disabled={disabled} />
      <span className="toggle-track" aria-hidden="true" />
      <span className="toggle-text">
        <span>{label}</span>
        {hint && <span className="toggle-hint">{hint}</span>}
      </span>
    </label>
  );
}
