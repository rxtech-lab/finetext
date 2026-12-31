"use server";
import { FREE_REWRITES, type RewriteAccount } from "@/lib/rewrite/contracts";
import { freeLeft } from "@/lib/rewrite/quota";
import { hasFlowcyPlan } from "@/lib/rewrite/subscription";
import { accessToken, endSession, signedInName, visitorId } from "@/lib/rewrite/session";

/** What the composer shows under the text field. Null when the server can't tell. */
export async function rewriteAccount(): Promise<RewriteAccount | null> {
  try {
    const token = await accessToken();
    const name = token ? await signedInName() : null;
    if (await hasFlowcyPlan(token)) return { freeLeft: null, name };
    const visitor = await visitorId();
    return { freeLeft: visitor ? await freeLeft(visitor) : FREE_REWRITES, name };
  } catch {
    return null;
  }
}

export async function signOut(): Promise<void> {
  await endSession();
}
