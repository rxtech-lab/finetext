import { NextRequest, NextResponse } from "next/server";
import { exchangeAuthorizationCode, isBrokerPlatform } from "@/lib/oauth-platforms";

export const dynamic = "force-dynamic";

export async function POST(
  request: NextRequest,
  context: { params: Promise<{ platform: string }> },
) {
  const { platform } = await context.params;
  if (!isBrokerPlatform(platform)) {
    return NextResponse.json({ error: `Unsupported OAuth broker platform: ${platform}` }, { status: 400 });
  }

  try {
    const body = (await request.json()) as {
      code?: string;
      codeVerifier?: string;
      grantPublishing?: boolean;
      grantAnalytics?: boolean;
    };

    if (!body.code) {
      return NextResponse.json({ error: "Missing authorization code." }, { status: 400 });
    }

    const result = await exchangeAuthorizationCode({
      platform,
      requestOrigin: request.nextUrl.origin,
      code: body.code,
      codeVerifier: body.codeVerifier || "",
      grantPublishing: body.grantPublishing ?? true,
      grantAnalytics: body.grantAnalytics ?? true,
    });

    return NextResponse.json(result);
  } catch (err) {
    const message = err instanceof Error ? err.message : "OAuth token exchange failed";
    return NextResponse.json({ error: message }, { status: 502 });
  }
}
