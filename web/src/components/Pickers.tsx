import { type Contact, Register, type ToneChoice, type TonePreset } from "@translate/shared";
import { useEffect, useRef } from "react";
import { REGISTER_HINT, REGISTER_LABEL } from "../lib/format";

/** Horizontally scrolling tone pills: emoji + label, single choice. */
const AUTO_TONE = { id: "auto" as const, label: "Auto", emoji: "✨", description: "Match the mood of what you wrote or said." };

export function ToneBar({ tones, value, onChange, disabled }: { tones: TonePreset[]; value: ToneChoice; onChange: (t: ToneChoice) => void; disabled?: boolean }) {
  const ref = useRef<HTMLDivElement>(null);
  // Keep the selected tone visible in the horizontally scrolling row (only scrolls the row, never the page).
  useEffect(() => {
    const row = ref.current;
    const on = row?.querySelector<HTMLElement>(".is-on");
    if (!row || !on || row.scrollWidth <= row.clientWidth) return;
    const left = on.getBoundingClientRect().left - row.getBoundingClientRect().left + row.scrollLeft;
    if (left < row.scrollLeft || left + on.offsetWidth > row.scrollLeft + row.clientWidth) {
      row.scrollTo({ left: Math.max(0, left - 18), behavior: "smooth" });
    }
  }, [value]);
  return (
    <div className="pills" role="radiogroup" aria-label="Tone" ref={ref}>
      {[AUTO_TONE, ...tones].map((t) => (
        <button
          key={t.id}
          type="button"
          role="radio"
          aria-checked={value === t.id}
          className={`pill${value === t.id ? " is-on" : ""}`}
          onClick={() => onChange(t.id)}
          title={t.description}
          disabled={disabled}
        >
          <span className="pill-emoji" aria-hidden="true">
            {t.emoji}
          </span>
          {t.label}
        </button>
      ))}
    </div>
  );
}

/** Four-step formality control. */
export function RegisterPicker({ value, onChange, disabled }: { value: Register; onChange: (r: Register) => void; disabled?: boolean }) {
  return (
    <div className="segmented" role="radiogroup" aria-label="Formality">
      {Register.options.map((r) => (
        <button
          key={r}
          type="button"
          role="radio"
          aria-checked={value === r}
          className={value === r ? "is-on" : ""}
          onClick={() => onChange(r)}
          title={REGISTER_HINT[r]}
          disabled={disabled}
        >
          {REGISTER_LABEL[r]}
        </button>
      ))}
    </div>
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
