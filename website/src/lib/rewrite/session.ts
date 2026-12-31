import { createHash, randomBytes, randomUUID } from "node:crypto";
import { cookies } from "next/headers";
import { decodeJwt } from "jose";
import { z } from "zod";
import { isLocale, type Locale } from "../locales";
import { issuer, required, verifyToken } from "../posts/billing";
import { RewriteError } from "./models";
import { seal, unseal } from "../posts/storage";

const SESSION = "finetext-session";
const OAUTH = "finetext-oauth";
const VISITOR = "finetext-visitor";
const HUMAN = "finetext-human";
const YEAR = 31_536_000;

const save = async (name: string, value: string, maxAge: number) => (await cookies()).set(name, value, {
  httpOnly: true, secure: process.env.NODE_ENV === "production", sameSite: "lax", path: "/", maxAge,
});
/** Sealed cookies are encrypted and authenticated. An altered or outdated one reads as missing. */
async function open<T>(name: string): Promise<T | null> {
  const value = (await cookies()).get(name)?.value;
  if (!value) return null;
  try { return unseal<T>("web", name, value); } catch { return null; }
}

// MARK: Visitors

/** Pass `create` from a route handler. The id isn't signed, because a forged one equals a cleared cookie. */
export async function visitorId(create = false): Promise<string | null> {
  const saved = (await cookies()).get(VISITOR)?.value;
  if (saved && z.uuid().safeParse(saved).success) return saved;
  if (!create) return null;
  const id = randomUUID();
  await save(VISITOR, id, YEAR);
  return id;
}

/** A passed check covers an hour on the same network, so visitors aren't asked every time. */
export const rememberHuman = (network: string) =>
  save(HUMAN, seal("web", HUMAN, { network, until: Date.now() + 3_600_000 }), 3600);
export async function isHuman(network: string): Promise<boolean> {
  const pass = await open<{ network: string; until: number }>(HUMAN);
  return !!pass && pass.network === network && pass.until > Date.now();
}

// MARK: RxLab sign-in

type Session = { access: string; refresh?: string; expires: number; name: string };
type Pending = { state: string; verifier: string; locale: Locale };

const redirectURI = (request: Request) => {
  const origin = process.env.NODE_ENV === "production"
    ? process.env.OAUTH_BROKER_PUBLIC_ORIGIN?.trim() || "https://finetext.app"
    : new URL(request.url).origin;
  return `${origin.replace(/\/$/, "")}/api/auth/callback`;
};
export const pageURL = (request: Request, locale: Locale, result: "done" | "failed") =>
  new URL(`/${locale}?signin=${result}`, redirectURI(request)).href;

export async function beginSignIn(request: Request, locale: Locale): Promise<string> {
  const pending: Pending = {
    state: randomBytes(32).toString("base64url"), verifier: randomBytes(32).toString("base64url"), locale,
  };
  await save(OAUTH, seal("web", OAUTH, pending), 600);
  const url = new URL("/api/oauth/authorize", issuer);
  url.search = new URLSearchParams({
    client_id: required("FLOWCY_OAUTH_CLIENT_ID"), response_type: "code", redirect_uri: redirectURI(request),
    scope: "openid read:profile read:email", state: pending.state, code_challenge_method: "S256",
    code_challenge: createHash("sha256").update(pending.verifier).digest("base64url"),
  }).toString();
  return url.href;
}

const tokens = z.object({
  access_token: z.string().min(1), refresh_token: z.string().optional(), id_token: z.string().optional(),
  expires_in: z.number().positive().default(3600),
});
async function requestTokens(body: Record<string, string>) {
  const secret = process.env.FLOWCY_OAUTH_CLIENT_SECRET?.trim();
  const response = await fetch(new URL("/api/oauth/token", issuer), {
    method: "POST", cache: "no-store", redirect: "error", signal: AbortSignal.timeout(12_000),
    body: new URLSearchParams({ ...body, client_id: required("FLOWCY_OAUTH_CLIENT_ID"), ...(secret ? { client_secret: secret } : {}) }),
  });
  if (!response.ok) throw new Error("RxLab sign-in was rejected.");
  const result = tokens.parse(await response.json());
  await verifyToken(result.access_token);
  return result;
}
async function store(result: z.infer<typeof tokens>, previous?: Session): Promise<Session> {
  const claims = result.id_token ? decodeJwt(result.id_token) : {};
  const name = [claims.name, claims.preferred_username, claims.email].find((value) => typeof value === "string" && value);
  const session: Session = {
    access: result.access_token, refresh: result.refresh_token ?? previous?.refresh,
    expires: Date.now() + result.expires_in * 1000, name: String(name ?? previous?.name ?? "RxLab").slice(0, 80),
  };
  await save(SESSION, seal("web", SESSION, session), 30 * 86_400);
  return session;
}

/** Completes sign-in and returns the locale to go back to. `ok` is false when RxLab or the visitor declined. */
export async function finishSignIn(request: Request): Promise<{ ok: boolean; locale: Locale }> {
  const pending = await open<Pending>(OAUTH);
  (await cookies()).delete(OAUTH);
  const locale = isLocale(pending?.locale) ? pending.locale : "en";
  const query = new URL(request.url).searchParams;
  const code = query.get("code");
  if (!pending || !code || query.get("state") !== pending.state) return { ok: false, locale };
  try {
    await store(await requestTokens({
      grant_type: "authorization_code", code, redirect_uri: redirectURI(request), code_verifier: pending.verifier,
    }));
    return { ok: true, locale };
  } catch {
    return { ok: false, locale };
  }
}

export const signedInName = async () => (await open<Session>(SESSION))?.name ?? null;
export const endSession = async () => { (await cookies()).delete(SESSION); };

/** A usable access token, refreshed when it is about to expire. Call it where cookies can be written. */
export async function accessToken(): Promise<string | null> {
  const session = await open<Session>(SESSION);
  if (!session) return null;
  if (session.expires > Date.now() + 60_000) return session.access;
  try {
    if (!session.refresh) throw new Error("Expired");
    return (await store(await requestTokens({ grant_type: "refresh_token", refresh_token: session.refresh }), session)).access;
  } catch {
    await endSession();
    throw new RewriteError("signin");
  }
}
