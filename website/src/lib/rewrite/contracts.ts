/** Shared by the rewrite endpoint and the page that plays its stream. */
export const FREE_REWRITES = 10;
export const MAX_CHARACTERS = 2000;
export const MAX_ROUNDS = 3;
/** The loop stops once a draft scores at or below this, like the Mac app's automatic mode. */
export const TARGET_SCORE = 20;
export const FLOWCY_BILLING_URL = "https://flowcy.dev/dashboard/settings/billing";

/** Why a rewrite can't start or finish. The page picks its wording from this code. */
export type RewriteFailure = "signin" | "plan" | "limit" | "challenge" | "busy" | "invalid" | "failed";

export type RewriteEvent =
  | { type: "stage"; stage: "rewrite" | "score" | "translate" | "return"; round: number; language?: string }
  /** Text appended to the draft of the current round. */
  | { type: "delta"; text: string }
  /** AI score of the visitor's own text, 0 to 100. */
  | { type: "original"; score: number | null }
  | { type: "draft"; round: number; score: number | null; best: boolean }
  /** The best scored draft, which can be an earlier round than the last one streamed. */
  | { type: "done"; text: string; score: number | null; round: number }
  | { type: "error"; code: RewriteFailure };

/** A null free count means rewrites use Flowcy's metered allowance. */
export type RewriteAccount = { freeLeft: number | null; name: string | null };
