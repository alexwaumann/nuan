import { type Settings as SettingsT, SpeakerGender } from "@translate/shared";
import { useState } from "react";
import { CopyButton } from "../components/CopyButton";
import { ErrorBox } from "../components/ErrorBox";
import { RegisterSelect, Toggle } from "../components/Pickers";
import { api, errorText } from "../lib/api";
import { useConfig } from "../lib/config";
import { useFlash } from "../lib/hooks";
import { registerHint, shortcutIngestUrl } from "../lib/format";

export function Settings() {
  const { config, setSettings } = useConfig();
  const [s, setS] = useState<SettingsT>(config.settings);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [saved, flashSaved] = useFlash(2500);
  const set = <K extends keyof SettingsT>(k: K, v: SettingsT[K]) => setS((p) => ({ ...p, [k]: v }));
  const dirty = JSON.stringify(s) !== JSON.stringify(config.settings);

  const save = async () => {
    setBusy(true);
    setError(null);
    try {
      const next = await api.saveSettings(s);
      setSettings(next);
      setS(next);
      flashSaved();
    } catch (err) {
      setError(errorText(err));
    } finally {
      setBusy(false);
    }
  };

  // The save bar only appears when there is something to save or to report.
  const showDock = dirty || busy || saved || error !== null;

  const origin = typeof window !== "undefined" ? window.location.origin : "";
  const ingest = shortcutIngestUrl(origin);
  const langOptions = config.languages.map((l) => (
    <option key={l.code} value={l.code}>
      {l.name === l.nativeName ? l.name : `${l.name} · ${l.nativeName}`}
    </option>
  ));

  return (
    <main className={`page${showDock ? " has-dock" : ""}`}>
      <header className="page-head">
        <h1 className="page-title">Settings</h1>
      </header>

      <section className="card">
        <h2 className="eyebrow">You</h2>
        <div className="row-2">
          <div className="field">
            <label className="label" htmlFor="s-own">
              Your language
            </label>
            <select id="s-own" className="select" value={s.ownerLang} onChange={(e) => set("ownerLang", e.target.value)}>
              {langOptions}
            </select>
          </div>
          <div className="field">
            <label className="label" htmlFor="s-other">
              Their language
            </label>
            <select id="s-other" className="select" value={s.otherLang} onChange={(e) => set("otherLang", e.target.value)}>
              {langOptions}
            </select>
          </div>
        </div>
        <div className="field">
          <label className="label" htmlFor="s-gender">
            Your gender
          </label>
          <select id="s-gender" className="select" value={s.ownerGender} onChange={(e) => set("ownerGender", e.target.value as SpeakerGender)}>
            {SpeakerGender.options.map((g) => (
              <option key={g} value={g}>
                {g === "neutral" ? "Prefer neutral wording" : g[0]!.toUpperCase() + g.slice(1)}
              </option>
            ))}
          </select>
          <p className="hint">Thai replies use gendered politeness particles (ครับ / ค่ะ) and pronouns.</p>
        </div>
      </section>

      <section className="card">
        <h2 className="eyebrow">Replies</h2>
        <div className="field">
          <label className="label" htmlFor="s-register">
            Default formality
          </label>
          <RegisterSelect id="s-register" value={s.defaultRegister} onChange={(r) => set("defaultRegister", r)} />
          <p className="hint">{registerHint(s.defaultRegister)}</p>
        </div>
        <Toggle
          checked={s.defaultWantAudio}
          onChange={(v) => set("defaultWantAudio", v)}
          label="Generate audio"
          hint="When no person is selected, and the starting point for new people"
        />
        <div className="field">
          <label className="label" htmlFor="s-voice">
            Voice
          </label>
          <select id="s-voice" className="select" value={s.voice} onChange={(e) => set("voice", e.target.value)}>
            {config.voices.map((v) => (
              <option key={v.id} value={v.id}>
                {v.label}
              </option>
            ))}
            {!config.voices.some((v) => v.id === s.voice) && <option value={s.voice}>{s.voice || "Default"}</option>}
          </select>
          {s.voice && (
            <>
              {/* preload="none": the clip is generated on first play, so don't fetch until tapped. */}
              <audio key={`${s.voice}-${s.otherLang}`} className="voice-sample" controls preload="none" src={`/api/voices/${encodeURIComponent(s.voice)}/sample?lang=${encodeURIComponent(s.otherLang)}`} />
              <p className="hint">First play takes a few seconds to generate. Tone changes delivery, not the speaker.</p>
            </>
          )}
        </div>
        <Toggle
          checked={s.confirmIntentFirst}
          onChange={(v) => set("confirmIntentFirst", v)}
          label="Check the meaning before writing"
          hint="Stop after reading what you mean, so you can adjust it before the reply is written"
        />
      </section>

      <section className="card">
        <h2 className="eyebrow">Storage</h2>
        <div className="field">
          <label className="label" htmlFor="s-ret">
            Keep messages for (days)
          </label>
          <input
            id="s-ret"
            className="input input-narrow"
            type="number"
            inputMode="numeric"
            min={0}
            step={1}
            value={s.retentionDays}
            onChange={(e) => set("retentionDays", Math.max(0, Math.floor(Number(e.target.value) || 0)))}
          />
          <p className="hint">Older messages and their audio are deleted automatically. 0 keeps everything.</p>
        </div>
      </section>

      <section className="card shortcut-help">
        <h2 className="eyebrow">iPhone Shortcut</h2>
        <p>
          Web apps can't appear in the iPhone share sheet, but a Shortcut can. With it you can share a screen recording or voice note straight from Photos or a chat app
          and land on its explanation here.
        </p>
        <details className="disclosure">
          <summary>Setup instructions</summary>
        <ol className="steps">
          <li>
            Open <strong>Shortcuts</strong>, make a new shortcut, and in its settings turn on <strong>Show in Share Sheet</strong> (accept Media and Files).
          </li>
          <li>
            Add <strong>Get Contents of URL</strong> with this URL:
            <span className="code-row">
              <code className="code selectable">{ingest}</code>
              <CopyButton text={ingest} label="Copy" className="btn btn-small" ariaLabel="Copy shortcut URL" />
            </span>
            Set <strong>Method</strong> to POST, <strong>Request Body</strong> to File with the <em>Shortcut Input</em>, and add a header <code className="code">X-App-Token</code> with
            your app token (the <code className="code">SHORTCUT_TOKEN</code> set on the server).
          </li>
          <li>
            Add <strong>Get Dictionary Value</strong>: get the value for key <code className="code">url</code> from <em>Contents of URL</em>.
          </li>
          <li>
            Add <strong>Open URLs</strong> with that <em>Dictionary Value</em>.
          </li>
        </ol>
        <p className="hint">Tip: add &contactId=… to the URL to file messages under one person, or make a second shortcut with direction=reply for your own voice notes.</p>
        </details>
      </section>

      {showDock && (
        <div className="action-dock">
          {error && <ErrorBox error={error} onRetry={save} />}
          <button type="button" className="btn btn-primary btn-block" onClick={save} disabled={busy || !dirty}>
            {busy ? "Saving…" : saved ? "Saved" : "Save changes"}
          </button>
        </div>
      )}
    </main>
  );
}
