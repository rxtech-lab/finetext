import { z } from "zod";
import { isBrokerPlatform } from "@/lib/oauth-platforms";
import { receiveCallback } from "@/lib/posts/accounts";

export async function GET(request: Request, context: { params: Promise<{ platform: string }> }) {
  const { platform } = await context.params;
  const query = new URL(request.url).searchParams;
  const state = query.get("state");
  if (!isBrokerPlatform(platform) || !state || !z.uuid().safeParse(state).success)
    return new Response(null, { status: 400 });
  const app = new URL("finetext://account-connected");
  app.searchParams.set("platform", platform);
  app.searchParams.set("state", state);
  const code = query.get("code");
  const ticket =
    code && code.length <= 16384 && !query.has("error")
      ? await receiveCallback(platform, state, code).catch(() => null)
      : null;
  if (ticket) app.searchParams.set("ticket", ticket);
  else app.searchParams.set("error", query.get("error") === "access_denied" ? "cancelled" : "failed");
  return new Response(null, {
    status: 302,
    headers: { Location: app.href, "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
  });
}
