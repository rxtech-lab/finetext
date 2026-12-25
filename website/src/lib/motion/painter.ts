import type { Layer } from "@motionswift/wasm";

/** MotionSwift's surface also honors `clipRect`, which its published types leave out. */
export type SceneLayer = Layer & { clipRect?: [number, number, number, number] };

/** Scenes are drawn in these units and scaled to the canvas resolution. */
export const stage = { width: 600, height: 560, fps: 60 };

export const colors = {
  ink: "#19382e", muted: "#53675d", accent: "#195542", paper: "#fffefb", mist: "#edf3ea", line: "#dbe0d6",
  sky: "#5b8fd6", coral: "#ef8f68", gold: "#f4c866", night: "#10231d", shadow: "#123050",
};

const families = {
  sans: '"DM Sans Variable", "PingFang SC", "PingFang TC", "Microsoft JhengHei", sans-serif',
  serif: '"Newsreader Variable", "Songti SC", "Songti TC", "Noto Serif CJK SC", Georgia, serif',
};
type Family = keyof typeof families;
export const font = (size: number, weight = 500, family: Family = "sans") => `${weight} ${size}px ${families[family]}`;

export const clamp = (value: number) => Math.min(1, Math.max(0, value));
export const mix = (from: number, to: number, amount: number) => from + (to - from) * amount;
/** Linear progress of `t` through a window that starts at `start`. */
export const span = (t: number, start: number, duration: number) => clamp((t - start) / duration);
export const settle = (t: number, start: number, duration = .6) => 1 - (1 - span(t, start, duration)) ** 3;
export const smooth = (t: number, start: number, duration = .6) => {
  const p = span(t, start, duration);
  return p * p * (3 - 2 * p);
};
/** Overshoots slightly before resting at 1. */
export const pop = (t: number, start: number, duration = .45) => {
  const p = span(t, start, duration);
  return p === 0 ? 0 : 1 + 2.4 * (p - 1) ** 3 + 1.4 * (p - 1) ** 2;
};

export type Measure = (text: string, font: string) => number;
export type Word = { text: string; x: number; line: number };

type Box = { x: number; y: number; width: number; height: number };
type Look = { opacity?: number; magicId?: string };
type Group = { x?: number; y?: number; scale?: number; origin?: [number, number]; opacity?: number };
type TextLook = Look & { size: number; weight?: number; color?: string; family?: Family; align?: Layer["align"] };

export function createPainter(resolution: number, measure: Measure) {
  const layers: SceneLayer[] = [];
  let current = { x: 0, y: 0, scale: 1, opacity: 1 };

  function push(kind: Layer["kind"], name: string, x: number, y: number, look: Look, rest: Partial<SceneLayer>) {
    const opacity = current.opacity * (look.opacity ?? 1);
    if (opacity <= .001) return;
    layers.push({
      id: String(layers.length), name, kind, from: 0, duration: Number.MAX_SAFE_INTEGER, expressions: {},
      x: (current.x + x * current.scale) * resolution, y: (current.y + y * current.scale) * resolution,
      opacity, magicId: look.magicId, ...rest,
    });
  }
  const px = (value: number) => value * current.scale * resolution;

  function rect(box: Box, color: string, radius = 0, look: Look = {}) {
    if (box.width <= 0 || box.height <= 0) return;
    push("shape", "Shape", box.x, box.y, look, { width: px(box.width), height: px(box.height), radius: px(radius), color });
  }

  /** Moves, scales and fades everything drawn inside the callback. */
  function group({ x = 0, y = 0, scale = 1, origin = [0, 0], opacity = 1 }: Group, draw: () => void) {
    if (opacity <= .001 || scale <= .001) return;
    const parent = current;
    current = {
      x: parent.x + (x + origin[0] * (1 - scale)) * parent.scale,
      y: parent.y + (y + origin[1] * (1 - scale)) * parent.scale,
      scale: parent.scale * scale, opacity: parent.opacity * opacity,
    };
    draw();
    current = parent;
  }

  function text(value: string, x: number, y: number, { size, weight, family, color = colors.ink, align, ...look }: TextLook) {
    if (!value) return;
    push("text", value, x, y, look, { text: value, color, align, fontSize: px(size), font: font(px(size), weight, family) });
  }

  function image(src: string, box: Box, { radius = 0, clip, ...look }: Look & { radius?: number; clip?: Box } = {}) {
    push("image", src.startsWith("data:") ? "Icon" : src, box.x, box.y, look, {
      src, width: px(box.width), height: px(box.height), radius: px(radius), fit: "cover",
      clipRect: clip && [
        (current.x + clip.x * current.scale) * resolution, (current.y + clip.y * current.scale) * resolution,
        px(clip.width), px(clip.height),
      ],
    });
  }

  /** Strokes the first `progress` of a cubic curve as a ribbon, because the surface only fills polygons. */
  function curve(from: [number, number], to: [number, number], progress: number, color: string, thickness = 3, look: Look = {}) {
    if (progress <= 0) return;
    const steps = 24, bend = (to[0] - from[0]) / 2;
    const upper: [number, number][] = [], lower: [number, number][] = [];
    for (let i = 0; i <= steps; i++) {
      const p = i / steps * progress, q = 1 - p;
      const x = from[0] + bend * (3 * q * q * p + 3 * q * p * p + 2 * p ** 3);
      const y = mix(from[1], to[1], 3 * q * p * p + p ** 3);
      const dx = 3 * bend * (q * q + p * p), dy = 6 * q * p * (to[1] - from[1]);
      const length = Math.hypot(dx, dy) || 1;
      const nx = -dy / length * thickness / 2, ny = dx / length * thickness / 2;
      upper.push([px(x + nx), px(y + ny)]);
      lower.unshift([px(x - nx), px(y - ny)]);
    }
    push("shape", "Curve", 0, 0, look, { points: [...upper, ...lower], color });
  }

  const width = (value: string, size: number, weight?: number, family?: Family) => measure(value, font(size, weight, family));

  /** Breaks text into positioned words. Chinese and Japanese may break between any two characters. */
  function wrap(value: string, maxWidth: number, size: number, weight?: number, family?: Family): Word[] {
    const tokens = value.match(/[\p{Script=Latin}\p{N}’'.,:!?-]+\s*|\s+|.[，。、？！」』]*/gu) ?? [];
    const words: Word[] = [];
    let x = 0, line = 0;
    for (const token of tokens) {
      if (x > 0 && x + width(token.trimEnd(), size, weight, family) > maxWidth) { x = 0; line++; }
      words.push({ text: token, x, line });
      x += width(token, size, weight, family);
    }
    return words;
  }

  return { layers, rect, group, text, image, curve, width, wrap };
}
export type Painter = ReturnType<typeof createPainter>;
