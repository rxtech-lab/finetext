"use client";
import { type Ref, useEffect, useMemo, useRef } from "react";
import type { Locale } from "@/lib/locales";
import type { PresetGroup } from "@/lib/rewrite/presets";
import type { SavedRewrite } from "./history";
import type { RewriteMessages } from "./messages";
import styles from "./rewrite.module.css";

export type HistoryProps = {
  entries: SavedRewrite[];
  activeDate: number | null;
  groups: PresetGroup[];
  locale: Locale;
  text: RewriteMessages;
  onSelect: (entry: SavedRewrite) => void;
  onClear: () => void;
};

export function SidebarIcon() {
  return <svg viewBox="0 0 24 24" aria-hidden="true">
    <rect x="3" y="4" width="18" height="16" rx="3" /><path d="M9 4v16" />
  </svg>;
}

export function HistorySidebar({ entries, activeDate, groups, locale, text, onSelect, onClear, onClose, toggleRef }: HistoryProps & {
  toggleRef?: Ref<HTMLButtonElement>;
  onClose: () => void;
}) {
  const selected = useRef<HTMLButtonElement>(null);
  const date = useMemo(() => new Intl.DateTimeFormat(locale, { month: "short", day: "numeric", hour: "numeric", minute: "2-digit" }), [locale]);
  const labels = useMemo(() => new Map(groups.flatMap((group) => group.options.map(({ id, label }) =>
    [id, group.title ? `${group.title} · ${label}` : label] as const))), [groups]);

  useEffect(() => { selected.current?.scrollIntoView({ block: "nearest" }); }, [activeDate]);

  return <aside className={styles.sidebar} aria-label={text.history}>
    <div className={styles.sidebarHeading}>
      <h2>{text.history}</h2>
      <button ref={toggleRef} type="button" title={text.hideHistory} aria-label={text.hideHistory} onClick={onClose}>
        <SidebarIcon />
      </button>
    </div>
    {entries.length ? <ol className={styles.history}>
      {entries.map((item) => {
        const active = item.date === activeDate;
        return <li key={item.date}>
          <button type="button" ref={active ? selected : undefined} aria-current={active || undefined}
            onClick={() => onSelect(item)}>
            <span dir="auto">{item.original}</span>
            <small>
              <b>{labels.get(item.preset) ?? item.preset}</b>
              <time dateTime={new Date(item.date).toISOString()}>{date.format(item.date)}</time>
            </small>
          </button>
        </li>;
      })}
    </ol> : <p className={styles.emptyHistory}>{text.emptyHistory}</p>}
    <div className={styles.historyFooter}>
      <p>{text.historyNote}</p>
      {entries.length > 0 && <button type="button" onClick={() => { if (window.confirm(text.confirmClear)) onClear(); }}>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 6h16M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7" /></svg>
        {text.clearHistory}
      </button>}
    </div>
  </aside>;
}
