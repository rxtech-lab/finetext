import { NextRequest, NextResponse } from "next/server";
import { isBrokerPlatform, refreshPlatformToken } from "@/lib/oauth-platforms";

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
      refreshToken?: string | null;
      accessToken?: string | null;
    };

    const result = await refreshPlatformToken({
      platform,
      refreshToken: body.refreshToken,
      accessToken: body.accessToken,
    });

    return NextResponse.json(result);
  } catch (err) {
    const message = err instanceof Error ? err.message : "OAuth token refresh failed";
    return NextResponse.json({ error: message }, { status: 502 });
  }
}
