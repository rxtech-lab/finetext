import { wholeDraft } from "@/lib/rewrite/diff";
import type { Pass, Rewrite } from "@/lib/rewrite/playback";

const KEY = "finetext-rewrites-v1";
export type SavedRewrite = {
  date: number; preset: string; original: string; result: string;
  originalScore: number | null; passes: Pass[]; round: number;
};

export function loadHistory(): SavedRewrite[] {
  try {
    const entries = JSON.parse(sessionStorage.getItem(KEY) ?? "[]");
    if (!Array.isArray(entries)) return [];
    return entries.filter((entry) => typeof entry?.original === "string" && typeof entry.result === "string"
      && typeof entry.preset === "string" && Number.isFinite(entry.date) && Math.abs(entry.date) <= 8.64e15
      && Array.isArray(entry.passes) && entry.passes.every((p: Pass) => Number.isInteger(p?.round))).slice(0, 20);
  } catch { return []; }
}

export function storeHistory(entries: SavedRewrite[]) {
  try {
    if (entries.length) sessionStorage.setItem(KEY, JSON.stringify(entries));
    else sessionStorage.removeItem(KEY);
  } catch { /* History still works in memory when storage is blocked. */ }
}

export function restoreRewrite(item: SavedRewrite): Rewrite {
  return {
    original: item.original, draft: wholeDraft(item.result, item.round), passes: item.passes,
    originalScore: item.originalScore, stage: { stage: "done", round: item.round }, failure: null,
  };
}
