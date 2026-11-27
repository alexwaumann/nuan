import { type ContactInput, SpeakerGender } from "@translate/shared";
import { useState } from "react";
import { ErrorBox } from "../components/ErrorBox";
import { Icon } from "../components/Icon";
import { RegisterSelect, Toggle } from "../components/Pickers";
import { api, errorText } from "../lib/api";
import { useConfig } from "../lib/config";
import { languageName, REGISTER_LABEL, registerHint } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { Link } from "../lib/router";

const AGE_LABEL: Record<ContactInput["relativeAge"], string> = { older: "Older than me", peer: "About my age", younger: "Younger than me", unknown: "Not sure" };
const GENDER_LABEL: Record<SpeakerGender, string> = { female: "Female", male: "Male", neutral: "Not specified" };

function ContactForm({ initial, onSave, onCancel, onDelete }: { initial: ContactInput; onSave: (c: ContactInput) => Promise<void>; onCancel: () => void; onDelete?: () => Promise<void> }) {
  const { config } = useConfig();
  const [c, setC] = useState<ContactInput>(initial);
  const [busy, setBusy] = useState<"save" | "delete" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const set = <K extends keyof ContactInput>(k: K, v: ContactInput[K]) => setC((p) => ({ ...p, [k]: v }));

  const run = async (kind: "save" | "delete", fn: () => Promise<void>) => {
    setBusy(kind);
    setError(null);
    try {
      await fn();
    } catch (err) {
      setError(errorText(err));
      setBusy(null);
    }
  };

  return (
    <form
      className="card contact-form"
      onSubmit={(e) => {
        e.preventDefault();
        if (!c.name.trim()) {
          setError("Give them a name.");
          return;
        }
        void run("save", () => onSave({ ...c, name: c.name.trim(), relationship: c.relationship.trim(), origin: c.origin.trim(), notes: c.notes.trim() }));
      }}
    >
      <div className="field">
        <label className="label" htmlFor="c-name">
          Name
        </label>
        <input id="c-name" className="input" value={c.name} onChange={(e) => set("name", e.target.value)} autoComplete="off" required />
      </div>
      <div className="row-2">
        <div className="field">
          <label className="label" htmlFor="c-lang">
            Language
          </label>
          <select id="c-lang" className="select" value={c.lang} onChange={(e) => set("lang", e.target.value)}>
            {config.languages.map((l) => (
              <option key={l.code} value={l.code}>
                {l.name === l.nativeName ? l.name : `${l.name} · ${l.nativeName}`}
              </option>
            ))}
            {!config.languages.some((l) => l.code === c.lang) && <option value={c.lang}>{c.lang}</option>}
          </select>
        </div>
        <div className="field">
          <label className="label" htmlFor="c-gender">
            Gender
          </label>
          <select id="c-gender" className="select" value={c.gender} onChange={(e) => set("gender", e.target.value as SpeakerGender)}>
            {SpeakerGender.options.map((g) => (
              <option key={g} value={g}>
                {GENDER_LABEL[g]}
              </option>
            ))}
          </select>
        </div>
      </div>
      <div className="row-2">
        <div className="field">
          <label className="label" htmlFor="c-age">
            Age
          </label>
          <select id="c-age" className="select" value={c.relativeAge} onChange={(e) => set("relativeAge", e.target.value as ContactInput["relativeAge"])}>
            {(Object.keys(AGE_LABEL) as ContactInput["relativeAge"][]).map((a) => (
              <option key={a} value={a}>
                {AGE_LABEL[a]}
              </option>
            ))}
          </select>
        </div>
        <div className="field">
          <label className="label" htmlFor="c-rel">
            Relationship
          </label>
          <input id="c-rel" className="input" value={c.relationship} placeholder="friend, girlfriend, coworker…" onChange={(e) => set("relationship", e.target.value)} />
        </div>
      </div>
      <div className="field">
        <label className="label" htmlFor="c-origin">
          From / lives in
        </label>
        <input id="c-origin" className="input" value={c.origin} placeholder="e.g. Pattaya, originally from Udon Thani" onChange={(e) => set("origin", e.target.value)} autoComplete="off" />
        <p className="hint">Helps with regional wording and accent.</p>
      </div>
      <div className="field">
        <label className="label" htmlFor="c-register">
          Usual formality
        </label>
        <RegisterSelect id="c-register" value={c.defaultRegister} onChange={(r) => set("defaultRegister", r)} />
        <p className="hint">{registerHint(c.defaultRegister)}</p>
      </div>
      <Toggle checked={c.defaultWantAudio} onChange={(v) => set("defaultWantAudio", v)} label="Make a voice version" hint="For replies to them, unless you change it for a message" />
      <div className="field">
        <label className="label" htmlFor="c-notes">
          Notes
        </label>
        <textarea id="c-notes" className="textarea" rows={3} value={c.notes} placeholder="Nicknames, how you met, things to keep in mind…" onChange={(e) => set("notes", e.target.value)} />
        <p className="hint">Used as context when reading and writing their messages.</p>
      </div>
      {error && <ErrorBox error={error} />}
      <div className="action-row form-actions">
        {onDelete &&
          (confirmDelete ? (
            <>
              <span className="confirm-text">Delete {initial.name}? Messages stay in history.</span>
              <button type="button" className="btn btn-ghost" onClick={() => setConfirmDelete(false)} disabled={!!busy}>
                Keep
              </button>
              <button type="button" className="btn btn-danger" onClick={() => run("delete", onDelete)} disabled={!!busy}>
                {busy === "delete" ? "Deleting…" : "Delete"}
              </button>
            </>
          ) : (
            <button type="button" className="btn btn-ghost btn-danger-text" onClick={() => setConfirmDelete(true)} disabled={!!busy}>
              <Icon name="trash" /> Delete
            </button>
          ))}
        {!confirmDelete && (
          <>
            <span className="spacer" />
            <button type="button" className="btn btn-ghost" onClick={onCancel} disabled={!!busy}>
              Cancel
            </button>
            <button type="submit" className="btn btn-primary" disabled={!!busy}>
              {busy === "save" ? "Saving…" : "Save"}
            </button>
          </>
        )}
      </div>
    </form>
  );
}

export function Contacts() {
  const { config } = useConfig();
  const { settings, languages } = config;
  const list = useAsync(() => api.contacts(), []);
  const [editing, setEditing] = useState<string | "new" | null>(null);
  const items = list.data?.items ?? [];

  const blank: ContactInput = {
    name: "",
    lang: settings.otherLang,
    gender: "neutral",
    relativeAge: "unknown",
    relationship: "",
    origin: "",
    defaultRegister: settings.defaultRegister,
    defaultWantAudio: settings.defaultWantAudio,
    notes: "",
  };

  const create = async (c: ContactInput) => {
    const created = await api.createContact(c);
    list.setData((prev) => ({ items: [...(prev?.items ?? []), created].sort((a, b) => a.name.localeCompare(b.name)) }));
    setEditing(null);
  };
  const update = async (id: string, c: ContactInput) => {
    const saved = await api.updateContact(id, c);
    list.setData((prev) => ({ items: (prev?.items ?? []).map((x) => (x.id === id ? saved : x)) }));
    setEditing(null);
  };
  const remove = async (id: string) => {
    await api.deleteContact(id);
    list.setData((prev) => ({ items: (prev?.items ?? []).filter((x) => x.id !== id) }));
    setEditing(null);
  };

  return (
    <main className="page">
      <header className="page-head">
        <h1 className="page-title">People</h1>
        {editing === null && (
          <button type="button" className="btn btn-small" onClick={() => setEditing("new")}>
            <Icon name="plus" /> Add
          </button>
        )}
      </header>

      {editing === "new" && <ContactForm initial={blank} onSave={create} onCancel={() => setEditing(null)} />}

      {list.status === "error" && <ErrorBox error={list.error} onRetry={list.reload} />}
      {list.status === "loading" && !list.data && (
        <div className="boot" aria-busy="true">
          <div className="spinner" aria-hidden="true" />
        </div>
      )}

      {list.data && items.length === 0 && editing !== "new" && (
        <div className="empty">
          <p className="empty-title">No one here yet</p>
          <p className="muted">Add the people you talk with so replies use the right formality and pronouns for each of them.</p>
          <button type="button" className="btn btn-primary" onClick={() => setEditing("new")}>
            Add someone
          </button>
        </div>
      )}

      <ul className="contacts">
        {items.map((c) =>
          editing === c.id ? (
            <li key={c.id}>
              <ContactForm initial={c} onSave={(x) => update(c.id, x)} onCancel={() => setEditing(null)} onDelete={() => remove(c.id)} />
            </li>
          ) : (
            <li key={c.id} className="contact-item">
              <button type="button" className="contact-main" onClick={() => setEditing(c.id)} aria-label={`Edit ${c.name}`}>
                <span className="avatar" aria-hidden="true">
                  {c.name.trim().charAt(0).toUpperCase() || "?"}
                </span>
                <span className="contact-body">
                  <span className="contact-name">{c.name}</span>
                  <span className="hint">
                    {[c.relationship, c.origin, languageName(c.lang, languages), REGISTER_LABEL[c.defaultRegister]]
                      .filter(Boolean)
                      .join(" · ")}
                  </span>
                </span>
                <Icon name="edit" size={18} />
              </button>
              <Link to={`/history?contactId=${encodeURIComponent(c.id)}`} className="icon-btn" aria-label={`History with ${c.name}`}>
                <Icon name="history" size={18} />
              </Link>
            </li>
          ),
        )}
      </ul>
    </main>
  );
}

