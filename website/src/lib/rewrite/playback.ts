import type { RewriteEvent, RewriteFailure } from "./contracts";
import { splitWords, sweep, wholeDraft, type Draft } from "./diff";

export type Pass = { round: number; score: number | null; best: boolean };
type Stage = Extract<RewriteEvent, { type: "stage" }> | { stage: "done"; round: number; language?: undefined };
export type Rewrite = {
  original: string; draft: Draft; stage: Stage; passes: Pass[];
  originalScore: number | null; failure: { code: RewriteFailure; siteKey?: string } | null;
};

export const initialRewrite = (original: string): Rewrite => ({
  original, draft: { ...wholeDraft(original, -1), written: 0 },
  stage: { type: "stage", stage: "rewrite", round: 0 }, passes: [], originalScore: null, failure: null,
});

// Read the network continuously, but give each pass time to finish on screen.
// Buffer fragments of the last word until more text or the end of the pass arrives.
export function playback(original: string) {
  let state = initialRewrite(original);
  let previous = state.draft, pass = 0, written = 0, text = "";
  const queue: RewriteEvent[] = [];
  function nextPass() {
    previous = state.draft;
    pass++;
    written = 0;
    text = "";
  }
  function frame(instant: boolean) {
    while (queue.length) {
      const event = queue[0];
      if (event.type === "delta") {
        text += event.text;
        queue.shift();
        continue;
      }
      const words = splitWords(text);
      // A score or final result seals the last word. Never skip directly to the next pass.
      if (written < words.length) break;
      queue.shift();
      switch (event.type) {
        case "stage":
          if (event.stage === "return") nextPass();
          state = { ...state, stage: event };
          break;
        case "original": state = { ...state, originalScore: event.score }; break;
        case "draft":
          state = { ...state, passes: [
            ...state.passes.map((item) => ({ ...item, best: item.best && !event.best })),
            { round: event.round, score: event.score, best: event.best },
          ] };
          break;
        case "done":
          if (event.text !== text.trim()) {
            nextPass();
            text = event.text;
            queue.unshift(event);
            break;
          }
          state = { ...state, stage: { stage: "done", round: event.round } };
          return { state, more: false };
        case "error": return { state: { ...state, failure: { code: event.code } }, more: false };
      }
    }

    const words = splitWords(text);
    const sealed = queue.length > 0;
    const ready = sealed ? words.length : Math.max(0, words.length - 1);
    if (ready > written) {
      // One word per beat for short edits. Bound the delay on long drafts and CJK text.
      written = instant ? ready : Math.min(ready, written + Math.ceil(words.length / 40));
      state = { ...state, draft: sweep(previous, words, written, pass, sealed) };
    }
    return { state, more: written < ready || sealed };
  }
  return { push: (event: RewriteEvent) => queue.push(event), frame };
}
