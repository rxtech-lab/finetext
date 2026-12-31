import type { Locale } from "../locales";
import type { Preset } from "../presets";
import { MAX_ROUNDS, TARGET_SCORE, type RewriteEvent } from "./contracts";
import { fieldLabels, rewriteInstructions, translateInstructions } from "./prompt";

export type Engine = {
  write(instructions: string, text: string): AsyncIterable<string>;
  translate(instructions: string, text: string): AsyncIterable<string>;
  /** AI score from 0 to 100, plus the text's language when asked for it. */
  grade(text: string, detectLanguage?: boolean): Promise<{ score: number; language?: string }>;
};

/** Splits "Subject: …" style output so only the text travels through translation, not the labels. */
export function segments(text: string, labels: string[]): { label: string; body: string }[] {
  const result = [{ label: "", body: "" }];
  for (const line of text.split("\n")) {
    const label = labels.find((name) => line.startsWith(`${name}:`) || line.startsWith(`${name}：`));
    if (label) result.push({ label: `${label}: `, body: line.slice(label.length + 1).trimStart() });
    else result[result.length - 1].body += (result[result.length - 1].body ? "\n" : "") + line;
  }
  return result.map(({ label, body }) => ({ label, body: body.trim() })).filter(({ label, body }) => label || body);
}

/** A round trip can drop links and handles or outgrow a platform's limit. Such a draft never wins. */
export function acceptable(candidate: string, draft: string, limit?: number): boolean {
  const anchors = draft.match(/https?:\/\/[^\s)\]]+|[@#][\p{L}\p{N}_]+/gu) ?? [];
  if (!candidate.trim() || !anchors.every((anchor) => candidate.includes(anchor))) return false;
  return !limit || [...candidate].length <= Math.max(limit, [...draft].length);
}

/**
 * Rewrite with the preset, then repeat: translate the draft to another language and back, grade it,
 * and keep the best score. Mirrors HumanizationLoop in the Mac app, with a fixed number of rounds.
 */
export async function* rewriteLoop(input: {
  text: string; preset: Preset; locale: Locale; engine: Engine;
}): AsyncGenerator<RewriteEvent> {
  const { text, preset, locale, engine } = input;
  // Grading supports the result, so losing it never costs the visitor their rewrite.
  const grade = (value: string, detectLanguage = false): Promise<{ score: number | null; language?: string }> =>
    engine.grade(value, detectLanguage).catch(() => ({ score: null }));

  const source = grade(text, true);
  yield { type: "stage", stage: "rewrite", round: 0 };
  let current = "";
  for await (const delta of engine.write(rewriteInstructions(preset, locale), text)) {
    current += delta;
    yield { type: "delta", text: delta };
  }
  current = current.trim();
  if (!current) throw new Error("The model returned no text.");

  yield { type: "stage", stage: "score", round: 0 };
  const [original, first] = await Promise.all([source, grade(current)]);
  yield { type: "original", score: original.score };
  let best = { text: current, score: first.score, round: 0 };
  yield { type: "draft", round: 0, score: first.score, best: true };

  const language = original.language;
  // Round trips would undo a proofread or a Cantonese rewrite.
  const loops = language && preset.kind !== "grammar" && !preset.targetLanguage;
  const pivot = language === "Japanese" ? "English" : "Japanese";
  const labels = fieldLabels(preset, locale);
  try {
    for (let round = 1; loops && round <= MAX_ROUNDS; round++) {
      if (best.score === null || best.score <= TARGET_SCORE) break;
      yield { type: "stage", stage: "translate", round, language: pivot };
      const parts = await Promise.all(segments(current, labels).map(async ({ label, body }) => {
        let translated = "";
        if (body) for await (const delta of engine.translate(translateInstructions(language, pivot), body)) translated += delta;
        return { label, body: translated.trim() };
      }));

      yield { type: "stage", stage: "return", round, language };
      let candidate = "";
      for (const [index, { label, body }] of parts.entries()) {
        const lead = (index ? "\n\n" : "") + label;
        if (lead) { candidate += lead; yield { type: "delta", text: lead }; }
        if (!body) continue;
        for await (const delta of engine.translate(translateInstructions(pivot, language), body)) {
          candidate += delta;
          yield { type: "delta", text: delta };
        }
      }
      candidate = candidate.trim();

      yield { type: "stage", stage: "score", round };
      const usable = acceptable(candidate, best.text, preset.characterLimit);
      const { score } = usable ? await grade(candidate) : { score: null };
      const improved = score !== null && score < best.score;
      if (usable) current = candidate;
      if (improved) best = { text: candidate, score, round };
      yield { type: "draft", round, score, best: improved };
    }
  } catch {
    // Keep the finished rewrite when a later round fails.
  }
  yield { type: "done", ...best };
}
