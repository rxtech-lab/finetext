import { createRemoteJWKSet, jwtVerify } from "jose";
import { z } from "zod";

export class PostError extends Error {
  public retryAfterSeconds?: number;
  public quotaExhausted?: boolean;

  constructor(
    public status: number,
    message: string,
    options?: { retryAfterSeconds?: number; quotaExhausted?: boolean },
  ) {
    super(message);
    this.retryAfterSeconds = options?.retryAfterSeconds;
    this.quotaExhausted = options?.quotaExhausted;
  }
}

export function required(name: string) {
  const value = process.env[name]?.trim();
  if (!value) throw new PostError(503, "FineText server configuration is incomplete.");
  return value;
}

export const issuer = "https://auth.rxlab.app";
const keys = createRemoteJWKSet(new URL(issuer + "/.well-known/jwks.json"));

const denied = () => new PostError(401, "Sign in to FineText with your Flowcy account.");
export async function subject(request: Request) {
  const token = request.headers.get("authorization")?.match(/^Bearer (\S+)$/i)?.[1];
  if (!token) throw denied();
  return verifyToken(token);
}

/** Checks a signed RxLab access token and that it was issued to FineText. */
export async function verifyToken(token: string) {
  const client = required("FLOWCY_OAUTH_CLIENT_ID");
  const { payload } = await jwtVerify(token, keys, {
    issuer,
    algorithms: ["RS256"],
    requiredClaims: ["exp", "sub"],
  }).catch(() => {
    throw denied();
  });
  if (!payload.sub || (payload.client_id ?? payload.azp) !== client) throw denied();
  return payload.sub;
}

const unit = () => process.env.RXSUBSCRIPTION_UNIT || "points";
export function prices() {
  function cost(name: string, fallback: number) {
    const price = Number(process.env["POST_POINTS_" + name]?.trim() || fallback);
    if (!Number.isSafeInteger(price) || price <= 0 || price > 1000000)
      throw new PostError(503, "Invalid server price.");
    return price;
  }
  return {
    analytics: cost("ANALYTICS", 1),
    text: cost("TEXT", 3),
    image: cost("IMAGE", 5),
    video: cost("VIDEO", 10),
    status: 0,
  };
}

async function rx(path: string, body?: object) {
  const key = required("RXSUBSCRIPTION_SECRET_KEY");
  const response = await fetch("https://subscription.rxlab.app/api/v1/" + path, {
    method: body ? "POST" : "GET",
    redirect: "error",
    cache: "no-store",
    headers: { "X-Api-Key": key, "Content-Type": "application/json" },
    body: body && JSON.stringify(body),
    signal: AbortSignal.timeout(12000),
  });
  const result = await response.json();
  if (!response.ok) {
    if (result.error === "insufficient_balance")
      throw new PostError(402, "Not enough points. Open Top Up to add points.");
    throw new PostError(503, "RxSubscription is unavailable. Please try again later.");
  }
  return result;
}

const pack = z.object({
  id: z.string(),
  name: z.string(),
  amount: z.number().int().positive(),
  unit: z.string().nullable(),
  eligible: z.boolean().nullable(),
  currency: z.string(),
  priceAmountCents: z.number().int(),
});
async function packs(user: string) {
  const catalog = await rx("catalog?platform=web&rxlabUserId=" + encodeURIComponent(user));
  return z
    .array(pack)
    .parse(catalog.topups)
    .filter((p) => p.unit === unit() && p.eligible);
}

export async function wallet(user: string) {
  const [topups, result] = await Promise.all([
    packs(user),
    rx("balances?rxlabUserId=" + encodeURIComponent(user)),
  ]);
  const balances = z
    .array(z.object({ unit: z.string(), available: z.number().int() }))
    .parse(result.balances);
  return { topups, balance: balances.find((b) => b.unit === unit())?.available ?? 0, prices: prices() };
}

export async function checkout(user: string, topupId: string) {
  if (!(await packs(user)).some((p) => p.id === topupId))
    throw new PostError(400, "This points pack is unavailable.");
  const { checkoutUrl } = await rx("checkout", { rxlabUserId: user, kind: "topup", topupId });
  const url = new URL(checkoutUrl);
  if (url.origin !== "https://checkout.stripe.com") throw new PostError(502, "Invalid checkout.");
  return { url: url.href };
}

export async function reserve(user: string, key: string, operation: string, amount: number) {
  const response = await rx("balances/reserve", {
    rxlabUserId: user,
    unit: unit(),
    amount,
    idempotencyKey: key,
    expiresInSeconds: 3600,
    description: "FineText " + operation,
  });
  return z.object({ reservationId: z.string().min(1), duplicate: z.boolean() }).parse(response);
}

export async function finish(reservation: string, amount: number) {
  const action = amount ? "settle" : "release";
  const idempotencyKey = "finetext:" + reservation + ":" + action;
  await rx(
    "balances/reservations/" + encodeURIComponent(reservation) + "/" + action,
    amount ? { idempotencyKey, amount, final: true } : { idempotencyKey },
  );
}
