import type { Messages } from "../messages";
import { check, icon, platforms, type IconName } from "./icons";
import { clamp, colors, mix, pop, settle, smooth, span, type Painter, type Word } from "./painter";

export const chapterKinds = ["write", "check", "flow", "video", "publish", "insights"] as const;
export type ChapterKind = (typeof chapterKinds)[number];

type Copy = Messages["motion"];
type Scene = {
  /** Seconds before the scene loops. */
  length: number;
  /** The moment shown when motion is paused or reduced. */
  still: number;
  draw: (p: Painter, t: number, copy: Copy) => void;
};

const art = "/lakeside.webp";

/** Approximates a blurred shadow, which the surface can't draw, with faint rings that grow outward. */
function shadow(p: Painter, x: number, y: number, width: number, height: number, radius: number, { reach = 22, strength = .2, magic = false } = {}) {
  const rings = Math.max(4, Math.round(reach / 2.5));
  for (let i = 0; i < rings; i++) {
    const spread = reach * (i / (rings - 1) - .45);
    p.rect({ x: x - spread, y: y - spread + reach * .6, width: width + spread * 2, height: height + spread * 2 }, colors.shadow,
      Math.max(4, radius + spread), { opacity: strength / rings, magicId: magic ? `shadow-${i}` : undefined });
  }
}

/** A floating panel. Its magic IDs let one scene's window glide into the next. */
function panel(p: Painter, x: number, y: number, width: number, height: number, { radius = 20, magic = false, color = colors.paper } = {}) {
  shadow(p, x, y, width, height, radius, { magic });
  p.rect({ x, y, width, height }, color, radius, { magicId: magic ? "window" : undefined });
}

function label(p: Painter, name: IconName, value: string, x: number, y: number, color = colors.accent) {
  p.image(icon(name, color), { x, y: y - 1, width: 23, height: 23 });
  p.text(value, x + 31, y, { size: 17, weight: 650, color });
}

function tick(p: Painter, x: number, y: number, size: number, progress: number) {
  p.group({ scale: progress, origin: [x + size / 2, y + size / 2], opacity: clamp(progress * 2) }, () =>
    p.image(check, { x, y, width: size, height: size }));
}

function lines(words: Word[]) {
  const result: string[] = [];
  for (const { line, text } of words) result[line] = (result[line] ?? "") + text;
  return result;
}

/** Shows the first part of the text, as if someone were typing it. */
function typed(p: Painter, value: string, x: number, y: number, width: number, size: number, progress: number, caret: boolean) {
  let left = Math.round([...value].length * progress);
  let end = { x, y };
  lines(p.wrap(value, width, size)).forEach((line, i) => {
    const shown = [...line].slice(0, Math.max(0, left)).join("");
    if (!shown) return;
    left -= [...line].length;
    p.text(shown, x, y + i * size * 1.42, { size });
    end = { x: x + p.width(shown, size), y: y + i * size * 1.42 };
  });
  if (caret) p.rect({ x: end.x + 2, y: end.y + 2, width: 2.5, height: size * 1.12 }, colors.coral, 1);
}

/** Lifts each word into place in reading order. */
function flowing(p: Painter, value: string, x: number, y: number, width: number, size: number, t: number, start: number, duration: number, color?: string) {
  const words = p.wrap(value, width, size);
  words.forEach((word, i) => {
    const progress = settle(t, start + i / words.length * duration, .5);
    p.text(word.text, x + word.x, y + word.line * size * 1.42 + 12 * (1 - progress), { size, color, opacity: progress });
  });
}

const write: Scene = {
  length: 9, still: 7.5,
  draw(p, t, copy) {
    panel(p, 34, 34, 480, 184, { magic: true });
    p.text(copy.original, 60, 56, { size: 17, weight: 650, color: colors.muted });
    typed(p, copy.draft, 60, 90, 430, 23, span(t, .4, 1.9), t < 2.7 && (t < 2.3 || t % .5 < .3));

    const second = settle(t, 2.5, .7);
    p.group({ y: 46 * (1 - second), opacity: second }, () => {
      panel(p, 76, 200, 490, 190, { color: colors.mist });
      label(p, "rewrite", copy.platform, 100, 222);
      flowing(p, copy.result, 101, 258, 440, 23, t, 2.9, 1.5);
    });

    const third = settle(t, 4.9, .7);
    p.group({ y: 46 * (1 - third), opacity: third }, () => {
      panel(p, 34, 380, 484, 122);
      label(p, "translate", copy.translationLabel, 58, 398);
      flowing(p, copy.translation, 59, 431, 446, 19, t, 5.2, 1.1);
    });
  },
};

const review: Scene = {
  length: 8.5, still: 7,
  draw(p, t, copy) {
    panel(p, 30, 34, 540, 192, { magic: true });
    p.text(copy.original, 58, 56, { size: 17, weight: 650, color: colors.muted });
    const fixes = [2.6, 5.1], found = [.8, 3.3];
    const size = 29;

    copy.checks.forEach(({ before, wrong, right, after }, i) => {
      const y = 97 + i * 58, x = 58, pad = 4;
      const marked = smooth(t, found[i], .45), fixed = smooth(t, fixes[i], .5);
      const start = x + p.width(before, size) + pad * marked;
      const width = mix(p.width(wrong, size), p.width(right, size, 600), fixed);
      const box = { x: start - pad, y: y - 1, width: (width + pad * 2) * marked, height: size * 1.36 };
      p.text(before, x, y, { size });
      p.rect(box, i ? "#f9e2ae" : "#f8cfbd", 7, { opacity: 1 - fixed });
      p.rect(box, "#cfe5d3", 7, { opacity: fixed });
      p.text(wrong, start, y - 9 * fixed, { size, opacity: 1 - fixed });
      p.text(right, start, y + 9 * (1 - fixed), { size, opacity: fixed, weight: 600, color: colors.accent });
      p.text(after, start + width + (pad + 1) * marked, y, { size });
    });

    copy.checks.forEach(({ name, wrong, right, note }, i) => {
      const enter = settle(t, found[i] + .35, .6), x = i ? 150 : 30, y = 250 + i * 130;
      p.group({ y: 40 * (1 - enter), opacity: enter }, () => {
        panel(p, x, y, 420, 118, { radius: 18 });
        label(p, i ? "web" : "rewrite", name, x + 22, y + 18, i ? "#8a6412" : "#a8472a");
        const from = p.width(wrong, 21, 500);
        p.text(wrong, x + 23, y + 48, { size: 21, color: colors.muted });
        p.text("→", x + 33 + from, y + 48, { size: 21, color: colors.muted });
        p.text(right, x + 64 + from, y + 48, { size: 21, weight: 650 });
        p.text(note, x + 23, y + 81, { size: 16, color: colors.muted });
        tick(p, x + 366, y + 42, 34, pop(t, fixes[i]));
      });
    });
  },
};

const flow: Scene = {
  length: 8, still: 6.8,
  draw(p, t, copy) {
    panel(p, 16, 26, 568, 470, { magic: true });
    p.text(copy.flowTitle, 42, 48, { size: 20, weight: 650 });
    const steps: { name: IconName; title: string; color: string; runs: [number, number] }[] = [
      { name: "rewrite", title: copy.steps[0], color: colors.accent, runs: [1.9, .9] },
      { name: "translate", title: copy.steps[1], color: "#3d6fb4", runs: [2.2, 1.2] },
      { name: "image", title: copy.steps[2], color: "#b85d38", runs: [2.5, 1.6] },
      { name: "video", title: copy.steps[3], color: "#76589a", runs: [2.8, 2] },
    ];
    const top = 88, gap = 98, middle = top + 43 + gap * 1.5;

    steps.forEach(({ color, runs: [start, duration] }, i) => {
      const y = top + 43 + i * gap;
      p.curve([146, middle], [222, y], smooth(t, .6 + i * .12, .6), colors.line, 4);
      p.curve([146, middle], [222, y], smooth(t, start - .4, .5), color, 4);
      p.curve([378, y], [450, middle], smooth(t, 1 + i * .12, .6), colors.line, 4);
      p.curve([378, y], [450, middle], smooth(t, start + duration, .5), color, 4);
    });

    const node = (x: number, y: number, width: number, height: number, name: IconName, title: string, color: string) => {
      shadow(p, x, y, width, height, 16, { reach: 10, strength: .12 });
      p.rect({ x: x - 1.5, y: y - 1.5, width: width + 3, height: height + 3 }, colors.line, 17);
      p.rect({ x, y, width, height }, colors.paper, 16);
      p.image(icon(name, color), { x: x + width / 2 - 14, y: y + 14, width: 28, height: 28 });
      p.text(title, x + width / 2, y + 48, { size: 17, weight: 600, align: "center" });
    };
    const enter = (at: number, center: [number, number], draw: () => void) => {
      const progress = pop(t, at);
      p.group({ scale: mix(.7, 1, progress), origin: center, opacity: clamp(progress * 1.6) }, draw);
    };

    enter(.3, [88, middle], () => node(30, middle - 43, 116, 86, "draft", copy.steps[4], colors.ink));
    steps.forEach(({ name, title, color, runs: [start, duration] }, i) => {
      const y = top + i * gap, done = span(t, start, duration);
      enter(.8 + i * .12, [300, y + 43], () => {
        node(222, y, 156, 86, name, title, color);
        if (done > 0 && done < 1) {
          p.rect({ x: 242, y: y + 75, width: 116, height: 4 }, colors.line, 2);
          p.rect({ x: 242, y: y + 75, width: 116 * smooth(done, 0, 1), height: 4 }, color, 2);
        }
      });
      tick(p, 362, y - 12, 30, pop(t, start + duration));
    });
    enter(1.4, [510, middle], () => node(450, middle - 43, 120, 86, "post", copy.steps[5], colors.ink));
    tick(p, 554, middle - 57, 32, pop(t, 5.4));
  },
};

const video: Scene = {
  length: 9.5, still: 6.6,
  draw(p, t, copy) {
    panel(p, 30, 26, 540, 304, { magic: true, color: colors.night });
    // The camera drifts across the shore, then the requested edit brings the sailboat in early.
    const frame = { x: 42, y: 38, width: 516, height: 280 };
    const edit = smooth(t, 4.3, 1.1);
    const height = mix(330, 620, edit), width = height * 1859 / 846;
    p.image(art, {
      x: mix(frame.x - 20 - t * 14, frame.x + frame.width * .5 - width * .72, edit),
      y: mix(frame.y - 44, frame.y + frame.height * .5 - height * .73, edit), width, height,
    }, { clip: frame });

    const caption = (value: string, opacity: number) => {
      const w = p.width(value, 19, 550) + 32;
      p.rect({ x: 300 - w / 2, y: 268, width: w, height: 37 }, colors.night, 10, { opacity: opacity * .82 });
      p.text(value, 300, 274, { size: 19, weight: 550, color: "#ffffff", align: "center", opacity });
    };
    caption(copy.caption, smooth(t, .9, .35) * (1 - smooth(t, 6.9, .3)));
    caption(copy.translatedCaption, smooth(t, 7.2, .35));

    const rise = settle(t, .3, .7);
    p.group({ y: 40 * (1 - rise), opacity: rise }, () => {
      panel(p, 30, 346, 540, 146);
      const left = 84, total = 462;
      (["video", "voice", "captions"] as const).forEach((name, i) =>
        p.image(icon(name, colors.muted), { x: 48, y: 363 + i * 41, width: 24, height: 24 }));

      const cut = mix(.52, .24, edit), grow = smooth(t, .6, .9);
      const clips: [number, number, string][] = [[0, cut, "#7fa8d9"], [cut, .72, colors.coral], [.72, 1, "#8db596"]];
      clips.forEach(([from, to, color]) => p.rect({ x: left + from * total, y: 360, width: ((to - from) * total - 4) * grow, height: 30 }, color, 7));
      for (let i = 0; i < 46; i++) {
        const level = (.35 + .65 * Math.abs(Math.sin(i * 1.7) * Math.cos(i * .61))) * settle(t, .8 + i * .018, .4);
        p.rect({ x: left + i * 10.05, y: 416 - 13 * level, width: 5, height: 26 * level }, colors.accent, 2.5, { opacity: .75 });
      }
      [[0, .3], [.33, .64], [.67, .98]].forEach(([from, to], i) =>
        p.rect({ x: left + from * total, y: 444, width: (to - from) * total, height: 26 }, "#e4d7ee", 7, { opacity: smooth(t, 1.3 + i * .15, .4) }));
      const head = left + total * span(t, .8, 8.7);
      p.rect({ x: head - 1.5, y: 354, width: 3, height: 124 }, colors.ink, 1.5);
      p.rect({ x: head - 6, y: 350, width: 12, height: 12 }, colors.ink, 6);
    });

    const ask = pop(t, 2.9), w = p.width(copy.request, 19, 550) + 44;
    p.group({ scale: mix(.8, 1, ask), origin: [540, 502], opacity: clamp(ask * 1.6) }, () => {
      shadow(p, 540 - w, 476, w, 52, 24, { reach: 14 });
      p.rect({ x: 540 - w, y: 476, width: w, height: 52 }, colors.accent, 24);
      p.text(copy.request, 562 - w, 489, { size: 19, weight: 550, color: "#ffffff" });
    });
    tick(p, 522, 463, 30, pop(t, 5.4));
  },
};

const publish: Scene = {
  length: 8, still: 7,
  draw(p, t, copy) {
    panel(p, 120, 26, 360, 274, { magic: true });
    p.image(art, { x: 134, y: 40, width: 332, height: 166 }, { radius: 12, magicId: "art" });
    lines(p.wrap(copy.post, 324, 19)).forEach((line, i) => p.text(line, 138, 220 + i * 27, { size: 19 }));

    const tile = 84, gap = 24;
    platforms.forEach((logo, i) => {
      const top = i < 4, column = top ? i : i - 4, count = top ? 4 : 3;
      const x = 300 - (count * tile + (count - 1) * gap) / 2 + column * (tile + gap), y = top ? 342 : 448;
      const appear = pop(t, .4 + i * .08), leave = 1.5 + i * .36, travel = smooth(t, leave, .7), landed = pop(t, leave + .62);
      p.group({ scale: mix(.6, 1, appear) + .07 * Math.sin(Math.PI * span(t, leave + .55, .35)), origin: [x + tile / 2, y + tile / 2], opacity: clamp(appear * 1.6) }, () => {
        shadow(p, x, y, tile, tile, 24, { reach: 14 });
        p.rect({ x, y, width: tile, height: tile }, colors.paper, 24);
        p.image(logo, { x: x + 23, y: y + 23, width: 38, height: 38 });
      });
      // A small copy of the post arcs from the composer into each account.
      if (travel > 0 && travel < 1) {
        const size = mix(120, 34, travel), arc = Math.sin(Math.PI * travel) * 46 * Math.sign(x + tile / 2 - 300);
        const cx = mix(300, x + tile / 2, travel) + arc, cy = mix(190, y + tile / 2, travel);
        p.group({ opacity: Math.min(1, (1 - travel) * 5, travel * 6) }, () => {
          p.rect({ x: cx - size / 2 - 3, y: cy - size / 4 - 3, width: size + 6, height: size / 2 + 6 }, colors.paper, 8);
          p.image(art, { x: cx - size / 2, y: cy - size / 4, width: size, height: size / 2 }, { radius: 6 });
        });
      }
      tick(p, x + tile - 20, y - 10, 30, landed);
    });

    const done = pop(t, 4.9), w = p.width(copy.published, 18, 600) + 44;
    p.group({ scale: mix(.8, 1, done), origin: [300, 300], opacity: clamp(done * 1.6) }, () => {
      p.rect({ x: 300 - w / 2, y: 279, width: w, height: 42 }, colors.accent, 21);
      p.text(copy.published, 300, 288, { size: 18, weight: 600, color: "#ffffff", align: "center" });
    });
  },
};

const insights: Scene = {
  length: 8, still: 7,
  draw(p, t, copy) {
    panel(p, 30, 32, 540, 336, { magic: true });
    p.image(art, { x: 444, y: 56, width: 102, height: 68 }, { radius: 12, magicId: "art" });
    p.text(copy.views, 58, 50, { size: 18, weight: 600, color: colors.muted });
    p.text(Math.round(12480 * settle(t, .4, 2.6)).toLocaleString("en-US"), 56, 85, { size: 60, weight: 480, family: "serif" });

    [320, 270, 220].forEach(y => p.rect({ x: 58, y, width: 488, height: 1.5 }, colors.line));
    [.16, .27, .23, .42, .38, .64, 1].forEach((value, i) => {
      const height = 156 * value * settle(t, .5 + i * .16, .9);
      p.rect({ x: 64 + i * 70, y: 321 - height, width: 48, height }, i === 6 ? colors.coral : "#9cc3a8", 9);
      p.text(copy.days[i], 88 + i * 70, 329, { size: 15, color: colors.muted, align: "center" });
    });

    const rise = settle(t, 2.6, .7);
    p.group({ y: 46 * (1 - rise), opacity: rise }, () => {
      panel(p, 62, 386, 476, 140, { color: colors.mist });
      label(p, "report", copy.report, 86, 407);
      flowing(p, copy.finding, 87, 441, 428, 21, t, 3, 1.4);
    });
  },
};

export const scenes: Record<ChapterKind, Scene> = { write, check: review, flow, video, publish, insights };
