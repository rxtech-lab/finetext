"use client";

import type { Project, Renderer } from "@motionswift/wasm";
import { useEffect, useRef, useState } from "react";
import type { Messages } from "@/lib/messages";
import { createPainter, font, stage, type SceneLayer } from "@/lib/motion/painter";
import { scenes, type ChapterKind } from "@/lib/motion/scenes";

const transitionFrames = 34;

/** Draws the active chapter with MotionSwift's WebAssembly renderer on a transparent canvas. */
export function MotionStage({ kind, copy, playing, onReady }: {
  kind: ChapterKind; copy: Messages["motion"]; playing: boolean; onReady: (ready: boolean) => void;
}) {
  const canvas = useRef<HTMLCanvasElement>(null);
  const player = useRef<{ show: (kind: ChapterKind, playing: boolean) => void }>(null);
  const latest = useRef({ kind, playing });
  const [ready, setReady] = useState(false);

  useEffect(() => {
    const target = canvas.current!;
    const abort = new AbortController();
    const resolution = Math.min(2, Math.max(1, target.clientWidth / stage.width * devicePixelRatio));
    let renderer: Renderer | undefined, project: Project;
    let measure: (text: string, font: string) => number;
    let active = latest.current, elapsed = 0, previousTick: number | null = null, visible = false, drawing = false, request = 0;
    let shown: SceneLayer[] = [], leaving: SceneLayer[] = [], displayed = "";

    function compose(frame: number) {
      const painter = createPainter(resolution, measure);
      scenes[active.kind].draw(painter, frame / stage.fps, copy);
      return painter.layers;
    }

    function schedule() {
      if (renderer && visible && !drawing && !request) request = requestAnimationFrame(tick);
    }

    // Each frame is a revision of a two-scene project: the frame we are leaving, then the current
    // chapter. MotionSwift's magic move carries the shared window and photo across the cut.
    async function tick(now: number) {
      request = 0;
      if (active.playing && previousTick !== null) elapsed += Math.min(now - previousTick, 100);
      previousTick = now;
      const { length, still } = scenes[active.kind], duration = Math.round(length * stage.fps);
      let frame = active.playing ? Math.floor(elapsed * stage.fps / 1000) : Math.round(still * stage.fps);
      if (active.playing && frame >= duration) { frame = 0; elapsed = 0; leaving = shown; }
      const layers = compose(frame);
      const moving = active.playing && leaving.length > 0 && frame < transitionFrames;
      const signature = moving ? "" : JSON.stringify(layers);
      if (moving || signature !== displayed) {
        const scene = { composition: "Blank" as const, background: "#000000" };
        project = { ...project, revision: project.revision + 1, scenes: [
          { ...scene, id: "leaving", name: "Leaving", duration: 1, layers: moving ? leaving : [] },
          { ...scene, id: "current", name: active.kind, duration, layers,
            transition: { type: moving ? "magic-move" : "none", duration: transitionFrames } },
        ] };
        drawing = true;
        try {
          renderer!.applyRevision(project);
          await renderer!.renderFrame(target, 1 + Math.min(frame, duration - 1));
        } catch (error) {
          if (!abort.signal.aborted) fail(error);
          return;
        }
        drawing = false;
        if (abort.signal.aborted) return;
        shown = layers;
        displayed = signature;
        target.dataset.scene = active.kind;
        target.dataset.frame = String(frame);
        setReady(true);
        onReady(true);
      }
      if (active.playing) schedule();
    }

    function fail(error: unknown) {
      console.error("MotionSwift preview stopped:", error);
      abort.abort();
      setReady(false);
      onReady(false);
    }

    async function load() {
      const { loadProject } = await import("@motionswift/wasm");
      // Canvas text can't trigger font downloads, so request the subsets this locale needs.
      const sample = JSON.stringify(copy);
      await Promise.all([document.fonts.load(font(20), sample), document.fonts.load(font(20, 480, "serif"), "0123456789,")]);
      const context = document.createElement("canvas").getContext("2d")!;
      const widths = new Map<string, number>();
      measure = (text, font) => {
        const key = font + text;
        let width = widths.get(key);
        if (width === undefined) {
          context.font = font;
          widths.set(key, width = context.measureText(text).width);
        }
        return width;
      };
      project = {
        version: 1, id: "finetext", name: "FineText", fps: stage.fps, revision: 0, playhead: 0, assets: [], scenes: [],
        width: Math.round(stage.width * resolution), height: Math.round(stage.height * resolution),
      };
      renderer = await loadProject(project, { signal: abort.signal, transparentBackground: true });
      schedule();
    }

    player.current = {
      show(kind, playing) {
        if (kind !== active.kind) { elapsed = 0; leaving = shown; }
        else if (playing && !active.playing) elapsed = 0;
        active = { kind, playing };
        previousTick = null;
        schedule();
      },
    };

    let loading = false;
    const near = new IntersectionObserver(([entry]) => {
      if (!entry.isIntersecting || loading) return;
      loading = true;
      near.disconnect();
      load().catch(error => { if (!abort.signal.aborted) fail(error); });
    }, { rootMargin: "150px" });
    const inView = new IntersectionObserver(([entry]) => {
      visible = entry.isIntersecting;
      previousTick = null;
      schedule();
    });
    near.observe(target);
    inView.observe(target);
    return () => {
      abort.abort();
      cancelAnimationFrame(request);
      near.disconnect();
      inView.disconnect();
      player.current = null;
    };
  }, [copy, onReady]);

  useEffect(() => {
    latest.current = { kind, playing };
    player.current?.show(kind, playing);
  }, [kind, playing]);

  return <canvas ref={canvas} className="stage-canvas" data-ready={ready} aria-hidden="true"
    width={stage.width} height={stage.height} />;
}
