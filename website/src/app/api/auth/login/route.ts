import { isLocale } from "@/lib/locales";
import { beginSignIn, pageURL } from "@/lib/rewrite/session";

export async function GET(request: Request) {
  const requested = new URL(request.url).searchParams.get("locale");
  const locale = isLocale(requested) ? requested : "en";
  const target = await beginSignIn(request, locale).catch(() => pageURL(request, locale, "failed"));
  return new Response(null, { status: 302, headers: { Location: target, "Cache-Control": "no-store" } });
}
