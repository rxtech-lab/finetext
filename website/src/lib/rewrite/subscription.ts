import { z } from "zod";
import { RewriteError } from "./models";

const subscription = z.object({ tier: z.enum(["free", "plus", "pro"]), status: z.string().min(1) });

/** Check the signed-in account before touching any visitor or network quota.
 * A billing outage must never silently spend a subscriber's free rewrites. */
export async function hasFlowcyPlan(token: string | null, signal?: AbortSignal) {
  if (!token) return false;
  const timeout = AbortSignal.timeout(10_000);
  const response = await fetch("https://flowcy.dev/api/v1/subscriptions", {
    headers: { Authorization: `Bearer ${token}` },
    redirect: "error", cache: "no-store", signal: signal ? AbortSignal.any([signal, timeout]) : timeout,
  });
  if (response.status === 401) throw new RewriteError("signin");
  if (!response.ok) throw new RewriteError("failed");
  const plan = subscription.safeParse(await response.json());
  if (!plan.success) throw new RewriteError("failed");
  return plan.data.tier !== "free" && ["active", "trialing"].includes(plan.data.status);
}
