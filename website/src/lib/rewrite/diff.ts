/** Word diff between the visitor's text and the draft on screen, cheap enough to rerun while it streams. */
export type WordKind = "same" | "removed" | "added" | "changed";
export type Word = { key: string; text: string; kind: WordKind; /** A kept word as the visitor typed it, since spacing can differ. */ source?: string; /** Not reached by the current pass yet. */ waiting?: boolean };
/** `ids` keep a word's element stable between updates, so only real changes animate. */
export type Draft = { words: string[]; ids: string[]; written: number };

// Scripts without spaces are compared by character. Trailing spaces stay with their word.
const pattern = /\n+|(?:[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}]|[\p{L}\p{M}\p{N}](?:(?![\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}])[\p{L}\p{M}\p{N}'’])*|[^\s])[^\S\n]*/gu;
export const splitWords = (text: string): string[] => text.trim().match(pattern) ?? [];

type Run = { kind: "same" | "edit"; from: [number, number]; to: [number, number] };

function matches(a: string[], b: string[]): [number, number][] {
  let start = 0;
  while (start < a.length && start < b.length && a[start] === b[start]) start++;
  let tail = 0;
  while (tail < a.length - start && tail < b.length - start && a[a.length - 1 - tail] === b[b.length - 1 - tail]) tail++;
  const rows = a.length - start - tail, columns = b.length - start - tail, width = columns + 1;
  const lengths = new Uint16Array((rows + 1) * width);
  for (let i = rows - 1; i >= 0; i--) {
    for (let j = columns - 1; j >= 0; j--) {
      lengths[i * width + j] = a[start + i] === b[start + j]
        ? lengths[(i + 1) * width + j + 1] + 1
        : Math.max(lengths[(i + 1) * width + j], lengths[i * width + j + 1]);
    }
  }
  const pairs: [number, number][] = Array.from({ length: start }, (_, i) => [i, i]);
  for (let i = 0, j = 0; i < rows && j < columns;) {
    if (a[start + i] === b[start + j]) pairs.push([start + i++, start + j++]);
    else if (lengths[(i + 1) * width + j] >= lengths[i * width + j + 1]) i++;
    else j++;
  }
  for (let i = tail; i > 0; i--) pairs.push([a.length - i, b.length - i]);
  return pairs;
}

function runs(a: string[], b: string[]): Run[] {
  const result: Run[] = [];
  let i = 0, j = 0;
  for (const [x, y] of [...matches(a, b), [a.length, b.length]]) {
    if (x > i || y > j) result.push({ kind: "edit", from: [i, x], to: [j, y] });
    if (x === a.length && y === b.length) break;
    const last = result[result.length - 1];
    if (last?.kind === "same") { last.from[1]++; last.to[1]++; } else result.push({ kind: "same", from: [x, x + 1], to: [y, y + 1] });
    i = x + 1; j = y + 1;
  }
  // A lone "the" or comma kept between two rewritten phrases reads as noise, so it joins the edit.
  const size = (words: string[], [from, to]: [number, number]) => words.slice(from, to).join("").length;
  for (let k = 1; k < result.length - 1;) {
    const [before, middle, after] = [result[k - 1], result[k], result[k + 1]];
    const length = size(a, middle.from);
    const weak = middle.kind === "same" && before.kind === "edit" && after.kind === "edit"
      && !a.slice(...middle.from).some((word) => word.startsWith("\n"))
      && length <= Math.max(size(a, before.from), size(b, before.to))
      && length <= Math.max(size(a, after.from), size(b, after.to))
      && middle.from[1] - middle.from[0] <= 2;
    if (!weak) { k++; continue; }
    result.splice(k - 1, 3, { kind: "edit", from: [before.from[0], after.from[1]], to: [before.to[0], after.to[1]] });
    k = Math.max(1, k - 1);
  }
  return result;
}

export function compareWords(original: string[], draft: Draft): Word[] {
  const key = (word: string) => word.trim() || "\n";
  const { words, ids, written } = draft;
  return runs(original.map(key), words.map(key)).flatMap(({ kind, from, to }): Word[] => {
    const next = (kindOfWord: WordKind) => words.slice(...to).map((text, offset) => {
      const index = to[0] + offset;
      return {
        key: kindOfWord === "same" ? `o${from[0] + offset}` : ids[index],
        text, kind: kindOfWord, ...(kindOfWord === "same" ? { source: original[from[0] + offset] } : {}), ...(index >= written ? { waiting: true } : {}),
      };
    });
    if (kind === "same") return next("same");
    const removed = original.slice(...from).map((text, offset): Word => ({ key: `o${from[0] + offset}`, text, kind: "removed" }));
    return [...removed, ...next(removed.length ? "changed" : "added")];
  });
}

/** The current pass sweeps over the previous draft: words written so far, then what it hasn't reached. */
export function sweep(previous: Draft, words: string[], written: number, pass: number, complete: boolean): Draft {
  const count = Math.min(written, words.length);
  const finished = complete && count === words.length;
  return {
    words: [...words.slice(0, count), ...(finished ? [] : previous.words.slice(count))],
    ids: [...words.slice(0, count).map((_, index) => `p${pass}-${index}`), ...(finished ? [] : previous.ids.slice(count))],
    written: count,
  };
}

export const wholeDraft = (text: string, pass: number): Draft => {
  const words = splitWords(text);
  return { words, ids: words.map((_, index) => `p${pass}-${index}`), written: words.length };
};
