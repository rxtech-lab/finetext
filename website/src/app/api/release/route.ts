import { getLatestRelease } from "@/lib/releases";

export const dynamic = "force-dynamic";

export async function GET() {
  const release = await getLatestRelease();
  return Response.json(
    { release },
    {
      headers: {
        "Cache-Control": release
          ? "public, max-age=60, s-maxage=300, stale-while-revalidate=3600"
          : "no-store",
      },
    },
  );
}
