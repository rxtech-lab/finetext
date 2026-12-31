"use client";
import { Fragment, useEffect, useMemo, useRef, useState } from "react";
import { Dialog, Slide, ThemeProvider, useMediaQuery } from "@mui/material";
import { compareWords, splitWords, type Word } from "@/lib/rewrite/diff";
import { theme } from "../providers";
import { fill, type RewriteMessages } from "./messages";
import { HistorySidebar, SidebarIcon, type HistoryProps } from "./history-sidebar";
import type { Tool } from "./rewrite-tools";
import type { Rewrite } from "@/lib/rewrite/playback";
import styles from "./rewrite.module.css";

const views = ["old", "both", "fresh"] as const;
type View = (typeof views)[number];
export type Pasted = { id: string; url: string };

/** Struck text next to its replacement needs a space where the original had none, as in "appeared" → "showed up." */
const collides = (word: Word, next?: Word) => !!next && (word.kind === "removed") !== (next.kind === "removed")
  && /[\p{L}\p{N}]$/u.test(word.text) && /^[\p{L}\p{N}]/u.test(next.text) && !/\p{Script=Han}/u.test(word.text + next.text);
const joins = (word?: Word, next?: Word) => !!word && word.kind === next?.kind && !next.text.startsWith("\n") && !word.text.startsWith("\n");

function Words({ words, view, running }: { words: Word[]; view: View; running: boolean }) {
  const visible = words.filter(({ kind }) => view === "both" || (view === "old" ? kind === "same" || kind === "removed" : kind !== "removed"))
    .map((word) => view === "old" && word.source ? { ...word, text: word.source } : word);
  const frontier = running && view !== "old" ? visible.findIndex(({ waiting }) => waiting) : -1;
  const caret = running && view !== "old" ? (frontier < 0 ? visible.length : frontier) : -1;
  return <>
    {visible.map((word, index) => {
      const next = visible[index + 1];
      // A highlight runs through the space between two words of the same edit.
      const joined = joins(word, next);
      const label = word.text.trimEnd();
      const Tag = word.kind === "removed" ? "del" : word.kind === "same" ? "span" : "ins";
      return <Fragment key={word.key}>
        {index === caret && <i className={styles.caret} aria-hidden="true" />}
        {label
          ? <><Tag className={`${styles.word} ${styles[word.kind]} ${word.waiting && view !== "old" ? styles.waiting : ""}`}
              data-start={!joins(visible[index - 1], word) || undefined} data-end={!joined || undefined}>{joined ? word.text : label}</Tag>{!joined && word.text.slice(label.length)}{collides(word, next) && " "}</>
          : word.kind === "removed" && view === "both" ? " " : word.text}
      </Fragment>;
    })}
    {caret === visible.length && <i className={styles.caret} aria-hidden="true" />}
  </>;
}

export function RewritePage({ open, rewrite, preset, images, text, historyProps, runId, notice, onTool, onClose, onRetry }: {
  open: boolean; rewrite: Rewrite; preset: string; images: Pasted[]; text: RewriteMessages;
  historyProps: HistoryProps; runId: number; notice: string; onTool: (tool: Tool) => void; onClose: () => void; onRetry: () => void;
}) {
  const wide = useMediaQuery("(min-width: 960px)", { noSsr: true });
  const [collapsed, setCollapsed] = useState(false);
  const pinned = wide && !collapsed;
  const historyToggle = useRef<HTMLButtonElement>(null);
  function toggleHistory() {
    if (!wide) return onTool("history");
    setCollapsed((value) => !value);
    // The toggle moves between the sidebar and toolbar when the layout changes.
    requestAnimationFrame(() => historyToggle.current?.focus({ preventScroll: true }));
  }
  const [view, setView] = useState<View>("both");
  const [copied, setCopied] = useState("");
  useEffect(() => {
    setCopied("");
    setView("both");
  }, [runId]);
  useEffect(() => {
    if (!copied) return;
    const timer = window.setTimeout(() => setCopied(""), 2400);
    return () => window.clearTimeout(timer);
  }, [copied]);
  const { original, draft, stage, passes, originalScore, failure } = rewrite;
  const source = useMemo(() => splitWords(original), [original]);
  const words = useMemo(() => compareWords(source, draft), [source, draft]);
  const done = stage.stage === "done";
  const running = !done && !failure;
  const count = (kind: Word["kind"]) => words.filter((word) => word.kind === kind && word.text.trim()).length;
  const best = passes.find((pass) => pass.best);
  const status = failure ? `${text.failed} ${failure.code === "failed" ? text.failedFree : ""}`.trim() : fill(text.stages[stage.stage], {
    n: stage.round, language: text.languages[stage.language ?? ""] ?? stage.language ?? "",
  });

  async function copy() {
    try {
      await navigator.clipboard.writeText(draft.words.join(""));
      setCopied(text.copied);
    } catch { setCopied(text.copyFailed); }
  }

  return <ThemeProvider theme={theme}>
    <Dialog fullScreen open={open} onClose={onClose} aria-labelledby="rewrite-title"
      slots={{ transition: Slide }} slotProps={{ transition: { direction: "up" } as object, paper: { sx: { borderRadius: 0, p: 0, bgcolor: "background.default" } } }}>
      <div className={styles.workspace}>
        {pinned && <HistorySidebar {...historyProps} toggleRef={historyToggle} onClose={toggleHistory} />}
        <div className={styles.page}>
          <header>
            <div className={styles.title}>
              {!pinned && <button ref={historyToggle} type="button" className={styles.showHistory} title={text.history} aria-label={text.history}
                aria-haspopup={wide ? undefined : "dialog"} onClick={toggleHistory}>
                <SidebarIcon />
              </button>}
              <img src="/icon.svg" width={32} height={32} alt="" />
              <h2 id="rewrite-title">{preset}</h2>
            </div>
            <div className={styles.views} role="radiogroup" aria-label={text.view}>
              {views.map((value) => <label key={value}>
                <input type="radio" name="rewrite-view" checked={view === value} onChange={() => setView(value)} />
                <span>{text[value]}</span>
              </label>)}
            </div>
            <div className={styles.tools}>
              <button className={styles.create} type="button" onClick={() => onTool("newRewrite")} aria-label={text.newRewrite} title={text.newRewrite} aria-haspopup="dialog">
                <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5v14M5 12h14" /></svg>
                <span>{text.newRewrite}</span>
              </button>
              <button type="button" onClick={() => onTool("account")} aria-label={text.account} title={text.account} aria-haspopup="dialog">
                <svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="12" cy="12" r="9.5" /><circle cx="12" cy="9" r="3" /><path d="M5.5 19c2-6 11-6 13 0" /></svg>
              </button>
              <button type="button" onClick={onClose} aria-label={text.close} title={text.close}>
                <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m6 6 12 12M18 6 6 18" /></svg>
              </button>
            </div>
          </header>

          {notice && <div role="status" className={styles.toast}>{notice}</div>}
          <div key={runId} className={styles.paper}>
            <article>
              {images.length > 0 && <div className={styles.pasted}>
                {/* Object URLs can't pass through the image optimizer. */}
                {images.map((image, index) => <img key={image.id} src={image.url} alt={fill(text.image, { n: index + 1 })} />)}
              </div>}
              <div className={styles.text} dir="auto" data-view={view}><Words words={words} view={view} running={running} /></div>
              <ul className={styles.legend}>
                {(["removed", "changed", "added"] as const)
                  .filter((kind) => view === "both" || (view === "old") === (kind === "removed"))
                  .map((kind) => <li key={kind} data-kind={kind}>{text[kind]} <b>{count(kind)}</b></li>)}
              </ul>
            </article>
          </div>

          <footer>
            <div className={styles.progress}>
              <p role="status" data-running={running || undefined}>{status}</p>
              {(originalScore !== null || best) && <ol aria-label={text.score} title={text.scoreHint}>
                <li className={styles.scoreName}>{text.score}</li>
                {originalScore !== null && <li><span>{text.scoreBefore}</span><b>{originalScore}</b></li>}
                {passes.filter((pass) => pass.score !== null).map((pass) => <li key={pass.round} data-best={pass.best || undefined}>
                  <span>{pass.round ? fill(text.scoreRound, { n: pass.round }) : text.scoreRewrite}</span><b>{pass.score}</b>
                  {pass.best && done && <em>{text.kept}</em>}
                </li>)}
              </ol>}
            </div>
            <div className={styles.actions}>
              {(failure || done) && <button type="button" onClick={onRetry}>{failure ? text.retry : text.again}</button>}
              {!failure && <button type="button" className={styles.primary} onClick={copy} disabled={!done} aria-live="polite">{copied || text.copy}</button>}
            </div>
          </footer>
        </div>
      </div>
    </Dialog>
  </ThemeProvider>;
}
