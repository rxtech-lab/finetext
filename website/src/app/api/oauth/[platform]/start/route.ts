import { NextRequest, NextResponse } from "next/server";
import { buildAuthorizeURL, isBrokerPlatform } from "@/lib/oauth-platforms";

export const dynamic = "force-dynamic";

export async function GET(
  request: NextRequest,
  context: { params: Promise<{ platform: string }> },
) {
  const { platform } = await context.params;
  if (!isBrokerPlatform(platform)) {
    return NextResponse.json({ error: `Unsupported OAuth broker platform: ${platform}` }, { status: 400 });
  }

  const sp = request.nextUrl.searchParams;
  const state = sp.get("state") || "";
  const codeChallenge = sp.get("code_challenge") || "";
  const grantPublishing = sp.get("grant_publishing") !== "0";
  const grantAnalytics = sp.get("grant_analytics") !== "0";

  if (!state) {
    return NextResponse.json({ error: "Missing OAuth state parameter." }, { status: 400 });
  }

  try {
    const authorizeURL = buildAuthorizeURL({
      platform,
      requestOrigin: request.nextUrl.origin,
      state,
      codeChallenge,
      grantPublishing,
      grantAnalytics,
    });
    return NextResponse.redirect(authorizeURL);
  } catch (err) {
    const message = err instanceof Error ? err.message : "OAuth start failed";
    const appRedirect = new URL("finetext://oauth-callback");
    appRedirect.searchParams.set("platform", platform);
    appRedirect.searchParams.set("state", state);
    appRedirect.searchParams.set("error", "configuration_error");
    appRedirect.searchParams.set("error_description", message);
    return NextResponse.redirect(appRedirect.toString());
  }
}
