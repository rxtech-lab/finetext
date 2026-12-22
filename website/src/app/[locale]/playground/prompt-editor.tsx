"use client";

import { useEffect, useRef, useState } from "react";
import { Button, Dialog, DialogActions, DialogContent, DialogContentText, DialogTitle, Snackbar } from "@mui/material";
import { Icon } from "@/components/icon";
import type { Locale } from "@/lib/locales";
import { cleanDraft, renderPrompt } from "@/lib/playground";
import type { Preset } from "@/lib/presets";
import type { PlaygroundMessages } from "./messages";
import styles from "./playground.module.css";

export type PresetOption = Preset & { label: string };
type Props = { locale: Locale; presets: PresetOption[]; text: PlaygroundMessages };

// Locale changes remount this page. Keep edits in tab memory, leaving the sample localized.
let tabState: { presetId: string; tone: string; draft?: string } | undefined;

export function PromptEditor({ locale, presets, text }: Props) {
  const initial = presets.find(item => item.id === "x") ?? presets[0];
  const [preset, setPreset] = useState(() => presets.find(item => item.id === tabState?.presetId) ?? initial);
  const [tone, setTone] = useState<string>(() => tabState?.tone ?? preset.tone ?? "natural");
  const [editedDraft, setEditedDraft] = useState(() => tabState?.draft);
  const draft = editedDraft ?? text.sample;
  const [confirmReset, setConfirmReset] = useState(false);
  const [notice, setNotice] = useState("");
  const preview = useRef<HTMLPreElement>(null);
  const prompt = draft.trim() ? renderPrompt(preset, tone, draft, locale) : "";

  useEffect(() => {
    tabState = { presetId: preset.id, tone, draft: editedDraft };
  }, [preset.id, tone, editedDraft]);

  function selectPreset(next: PresetOption) {
    setPreset(next);
    setTone(next.tone ?? "natural");
    if (preview.current) preview.current.scrollTop = 0;
  }

  function reset() {
    selectPreset(initial);
    setEditedDraft(undefined);
    setConfirmReset(false);
    setNotice(text.resetDone);
  }

  function clean() {
    const result = cleanDraft(draft);
    setNotice(result === draft ? text.unchanged : text.cleaned);
    if (result !== draft) setEditedDraft(result);
  }

  async function copyPrompt() {
    try {
      await navigator.clipboard.writeText(prompt);
      setNotice(text.copied);
    } catch {
      if (preview.current) window.getSelection()?.selectAllChildren(preview.current);
      setNotice(text.copyFailed);
    }
  }

  return <>
    <div className={styles.workspace}>
      <section className={styles.panel}>
        <div className={styles.toolbar}>
          <label htmlFor="draft">{text.draft}</label>
          <button className={styles.reset} type="button" onClick={() => setConfirmReset(true)}>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <path d="M3 4v6h6M3 10a9 9 0 1 1 1 7" />
            </svg>
            {text.reset}
          </button>
        </div>
        <div className={styles.editor}>
          <textarea id="draft" dir="auto" value={draft} placeholder={text.placeholder}
            onChange={event => setEditedDraft(event.target.value)} />
          <button className={styles.clean} type="button" onClick={clean} title={text.cleanHint} disabled={!prompt}>
            <Icon kind="rewrite" />
            {text.clean}
          </button>
        </div>
        <div className={styles.settings}>
          <label htmlFor="preset">{text.preset}
            <select id="preset" value={preset.id} onChange={event => {
              const next = presets.find(item => item.id === event.target.value);
              if (next) selectPreset(next);
            }}>
              {presets.map(item => <option key={item.id} value={item.id}>{item.label}</option>)}
            </select>
          </label>
          <label htmlFor="tone">{text.tone}
            <select id="tone" value={tone} disabled={preset.kind === "grammar"}
              onChange={event => setTone(event.target.value)}>
              {preset.kind === "grammar" ? <option value={tone}>{text.original}</option> :
                Object.entries(text.tones).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
            </select>
          </label>
        </div>
      </section>
      <section className={`${styles.panel} ${styles.output}`}>
        <div className={styles.toolbar}>
          <h2 id="prompt-label">{text.prompt}</h2>
          <button className={styles.copy} type="button" onClick={copyPrompt} disabled={!prompt}>
            <svg viewBox="0 0 24 24" aria-hidden="true">
              <rect x="8" y="8" width="13" height="13" rx="3" />
              <path d="M15 5a2 2 0 0 0-2-2H6a3 3 0 0 0-3 3v7a2 2 0 0 0 2 2" />
            </svg>
            {text.copy}
          </button>
        </div>
        <pre id="prompt" ref={preview} aria-labelledby="prompt-label" tabIndex={0} lang={prompt ? "en" : locale}>
          {prompt ? <>{prompt.slice(0, -draft.length)}<span dir="auto" lang={locale}>{draft}</span></> : text.empty}
        </pre>
      </section>
    </div>

    <Dialog open={confirmReset} onClose={() => setConfirmReset(false)} maxWidth="xs"
      aria-labelledby="reset-title" aria-describedby="reset-body">
      <DialogTitle id="reset-title">{text.resetTitle}</DialogTitle>
      <DialogContent><DialogContentText id="reset-body">{text.resetBody}</DialogContentText></DialogContent>
      <DialogActions>
        <Button autoFocus onClick={() => setConfirmReset(false)}>{text.cancel}</Button>
        <Button variant="contained" onClick={reset}>{text.reset}</Button>
      </DialogActions>
    </Dialog>
    <Snackbar key={notice} open={!!notice} message={notice} autoHideDuration={3200}
      anchorOrigin={{ vertical: "bottom", horizontal: "center" }} onClose={() => setNotice("")} />
  </>;
}
