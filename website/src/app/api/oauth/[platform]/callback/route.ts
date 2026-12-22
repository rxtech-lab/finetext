import { NextRequest, NextResponse } from "next/server";
import { isBrokerPlatform } from "@/lib/oauth-platforms";

export const dynamic = "force-dynamic";

/**
 * Stateless OAuth callback bounce: receives HTTPS redirect from Meta, LinkedIn, or TikTok
 * and immediately forwards `code` + `state` (never tokens) to the macOS app custom URL scheme.
 */
export async function GET(
  request: NextRequest,
  context: { params: Promise<{ platform: string }> },
) {
  const { platform } = await context.params;
  if (!isBrokerPlatform(platform)) {
    return NextResponse.json({ error: `Unsupported OAuth broker platform: ${platform}` }, { status: 400 });
  }

  const sp = request.nextUrl.searchParams;
  const appRedirect = new URL("finetext://oauth-callback");
  appRedirect.searchParams.set("platform", platform);

  for (const key of ["code", "state", "error", "error_description"]) {
    const val = sp.get(key);
    if (val) appRedirect.searchParams.set(key, val);
  }

  return NextResponse.redirect(appRedirect.toString());
}
