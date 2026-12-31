"use client";
import dynamic from "next/dynamic";
import { type ClipboardEvent, type KeyboardEvent, useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { rewriteAccount, signOut } from "@/app/actions";
import type { Locale } from "@/lib/locales";
import { FREE_REWRITES, MAX_CHARACTERS, type RewriteAccount } from "@/lib/rewrite/contracts";
import type { PresetGroup } from "@/lib/rewrite/presets";
import type { Gate } from "./gate-dialog";
import { fill, type RewriteMessages } from "./messages";
import type { Pasted } from "./rewrite-page";
import { loadHistory, restoreRewrite, storeHistory, type SavedRewrite } from "./history";
import type { Tool } from "./rewrite-tools";
import { useRewrite } from "./use-rewrite";
import styles from "./rewrite.module.css";

const loadPage = () => import("./rewrite-page").then((module) => module.RewritePage);
const loadPresets = () => import("./preset-dialog").then((module) => module.PresetDialog);
const RewritePage = dynamic(loadPage, { ssr: false });
const PresetDialog = dynamic(loadPresets, { ssr: false });
const RewriteTools = dynamic(() => import("./rewrite-tools").then((module) => module.RewriteTools), { ssr: false });
const GateDialog = dynamic(() => import("./gate-dialog").then((module) => module.GateDialog), { ssr: false });

const MAX_IMAGES = 4;
/** Holds the draft while the visitor signs in on another page. */
const DRAFT_KEY = "finetext-draft";
export const REWRITE_FIELD = "rewrite-text";

export function Rewriter({ locale, groups, initialPreset, text }: {
  locale: Locale; groups: PresetGroup[]; initialPreset: string; text: RewriteMessages;
}) {
  const [draft, setDraft] = useState("");
  const [presetId, setPresetId] = useState(initialPreset);
  const [images, setImages] = useState<Pasted[]>([]);
  const [choosing, setChoosing] = useState(false);
  const [open, setOpen] = useState(false);
  const [mounted, setMounted] = useState({ page: false, presets: false });
  const [account, setAccount] = useState<RewriteAccount | null>(null);
  const [notice, setNotice] = useState("");
  // Stays on after the first visit to the field. Hiding the extra row on blur would move the buttons mid-click.
  const [engaged, setEngaged] = useState(false);
  const field = useRef<HTMLTextAreaElement>(null);
  const hint = useRef<HTMLDivElement>(null);
  const pasted = useRef<Pasted[]>([]);
  const { rewrite, start, stop, restore } = useRewrite();
  const [tool, setTool] = useState<Tool | null>(null);
  const [historyItems, setHistoryItems] = useState<SavedRewrite[] | null>(null);
  const entries = historyItems ?? [];
  const [runId, setRunId] = useState(0);
  const [activeDate, setActiveDate] = useState<number | null>(null);
  useEffect(() => { setHistoryItems(loadHistory()); }, []);
  useEffect(() => { if (historyItems) storeHistory(historyItems); }, [historyItems]);

  function saveResult(item: SavedRewrite) {
    setActiveDate(item.date);
    setHistoryItems((items) => [item, ...(items ?? [])].slice(0, 20));
  }

  function clearHistory() {
    setActiveDate(null);
    setHistoryItems([]);
  }

  function showPage() {
    setMounted((value) => ({ ...value, page: true }));
    setRunId((value) => value + 1);
    if (!open) {
      history.pushState(null, "", "#rewriting");
      setOpen(true);
    }
  }

  function replaceDraft(value: string, preset: string) {
    setTool(null);
    setDraft(value);
    setPresetId(preset);
    pasted.current.forEach(({ url }) => URL.revokeObjectURL(url));
    setImages([]);
  }

  function selectEntry(item: SavedRewrite) {
    if (open && activeDate === item.date) {
      setTool(null);
      return;
    }
    replaceDraft(item.original, item.preset);
    setActiveDate(item.date);
    showPage();
    restore(restoreRewrite(item));
  }

  const historyProps = { entries, groups, locale, text, activeDate: open ? activeDate : null, onSelect: selectEntry, onClear: clearHistory };

  const label = (() => {
    for (const group of groups) {
      const option = group.options.find(({ id }) => id === presetId);
      if (option) return group.title ? `${group.title} · ${option.label}` : option.label;
    }
    return "";
  })();
  const length = [...draft.trim()].length;
  const tooLong = draft.trim().length > MAX_CHARACTERS;
  const sendable = length > 0 && !tooLong;
  const failure = rewrite?.failure ?? null;
  const gate: Gate | null = open && failure && failure.code in text.gates ? failure.code as Gate : null;

  const refresh = useCallback(() => { void rewriteAccount().then(setAccount).catch(() => {}); }, []);

  useLayoutEffect(() => {
    const element = field.current;
    if (!element) return;
    element.style.height = "auto";
    element.style.height = `${element.scrollHeight}px`; // CSS caps it at ten rows.
  }, [draft]);

  // The account status can arrive after focus and wrap onto another line.
  useLayoutEffect(() => {
    const content = hint.current;
    const row = content?.parentElement;
    if (!content || !row) return;
    const observer = new ResizeObserver(() => {
      row.style.setProperty("--hint-height", `${content.getBoundingClientRect().height}px`);
    });
    observer.observe(content, { box: "border-box" });
    return () => observer.disconnect();
  }, []);

  useEffect(() => { pasted.current = images; }, [images]);
  useEffect(() => () => pasted.current.forEach(({ url }) => URL.revokeObjectURL(url)), []);

  useEffect(() => {
    if (!notice) return;
    const timer = window.setTimeout(() => setNotice(""), 4000);
    return () => window.clearTimeout(timer);
  }, [notice]);

  // Back from signing in: restore the draft and report the result.
  useEffect(() => {
    const url = new URL(location.href);
    const result = url.searchParams.get("signin");
    if (!result) return;
    url.searchParams.delete("signin");
    history.replaceState(history.state, "", url);
    try {
      const saved = JSON.parse(sessionStorage.getItem(DRAFT_KEY) ?? "null") as { draft: string; presetId: string; date?: number } | null;
      sessionStorage.removeItem(DRAFT_KEY);
      if (saved) {
        const item = saved.date && loadHistory().find((entry) => entry.date === saved.date);
        if (item) selectEntry(item);
        else { setDraft(saved.draft); setPresetId(saved.presetId); }
      }
    } catch { /* Storage can be unavailable. */ }
    if (result !== "done") return setNotice(text.signInFailed);
    void rewriteAccount().then((value) => {
      setAccount(value);
      if (value?.name) setNotice(fill(text.signedIn, { name: value.name }));
    }).catch(() => {});
    field.current?.focus();
  }, [text]);

  // The browser's Back button closes the full-screen page instead of leaving the site.
  const dismiss = useCallback(() => { stop(); setTool(null); setOpen(false); refresh(); }, [refresh, stop]);
  useEffect(() => {
    if (!open) return;
    window.addEventListener("popstate", dismiss);
    return () => window.removeEventListener("popstate", dismiss);
  }, [open, dismiss]);
  const close = () => { if (location.hash === "#rewriting") history.back(); else dismiss(); };

  function send(turnstile?: string, value = draft, preset = presetId) {
    const source = value.trim();
    if (!source || source.length > MAX_CHARACTERS) return;
    setActiveDate(null);
    showPage();
    void start({ text: source, preset, locale, turnstile }, saveResult);
  }

  function showTool(next: Tool) {
    if (next === "account") refresh();
    setTool(next);
  }

  function onKeyDown(event: KeyboardEvent<HTMLTextAreaElement>) {
    // Enter also confirms a word in Chinese and Japanese input methods.
    if (event.key !== "Enter" || event.shiftKey || event.nativeEvent.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    send();
  }

  function onPaste(event: ClipboardEvent<HTMLTextAreaElement>) {
    const files = [...event.clipboardData.files].filter((file) => file.type.startsWith("image/"));
    if (!files.length) return;
    // Rich text can carry a picture of itself. Keep the text in that case.
    if (event.clipboardData.getData("text/plain")) return;
    event.preventDefault();
    const room = MAX_IMAGES - images.length;
    if (files.length > room) setNotice(fill(text.tooManyImages, { n: MAX_IMAGES }));
    setImages([...images, ...files.slice(0, room).map((file) => ({ id: crypto.randomUUID(), url: URL.createObjectURL(file) }))]);
  }

  function removeImage(image: Pasted) {
    URL.revokeObjectURL(image.url);
    setImages(images.filter(({ id }) => id !== image.id));
    field.current?.focus();
  }

  function signIn() {
    try { sessionStorage.setItem(DRAFT_KEY, JSON.stringify({ draft, presetId, date: open ? activeDate : undefined })); } catch { /* Continue without the draft. */ }
    location.assign(`/api/auth/login?locale=${locale}`);
  }

  async function leave() {
    if (open && rewrite?.stage.stage !== "done") close();
    try {
      await signOut();
      clearHistory();
      setAccount(null);
      setNotice(text.signedOut);
    } catch { setNotice(text.signOutFailed); } finally { refresh(); }
  }

  return <>
    <section className={styles.dock} aria-label={text.region}>
      {notice && !open && <p className={styles.notice} role="status">{notice}</p>}
      <form className={styles.composer} data-engaged={engaged || !!draft || images.length > 0 || undefined}
        data-tall={draft.length > 56 || draft.includes("\n") || undefined}
        onSubmit={(event) => { event.preventDefault(); send(); }}
        onFocus={() => { if (!account) refresh(); void loadPage(); }}>
        {images.length > 0 && <ul className={styles.thumbnails}>
          {images.map((image, index) => <li key={image.id}>
            <img src={image.url} alt={fill(text.image, { n: index + 1 })} />
            <button type="button" onClick={() => removeImage(image)} aria-label={fill(text.removeImage, { n: index + 1 })}>
              <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m7 7 10 10M17 7 7 17" /></svg>
            </button>
          </li>)}
        </ul>}
        <textarea ref={field} id={REWRITE_FIELD} rows={1} dir="auto" aria-label={text.field} placeholder={text.placeholder}
          value={draft} onChange={(event) => setDraft(event.target.value)} onFocus={() => setEngaged(true)} onKeyDown={onKeyDown} onPaste={onPaste}
          enterKeyHint="send" aria-describedby="rewrite-hint" />
        <button type="button" className={styles.preset} aria-haspopup="dialog" aria-label={`${text.preset}: ${label}`}
          onPointerEnter={() => { void loadPresets(); }}
          onClick={() => { setMounted((value) => ({ ...value, presets: true })); setChoosing(true); }}>
          <span>{label}</span>
          <svg viewBox="0 0 16 16" aria-hidden="true"><path d="m3 6 5 5 5-5" /></svg>
        </button>
        <button type="submit" className={styles.send} disabled={!sendable} aria-label={text.send}>
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 19V5m-6 6 6-6 6 6" /></svg>
        </button>
        <div className={styles.hintRow}>
          <div ref={hint} className={styles.hint} id="rewrite-hint">
            <span data-warning={tooLong || undefined}>
              {tooLong ? fill(text.tooLong, { n: draft.trim().length.toLocaleString(locale), max: MAX_CHARACTERS.toLocaleString(locale) })
                : images.length ? text.imageNote : text.privacy}
            </span>
            {(account || entries.length > 0) && <span>
              {entries.length > 0 && <button type="button" onClick={() => showTool("history")}>{text.history}</button>}
              {entries.length > 0 && account && " · "}
              {account && <>{account.freeLeft !== null ? fill(text.freeLeft, { n: account.freeLeft, total: FREE_REWRITES }) : text.onPlan}
              {" · "}
              <button type="button" title={account.name ?? undefined} onClick={account.name ? leave : signIn}>{account.name ? text.signOut : text.signIn}</button></>}
            </span>}
          </div>
        </div>
      </form>
    </section>
    {mounted.presets && <PresetDialog open={choosing} groups={groups} selected={presetId} text={text}
      onClose={() => setChoosing(false)} onChoose={(id) => { setPresetId(id); setChoosing(false); }} />}
    {mounted.page && rewrite && <RewritePage runId={runId} open={open} rewrite={rewrite} preset={label} images={images} text={text}
      historyProps={historyProps} onTool={showTool} notice={notice} onClose={close} onRetry={() => send()} />}
    {tool && !gate && <RewriteTools tool={tool} historyProps={historyProps} presetId={presetId}
      account={account} onClose={() => setTool(null)}
      onAccount={() => { setTool(null); if (account?.name) void leave(); else signIn(); }}
      onStart={(value, preset) => { replaceDraft(value, preset); send(undefined, value, preset); }} />}
    {gate && <GateDialog gate={gate} siteKey={failure?.siteKey} text={text} onClose={close} onSignIn={signIn}
      onPass={(token) => send(token)} onRetry={() => send()} onError={() => { setNotice(text.failed); close(); }} />}
  </>;
}
