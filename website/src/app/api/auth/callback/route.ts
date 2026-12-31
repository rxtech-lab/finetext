import { finishSignIn, pageURL } from "@/lib/rewrite/session";

export async function GET(request: Request) {
  const { ok, locale } = await finishSignIn(request);
  return new Response(null, {
    status: 302,
    headers: {
      Location: pageURL(request, locale, ok ? "done" : "failed"),
      "Cache-Control": "no-store", "Referrer-Policy": "no-referrer",
    },
  });
}
