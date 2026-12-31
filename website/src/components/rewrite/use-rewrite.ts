"use client";
import { useCallback, useEffect, useRef, useState } from "react";
import type { Locale } from "@/lib/locales";
import type { RewriteEvent, RewriteFailure } from "@/lib/rewrite/contracts";
import type { SavedRewrite } from "./history";
import { initialRewrite, playback, type Rewrite } from "@/lib/rewrite/playback";

type Request = { text: string; preset: string; locale: Locale; turnstile?: string };
const BEAT = 125;

export function useRewrite() {
  const [rewrite, setRewrite] = useState<Rewrite | null>(null);
  const run = useRef<AbortController | null>(null);
  const stop = useCallback(() => { run.current?.abort(); run.current = null; }, []);
  useEffect(() => stop, [stop]);

  const restore = useCallback((saved: Rewrite) => {
    stop();
    setRewrite(saved);
  }, [stop]);

  const start = useCallback(async (request: Request, onResult: (item: SavedRewrite) => void) => {
    stop();
    const abort = new AbortController();
    run.current = abort;
    setRewrite(initialRewrite(request.text));
    const player = playback(request.text);
    const scores: SavedRewrite["passes"] = [];
    let originalScore: number | null = null;
    const reduced = matchMedia("(prefers-reduced-motion: reduce)");
    let timer: number | undefined;
    const cancel = () => window.clearTimeout(timer);
    abort.signal.addEventListener("abort", cancel, { once: true });
    const fail = (failure: NonNullable<Rewrite["failure"]>) => {
      cancel();
      if (!abort.signal.aborted) setRewrite((value) => value && { ...value, failure });
    };
    const tick = () => {
      timer = undefined;
      if (abort.signal.aborted) return;
      const instant = reduced.matches || document.hidden;
      let frame = player.frame(instant);
      while (instant && frame.more) frame = player.frame(true);
      setRewrite(frame.state);
      if (frame.more) timer = window.setTimeout(tick, BEAT);
    };

    try {
      const response = await fetch("/api/rewrite", {
        method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(request), signal: abort.signal,
      });
      if (!response.ok || !response.body) {
        const refusal = await response.json().catch(() => null) as { code?: RewriteFailure; siteKey?: string } | null;
        fail({ code: refusal?.code ?? "failed", siteKey: refusal?.siteKey });
        return;
      }
      const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
      let buffer = "";
      while (!abort.signal.aborted) {
        const { done, value } = await reader.read();
        if (abort.signal.aborted) return;
        buffer += value ?? "";
        const lines = buffer.split("\n");
        buffer = done ? "" : lines.pop()!;
        for (const line of lines) {
          if (!line.trim()) continue;
          const event: RewriteEvent = JSON.parse(line);
          if (event.type === "error") return fail({ code: event.code });
          player.push(event);
          // Coalesce bursts without restarting the timer on every token.
          if (timer === undefined) timer = window.setTimeout(tick, reduced.matches ? 0 : BEAT);
          if (event.type === "original") originalScore = event.score;
          if (event.type === "draft") scores.push({ round: event.round, score: event.score, best: event.best });
          if (event.type === "done") {
            // Save the completed response even if the visitor moves on during playback.
            onResult({
              date: Date.now(), preset: request.preset, original: request.text, result: event.text,
              round: event.round, originalScore, passes: scores.map((pass) => ({ ...pass, best: pass.round === event.round })),
            });
            return;
          }
        }
        if (done) return fail({ code: "failed" });
      }
    } catch {
      fail({ code: "failed" });
    }
  }, [stop]);

  return { rewrite, start, stop, restore };
}
