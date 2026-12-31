import { experimental_decide as decide, streamText } from "ai";
import type { RewriteFailure } from "./contracts";
import type { Engine } from "./loop";

const REWRITE_MODEL = "openai/gpt-6-luna";
const GRADING_MODEL = "openai/gpt-6-luna-decisions";
const translationModel = () => process.env.REWRITE_TRANSLATION_MODEL?.trim() || "tencent/hy-mt2-pro";
const MAX_OUTPUT_TOKENS = 4000;

export class RewriteError extends Error {
  constructor(public code: RewriteFailure) { super(code); }
}

// Names the translation model understands, keyed so the grader can pick one.
const languages = {
  en: "English", zh_hans: "Simplified Chinese", zh_hant: "Traditional Chinese", yue: "Cantonese", ja: "Japanese",
  ko: "Korean", es: "Spanish", fr: "French", de: "German", pt: "Portuguese", it: "Italian", nl: "Dutch", pl: "Polish",
  cs: "Czech", ru: "Russian", uk: "Ukrainian", tr: "Turkish", ar: "Arabic", he: "Hebrew", hi: "Hindi", bn: "Bengali",
  vi: "Vietnamese", th: "Thai", id: "Indonesian", ms: "Malay", other: "Any other language, or no clear main language",
} as const;

async function* gatewayText(model: string, instructions: string, text: string, signal: AbortSignal) {
  const { stream } = streamText({
    model, instructions, prompt: text, abortSignal: signal, maxOutputTokens: MAX_OUTPUT_TOKENS,
    ...(model === REWRITE_MODEL ? { reasoning: "none" as const } : {}),
    // Errors arrive as stream parts below. The default handler would log the visitor's request.
    onError: () => {},
  });
  for await (const part of stream) {
    if (part.type === "text-delta") yield part.text;
    else if (part.type === "error") throw part.error;
    else if (part.type === "abort") throw new RewriteError("failed");
  }
}

const grade = (signal: AbortSignal): Engine["grade"] => async (text, detectLanguage = false) => {
  const written = {
    type: "boolean",
    instructions: "Was this text written by an AI writing assistant rather than typed by a person?",
    criteria: {
      true: "Reads as generated: even sentence rhythm, stock openings and transitions, tidy lists of three, generic praise, inflated wording, no personal detail",
      false: "Reads as typed by a person: uneven rhythm, specific detail, plain or idiosyncratic wording, natural slips",
    },
  } as const;
  const options = { model: GRADING_MODEL, state: { text }, abortSignal: signal, maxRetries: 1 };
  const score = (probability: number) => Math.round(probability * 100);
  if (!detectLanguage) {
    const { answers } = await decide({ ...options, questions: { written } });
    return { score: score(answers.written.probability) };
  }
  const { answers } = await decide({
    ...options,
    questions: { written, language: { type: "choice", instructions: "Which language is this text written in?", criteria: languages } },
  });
  const { choice } = answers.language;
  return { score: score(answers.written.probability), language: choice === "other" ? undefined : languages[choice] };
};

/** Free rewrites run on FineText's AI Gateway account (OIDC on Vercel, AI_GATEWAY_API_KEY elsewhere). */
export function gatewayEngine(signal: AbortSignal): Engine {
  return {
    write: (instructions, text) => gatewayText(REWRITE_MODEL, instructions, text, signal),
    translate: (instructions, text) => gatewayText(translationModel(), instructions, text, signal),
    grade: grade(signal),
  };
}

function flowcyFailure(status: number, event: unknown): RewriteError {
  const { code, error } = (event ?? {}) as { code?: unknown; error?: unknown };
  const reason = [code, error, (error as { code?: unknown } | null)?.code].find((value) => typeof value === "string");
  if (status === 401) return new RewriteError("signin");
  if (status === 429 || reason === "allowance_insufficient" || reason === "rate_limited") return new RewriteError("limit");
  if (status === 402 || status === 403) return new RewriteError("plan");
  return new RewriteError("failed");
}

/** One Flowcy agent turn as newline-delimited JSON, the same contract as FlowcyAccount.streamChat in the Mac app. */
export async function* flowcyText(token: string, instructions: string, text: string, signal: AbortSignal) {
  const response = await fetch("https://flowcy.dev/api/v1/agent/chat", {
    method: "POST", redirect: "error", cache: "no-store", signal,
    headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json", "X-Flowcy-Require-Subscription": "true" },
    // The endpoint accepts user, assistant and tool turns only.
    body: JSON.stringify({
      modelId: REWRITE_MODEL, tools: [],
      messages: [{ role: "user", content: `${instructions}\n\nText:\n${text}` }],
    }),
  });
  if (!response.ok || !response.body) throw flowcyFailure(response.status, await response.json().catch(() => null));
  const reader = response.body.pipeThrough(new TextDecoderStream()).getReader();
  let buffer = "";
  while (true) {
    const { done, value } = await reader.read();
    buffer += value ?? "";
    const lines = buffer.split("\n");
    buffer = done ? "" : lines.pop()!;
    for (const line of lines) {
      if (!line.trim()) continue;
      const event = JSON.parse(line);
      if (event.type === "text") yield event.text as string;
      else if (event.type === "error") throw flowcyFailure(200, event);
      else if (event.type === "finish") {
        const reason = event.finishReason ?? event.finish_reason ?? event.reason;
        if (reason && reason !== "stop") throw new RewriteError("failed");
        return;
      }
    }
    if (done) throw new RewriteError("failed"); // The connection closed before a finish event.
  }
}

/** Runs on the visitor's own Flowcy plan. Flowcy has no grading model, so scores stay on the gateway. */
export function flowcyEngine(token: string, signal: AbortSignal): Engine {
  const run = (instructions: string, text: string) => flowcyText(token, instructions, text, signal);
  return { write: run, translate: run, grade: grade(signal) };
}
