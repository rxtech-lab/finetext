import { z } from "zod";
import { locales } from "@/lib/locales";
import { MAX_CHARACTERS, type RewriteEvent, type RewriteFailure } from "@/lib/rewrite/contracts";
import { rewriteLoop, type Engine } from "@/lib/rewrite/loop";
import { flowcyEngine, gatewayEngine, RewriteError } from "@/lib/rewrite/models";
import { findPreset } from "@/lib/rewrite/presets";
import { admit, clientAddress, networkScope, passesTurnstile, turnstileSiteKey } from "@/lib/rewrite/quota";
import { hasFlowcyPlan } from "@/lib/rewrite/subscription";
import { accessToken, isHuman, rememberHuman, visitorId } from "@/lib/rewrite/session";

export const maxDuration = 300;
const headers = { "Cache-Control": "private, no-store" };
const statuses: Record<RewriteFailure, number> = {
  signin: 401, plan: 402, limit: 429, challenge: 403, busy: 429, invalid: 400, failed: 503,
};
const refuse = (code: RewriteFailure, extra?: object) =>
  Response.json({ code, ...extra }, { status: statuses[code], headers });

const schema = z.object({
  text: z.string().trim().min(1).max(MAX_CHARACTERS),
  preset: z.string().max(60),
  locale: z.enum(locales),
  turnstile: z.string().max(4096).optional(),
});

function sameOrigin(request: Request) {
  const origin = request.headers.get("origin");
  const host = request.headers.get("x-forwarded-host") ?? request.headers.get("host");
  return !!origin && URL.canParse(origin) && new URL(origin).host === host;
}

/** Streams a rewrite as newline-delimited RewriteEvent objects. Refusals before it starts are plain JSON. */
export async function POST(request: Request) {
  const parsed = schema.safeParse(await request.json().catch(() => null));
  const preset = parsed.success ? findPreset(parsed.data.preset) : undefined;
  if (!parsed.success || !preset || !sameOrigin(request)) return refuse("invalid");
  const { text, locale, turnstile } = parsed.data;

  const stop = new AbortController();
  const signal = AbortSignal.any([request.signal, stop.signal, AbortSignal.timeout(280_000)]);
  let engine: Engine;
  let refund: (() => Promise<unknown>) | undefined;
  try {
    const token = await accessToken();
    if (token && await hasFlowcyPlan(token, signal)) {
      engine = flowcyEngine(token, signal);
    } else {
      const address = clientAddress(request.headers);
      const network = networkScope(address);
      let human = await isHuman(network);
      if (!human && turnstile && turnstileSiteKey() && (await passesTurnstile(turnstile, address))) {
        await rememberHuman(network);
        human = true;
      }
      const admission = await admit((await visitorId(true))!, network, human);
      const siteKey = admission.status === "challenge" && turnstileSiteKey();
      if (siteKey) return refuse("challenge", { siteKey });
      if (admission.status !== "ok") {
        if (admission.status === "challenge") return refuse("busy");
        return refuse(token ? "plan" : "signin");
      }
      engine = gatewayEngine(signal);
      refund = admission.refund;
    }
  } catch (error) {
    if (error instanceof RewriteError) return refuse(error.code);
    console.error("Rewrite admission failed:", error instanceof Error ? error.name : "unknown error");
    return refuse("failed");
  }

  const encoder = new TextEncoder();
  const body = new ReadableStream<Uint8Array>({
    async start(controller) {
      const send = (event: RewriteEvent) => controller.enqueue(encoder.encode(JSON.stringify(event) + "\n"));
      let drafted = false;
      try {
        for await (const event of rewriteLoop({ text, preset, locale, engine })) {
          drafted ||= event.type === "draft";
          send(event);
        }
      } catch (error) {
        // A visitor who leaves midway still used the rewrite. A failure on our side gives it back.
        if (!drafted && !request.signal.aborted && !stop.signal.aborted) await refund?.().catch(() => {});
        // The message can quote the draft, so only its type is logged.
        console.error("Rewrite failed:", error instanceof RewriteError ? error.code : (error as Error)?.name);
        try { send({ type: "error", code: error instanceof RewriteError ? error.code : "failed" }); } catch { /* Already closed. */ }
      }
      try { controller.close(); } catch { /* Already closed. */ }
    },
    cancel() { stop.abort(); },
  });
  return new Response(body, {
    headers: { ...headers, "Content-Type": "application/x-ndjson; charset=utf-8", "X-Accel-Buffering": "no" },
  });
}
