import { createHmac } from "node:crypto";
import { required } from "../posts/billing";
import { sql } from "../posts/storage";
import { FREE_REWRITES } from "./contracts";

// Counters share the provider_usage table with the analytics quotas.
const PROVIDER = "web_rewrite";
/** Free rewrites one network can start in a day before every further one needs a human check, and the hard stop. */
const NETWORK_CHECK = 15;
const NETWORK_LIMIT = 60;
const BURST_LIMIT = 5;

async function used(scope: string, window: string) {
  const [row] = await sql<{ used: number }>`select used from provider_usage
    where provider=${PROVIDER} and scope=${scope} and window_key=${window}`;
  return row?.used ?? 0;
}
async function take(scope: string, window: string, limit: number) {
  const [row] = await sql`insert into provider_usage(provider,scope,window_key,used) values(${PROVIDER},${scope},${window},1)
    on conflict(provider,scope,window_key) do update set used=provider_usage.used+1
    where provider_usage.used<${limit} returning used`;
  return !!row;
}
const giveBack = (scope: string, window: string) => sql`update provider_usage set used=max(0,used-1)
  where provider=${PROVIDER} and scope=${scope} and window_key=${window}`;

export function clientAddress(headers: Headers): string {
  // Trust only the header that the current host sets itself. The others can be forged by the client.
  const address = process.env.VERCEL
    ? headers.get("x-real-ip")
    : headers.get("cf-connecting-ip") ?? (process.env.NODE_ENV === "production" ? null : "local");
  if (!address) return "unknown";
  // One IPv6 customer usually controls a whole /64.
  return address.includes(":") ? address.split(":").slice(0, 4).join(":") : address;
}
/** Networks are stored as a keyed hash, never as an address. */
export const networkScope = (address: string) =>
  "net:" + createHmac("sha256", required("POST_TRACKING_KEY")).update(address).digest("base64url").slice(0, 32);

export const freeLeft = async (visitor: string) => Math.max(0, FREE_REWRITES - (await used(`visitor:${visitor}`, "total")));

/** Reserves one free rewrite. "spent" means the visitor has to continue with an account. */
export async function admit(visitor: string, network: string, human: boolean, now = new Date()):
  Promise<{ status: "ok"; refund: () => Promise<unknown> } | { status: "spent" | "challenge" }> {
  const scope = `visitor:${visitor}`;
  const day = now.toISOString().slice(0, 10);
  const minute = now.toISOString().slice(0, 16);
  if (!(await freeLeft(visitor))) return { status: "spent" };
  // Clearing cookies resets a visitor, so many free rewrites or a burst from one network look automated.
  const burst = !(await take(network, minute, BURST_LIMIT));
  if (!human && (burst || (await used(network, day)) >= NETWORK_CHECK)) return { status: "challenge" };
  if (!(await take(network, day, NETWORK_LIMIT))) return { status: "spent" };
  if (!(await take(scope, "total", FREE_REWRITES))) {
    await giveBack(network, day);
    return { status: "spent" };
  }
  return { status: "ok", refund: () => Promise.all([giveBack(scope, "total"), giveBack(network, day)]) };
}

export const turnstileSiteKey = () =>
  (process.env.TURNSTILE_SECRET_KEY?.trim() && process.env.TURNSTILE_SITE_KEY?.trim()) || null;

export async function passesTurnstile(token: string, address: string): Promise<boolean> {
  const response = await fetch("https://challenges.cloudflare.com/turnstile/v0/siteverify", {
    method: "POST", cache: "no-store", signal: AbortSignal.timeout(8000),
    body: new URLSearchParams({
      secret: required("TURNSTILE_SECRET_KEY"), response: token,
      ...(/^[\d.]+$/.test(address) ? { remoteip: address } : {}),
    }),
  });
  return response.ok && (await response.json()).success === true;
}
