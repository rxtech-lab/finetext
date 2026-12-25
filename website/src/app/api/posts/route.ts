import { PostError, subject } from "@/lib/posts/billing";
import { requestSchema } from "@/lib/posts/contracts";
import { execute, runDue } from "@/lib/posts/service";

export const maxDuration = 300;
const headers = { "Cache-Control": "private, no-store" };
export async function POST(request: Request) {
  try {
    const user = await subject(request);
    const parsed = requestSchema.safeParse(await request.json().catch(() => null));
    if (!parsed.success) throw new PostError(400, "Invalid post request.");
    return Response.json(await execute(user, parsed.data), { headers });
  } catch (error) {
    const known = error instanceof PostError;
    return Response.json(
      { error: known ? error.message : "FineText server unavailable." },
      { headers, status: known ? error.status : 503 },
    );
  }
}

export async function GET(request: Request) {
  if (
    !process.env.CRON_SECRET ||
    request.headers.get("authorization") !== "Bearer " + process.env.CRON_SECRET
  )
    return new Response(null, { status: 401 });
  return Response.json(await runDue(), { headers });
}
