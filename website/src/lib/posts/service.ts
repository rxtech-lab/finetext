import { createHash, randomUUID } from "node:crypto";
import { sql, seal, unseal } from "./storage";
import { beginOAuth, finishOAuth, disconnect, credentials, hasActiveAccount } from "./accounts";
import { sendEmail } from "./mail";
import { checkout, finish, PostError, prices, reserve, wallet } from "./billing";
import {
  interval,
  mediumArticleIDSchema,
  publicationKind,
  requestSchema,
  type ManualMetrics,
  type Operation,
} from "./contracts";
import { loadMedia, upload } from "./media";
import { analytics, medium2ProviderConfig, readMedium2Article, status } from "./provider";
import { publish } from "./publish";

function openSchedule(owner: string, postID: string, encoded: string) {
  const p = requestSchema.parse(unseal(owner, postID, encoded));
  if (p.action !== "schedule") throw new Error("Invalid tracking record");
  return p;
}

async function reconcile(reservation: string, amount: number) {
  await finish(reservation, amount);
  await sql`update post_operations set reservation=null where reservation=${reservation}`;
}

function metricsEqual(a: Record<string, unknown> | undefined, b: Record<string, unknown> | undefined): boolean {
  if (!a || !b) return false;
  const keysA = Object.keys(a).sort();
  const keysB = Object.keys(b).sort();
  if (keysA.length !== keysB.length) return false;
  return keysA.every((k, i) => k === keysB[i] && a[k] === b[k]);
}

function mediumUserDailyLimit(): number {
  const n = Number(process.env.MEDIUM_RAPIDAPI_USER_DAILY_LIMIT?.trim() || 30);
  return Number.isSafeInteger(n) && n > 0 ? n : 30;
}

function mediumGlobalMonthlyLimit(): number {
  const n = Number(process.env.MEDIUM_RAPIDAPI_GLOBAL_MONTHLY_LIMIT?.trim() || 5000);
  return Number.isSafeInteger(n) && n > 0 ? n : 5000;
}

async function assertMediumQuotaAvailable(): Promise<void> {
  const [breaker] = await sql<{ blocked_until: number }>`select blocked_until from provider_usage
    where provider='medium2' and scope='global' and window_key='status' limit 1`;
  if (breaker && breaker.blocked_until > Date.now() / 1000) {
    const remainingSeconds = Math.max(1, Math.ceil(breaker.blocked_until - Date.now() / 1000));
    throw new PostError(503, "Medium analytics provider is temporarily paused due to quota limits.", {
      retryAfterSeconds: remainingSeconds,
      quotaExhausted: true,
    });
  }
}

async function recordMediumQuotaExhaustion(retryAfterSeconds?: number): Promise<void> {
  const backoff = Math.min(21600, Math.max(300, retryAfterSeconds ?? 3600));
  const until = Date.now() / 1000 + backoff;
  await sql`insert into provider_usage(provider, scope, window_key, used, blocked_until)
    values('medium2', 'global', 'status', 0, ${until})
    on conflict(provider, scope, window_key) do update set blocked_until=max(provider_usage.blocked_until, excluded.blocked_until)`;
}

async function consumeMediumUsageSlot(user: string): Promise<void> {
  await assertMediumQuotaAvailable();
  const now = new Date();
  const dayKey = now.toISOString().slice(0, 10);
  const monthKey = now.toISOString().slice(0, 7);
  const userScope = "user:" + user;
  const userLimit = mediumUserDailyLimit();
  const globalLimit = mediumGlobalMonthlyLimit();

  await sql`insert into provider_usage(provider, scope, window_key, used)
    values('medium2', ${userScope}, ${dayKey}, 0) on conflict do nothing`;
  const userClaimed = await sql<{ used: number }>`update provider_usage set used=used+1
    where provider='medium2' and scope=${userScope} and window_key=${dayKey} and used<${userLimit}
    returning used`;
  if (!userClaimed.length) {
    throw new PostError(503, "Daily Medium analytics limit reached. Log stats manually in Published.");
  }

  await sql`insert into provider_usage(provider, scope, window_key, used)
    values('medium2', 'global', ${monthKey}, 0) on conflict do nothing`;
  const globalClaimed = await sql<{ used: number }>`update provider_usage set used=used+1
    where provider='medium2' and scope='global' and window_key=${monthKey} and used<${globalLimit}
    returning used`;
  if (!globalClaimed.length) {
    await sql`update provider_usage set used=max(0, used-1)
      where provider='medium2' and scope=${userScope} and window_key=${dayKey}`;
    throw new PostError(503, "Medium analytics provider limit reached. Log stats manually in Published.");
  }
}

async function verifyMediumReceiptAndLink(
  user: string,
  params: {
    postID: string;
    publicationKey?: string;
    accountID: string;
    remoteID: string;
    consent?: boolean;
    expectedPrice?: number;
  },
  options: { bindLink: boolean },
): Promise<{ normalizedRemoteID: string; publicationKey: string }> {
  // Check provider config & circuit breaker upfront before reserving points.
  medium2ProviderConfig();
  await assertMediumQuotaAvailable();

  if (params.consent !== true) {
    throw new PostError(400, "Explicit consent is required for automatic Medium public stats.");
  }
  if (params.expectedPrice !== prices().analytics) {
    throw new PostError(400, "Prices changed. Reopen Server Tracking.");
  }
  const parsedID = mediumArticleIDSchema.safeParse(params.remoteID);
  if (!parsedID.success) {
    throw new PostError(422, "Public Medium stats require a valid Medium story ID.");
  }
  const normalizedRemoteID = parsedID.data;
  const publicationKey = params.publicationKey;
  if (!publicationKey) {
    throw new PostError(422, "Automatic tracking requires a verified public Medium publication.");
  }

  // Validate active Medium account WITHOUT decrypting or refreshing any OAuth tokens.
  const active = await hasActiveAccount(user, { platform: "medium", accountID: params.accountID });
  if (!active) {
    throw new PostError(403, "Reconnect this account in Accounts to renew access.");
  }

  const [receiptRow] = await sql<{ result: string | null }>`select result from post_operations
    where owner_id=${user} and request_id=${publicationKey} and platform='medium'
      and operation not in ('analytics', 'record') limit 1`;
  const receipt = receiptRow?.result ? JSON.parse(receiptRow.result) : null;
  if (!receipt || receipt.failed || receipt.deleted || receipt.state !== "published") {
    throw new PostError(422, "Automatic tracking requires a verified public Medium publication.");
  }
  if (receipt.publishStatus !== "public") {
    throw new PostError(
      422,
      "Automatic tracking is only available for public Medium stories. Drafts and unlisted stories support free manual stats.",
    );
  }
  if (receipt.accountID !== params.accountID) {
    throw new PostError(422, "This Medium publication belongs to a different connected account.");
  }
  if (typeof receipt.remotePostID !== "string" || receipt.remotePostID.trim().toLowerCase() !== normalizedRemoteID) {
    throw new PostError(422, "This Medium story ID does not match the verified publication receipt.");
  }

  const postID = params.postID.toLowerCase();
  if (options.bindLink) {
    await sql`insert into medium_tracking_links(owner_id, publication_key, post_id, account_id, remote_id)
      values(${user}, ${publicationKey}, ${postID}, ${params.accountID}, ${normalizedRemoteID})
      on conflict do nothing`;
    const [link] = await sql<{
      post_id: string;
      account_id: string;
      remote_id: string;
      publication_key: string;
    }>`select post_id, account_id, remote_id, publication_key from medium_tracking_links
      where owner_id=${user} and publication_key=${publicationKey} limit 1`;
    if (
      !link ||
      link.post_id.toLowerCase() !== postID ||
      link.account_id !== params.accountID ||
      link.remote_id !== normalizedRemoteID
    ) {
      throw new PostError(409, "This Medium publication is already linked to another tracked post.");
    }
  }

  return { normalizedRemoteID, publicationKey };
}

async function mediumTrackingCapabilities(
  user: string,
  p: Extract<Operation, { action: "trackingCapabilities" }>,
) {
  const pricePerRefresh = prices().analytics;
  const supportedMetrics = ["claps", "comments"] as const;
  let available = false;
  let reason: string | null = null;
  try {
    medium2ProviderConfig();
    await assertMediumQuotaAvailable();
    available = true;
  } catch (e) {
    reason = e instanceof PostError ? e.message : "Medium analytics provider is temporarily unavailable.";
  }

  let restorableReceipt:
    | { publicationKey: string; accountID: string; remoteID: string; publishStatus: string }
    | undefined;

  const parsedRemote = p.remoteID ? mediumArticleIDSchema.safeParse(p.remoteID) : null;
  const normalizedRemote = parsedRemote?.success ? parsedRemote.data : undefined;

  if (!p.publicationKey && normalizedRemote) {
    const rows = await sql<{ request_id: string; result: string }>`select request_id, result from post_operations
      where owner_id=${user} and platform='medium' and operation not in ('analytics', 'record')
        and json_extract(result, '$.state')='published'
        and json_extract(result, '$.publishStatus')='public'
        and lower(json_extract(result, '$.remotePostID'))=${normalizedRemote}
      order by created_at desc limit 1`;
    const match = rows[0];
    if (match) {
      const data = JSON.parse(match.result);
      if (typeof data.accountID === "string" && (await hasActiveAccount(user, { platform: "medium", accountID: data.accountID }))) {
        restorableReceipt = {
          publicationKey: match.request_id,
          accountID: data.accountID,
          remoteID: normalizedRemote,
          publishStatus: "public",
        };
      }
    }
  }

  let eligible = available;
  if (available && (p.postID || p.publicationKey || p.remoteID)) {
    const pubKey = p.publicationKey ?? restorableReceipt?.publicationKey;
    const acctID = p.accountID ?? restorableReceipt?.accountID;
    const remID = normalizedRemote ?? restorableReceipt?.remoteID;
    if (!pubKey || !acctID || !remID) {
      eligible = false;
      reason = "Automatic tracking requires a verified public Medium publication.";
    } else {
      try {
        await verifyMediumReceiptAndLink(
          user,
          {
            postID: p.postID ?? randomUUID(),
            publicationKey: pubKey,
            accountID: acctID,
            remoteID: remID,
            consent: true,
            expectedPrice: pricePerRefresh,
          },
          { bindLink: false },
        );
        if (p.postID) {
          const [existingLink] = await sql<{ post_id: string }>`select post_id from medium_tracking_links
            where owner_id=${user} and publication_key=${pubKey} limit 1`;
          if (existingLink && existingLink.post_id.toLowerCase() !== p.postID.toLowerCase()) {
            eligible = false;
            reason = "This Medium publication is already linked to another tracked post.";
          }
        }
      } catch (e) {
        eligible = false;
        reason = e instanceof PostError ? e.message : "Automatic tracking requires a verified public Medium publication.";
      }
    }
  }

  return {
    available,
    pricePerRefresh,
    supportedMetrics,
    eligible,
    reason,
    ...(restorableReceipt ? { restorableReceipt } : {}),
  };
}

type Paid = Extract<Operation, { action: "publish" | "analytics" }>;
async function metered(user: string, p: Paid) {
  const kind = p.action === "publish" ? publicationKind(p) : "analytics";
  const amount = prices()[kind];
  const postID = p.action === "analytics" ? p.postID.toLowerCase() : null;

  // Validate Medium analytics eligibility BEFORE claiming or reserving points.
  let mediumVerified: { normalizedRemoteID: string; publicationKey: string } | undefined;
  if (p.action === "analytics" && p.platform === "medium") {
    mediumVerified = await verifyMediumReceiptAndLink(user, p, { bindLink: true });
  }

  const key =
    "ft:" +
    createHash("sha256")
      .update(JSON.stringify([user, p.key.toLowerCase()]))
      .digest("hex");
  const claimed = await sql`insert into post_operations(owner_id,request_id,operation,platform,post_id)
    values(${user},${p.key},${kind},${p.platform},${postID}) on conflict do nothing returning request_id`;
  if (!claimed.length) {
    const [existing] =
      await sql`select result from post_operations where owner_id=${user} and request_id=${p.key}
      and operation=${kind} and platform=${p.platform} and post_id is ${postID}`;
    const receipt = existing?.result && JSON.parse(existing.result);
    if (receipt && !receipt.failed) return receipt;
    throw new PostError(409, "Request already received. Check its status before retrying.");
  }

  let reservation: string | undefined;
  let result;
  try {
    if (p.action === "analytics" && p.platform === "medium") {
      await consumeMediumUsageSlot(user);
      const held = await reserve(user, key, kind, amount);
      if (held.duplicate) throw new PostError(409, "This request has already been processed.");
      reservation = held.reservationId;
      try {
        const observation = await readMedium2Article({ articleID: mediumVerified!.normalizedRemoteID });
        result = {
          ...observation,
          observationID: p.key,
          nextRefreshAt: observation.capturedAt + interval(p.publishedAt),
        };
      } catch (e) {
        if (e instanceof PostError && e.quotaExhausted) {
          await recordMediumQuotaExhaustion(e.retryAfterSeconds).catch(() => {});
        }
        throw e;
      }
    } else {
      const access = await credentials(user, p, p.action === "publish" ? "publish" : "analytics");
      const held = await reserve(user, key, kind, amount);
      if (held.duplicate) throw new PostError(409, "This request has already been processed.");
      reservation = held.reservationId;
      if (p.action === "analytics") {
        const observation = await analytics({ ...p, ...access });
        result = {
          ...observation,
          observationID: p.key,
          nextRefreshAt: observation.capturedAt + interval(p.publishedAt),
        };
      } else {
        const files = await Promise.all(p.media.map((m) => loadMedia(user, m)));
        result = await publish({ ...p, ...access }, files);
      }
    }
  } catch (error) {
    await sql`update post_operations set result='{"failed":true}',reservation=${reservation ?? null}
      where owner_id=${user} and request_id=${p.key}`;
    if (reservation)
      await reconcile(reservation, 0).catch(() => {
        /* Cron retries, then the hold expires. */
      });
    throw error;
  }
  // Persist the receipt before settlement. A billing outage must never cause a second post.
  await sql`update post_operations set result=${JSON.stringify(result)},reservation=${reservation},amount=${amount}
    where owner_id=${user} and request_id=${p.key}`;
  await reconcile(reservation, amount).catch(() => {
    /* Replayed by cron with the same settlement key. */
  });
  return result;
}

export async function execute(user: string, p: Operation) {
  switch (p.action) {
    case "beginOAuth":
      return beginOAuth(user, p);
    case "finishOAuth":
      return finishOAuth(user, p);
    case "disconnect":
      return disconnect(user, p);
    case "email":
      return sendEmail(user, p);
    case "wallet":
      return wallet(user);
    case "prices":
      return prices();
    case "trackingCapabilities":
      return mediumTrackingCapabilities(user, p);
    case "checkout":
      return checkout(user, p.topupId);
    case "upload":
      return upload(user, p.file);
    case "publish":
    case "analytics":
      return metered(user, p);
  }
  if (p.action === "status") {
    const [row] = await sql`select result from post_operations where owner_id=${user} and request_id=${p.key}
      and platform=${p.platform} and operation <> 'analytics'`;
    const receipt = row?.result && JSON.parse(row.result);
    if (receipt?.state === "published" || receipt?.state === "rejected") return receipt;
    const outcome = await status({
      ...p,
      ...(await credentials(user, p, "publish")),
      remoteID: receipt?.remotePostID || p.remoteID,
    });
    if (receipt?.state === "processing" && outcome.state !== "processing") {
      await sql`update post_operations set result=${JSON.stringify(outcome)}
        where owner_id=${user} and request_id=${p.key} and result->>'state'='processing'`;
    }
    return outcome;
  }
  const postID = p.postID.toLowerCase();
  if (p.action === "record" || p.action === "correctCount") {
    const metric = {
      x: "impressions",
      linkedin: "impressions",
      facebook: "reach",
      instagram: "views",
      youtube: "views",
      tiktok: "views",
      threads: "views",
      medium: "views",
      custom: "views",
    }[p.platform];
    if (p.action === "correctCount") {
      // Older clients kept only the capture time. Never guess between two entries.
      const rows = await sql`select request_id, result from post_operations
        where owner_id=${user} and post_id=${postID} and platform=${p.platform} and operation='record'
          and request_id=coalesce(${p.key ?? null},request_id)
          and round(json_extract(result,'$.capturedAt') * 1000)=${p.capturedAtMS} limit 2`;
      if (rows.length !== 1) throw new PostError(409, "Couldn’t identify this manual entry.");
      const row = rows[0];
      const current = JSON.parse(row.result);
      const conflict = new PostError(409, "This count changed. Refresh the post and try again.");
      if (typeof p.previous === "object" && p.metrics) {
        const nextMetrics: ManualMetrics = p.metrics;
        if (metricsEqual(current.metrics, nextMetrics)) {
          return { ...current, observationID: row.request_id, manualEntryID: row.request_id };
        }
        if (!metricsEqual(current.metrics, p.previous)) throw conflict;
        current.metrics = nextMetrics;
      } else {
        if (current.metrics[metric] === p.value) {
          return { ...current, observationID: row.request_id, manualEntryID: row.request_id };
        }
        if (current.metrics[metric] !== p.previous) throw conflict;
        current.metrics[metric] = p.value;
      }
      const [updated] = await sql`update post_operations set result=${JSON.stringify(current)}
        where owner_id=${user} and request_id=${row.request_id} and post_id=${postID}
          and operation='record' and result=${row.result} returning request_id`;
      if (!updated) throw conflict;
      return { ...current, observationID: row.request_id, manualEntryID: row.request_id };
    }
    const result = p.metrics
      ? { capturedAt: Date.now() / 1000, source: "manual" as const, metrics: p.metrics }
      : { capturedAt: Date.now() / 1000, metrics: { [metric]: p.value! } };
    const [saved] =
      await sql`insert into post_operations(owner_id,request_id,operation,platform,post_id,result)
      values(${user},${p.key},'record',${p.platform},${postID},${JSON.stringify(result)})
      on conflict(owner_id,request_id) do update set request_id=excluded.request_id
      where post_operations.operation='record' and post_operations.platform=excluded.platform
        and post_operations.post_id=excluded.post_id returning result`;
    if (!saved) throw new PostError(409, "This observation could not be saved.");
    return { ...JSON.parse(saved.result), observationID: p.key, manualEntryID: p.key };
  }
  if (p.action === "history") {
    const rows = await sql`select operation, request_id, result from post_operations where owner_id=${user} and post_id=${postID}
      and json_type(result,'$.metrics')='object' order by created_at desc, rowid desc limit 500`;
    const [schedule] = await sql<{
      remaining: number;
      expiry: number;
      due: number;
    }>`select remaining, expires_at as expiry, due from post_schedules
      where owner_id=${user} and post_id=${postID} and expires_at>unixepoch() and remaining>0`;
    return {
      snapshots: rows.map((r) => {
        const snapshot = JSON.parse(r.result);
        snapshot.observationID = r.request_id;
        if (r.operation === "record") snapshot.manualEntryID = r.request_id;
        return snapshot;
      }),
      remaining: schedule?.remaining ?? 0,
      expiresAt: schedule?.expiry,
      nextRefreshAt: schedule?.due,
    };
  }
  if (p.action === "pause" || p.action === "delete") {
    await sql`delete from post_schedules where owner_id=${user} and post_id=${postID}`;
    if (p.action === "delete") {
      await sql`delete from medium_tracking_links where owner_id=${user} and post_id=${postID}`;
      await sql`update post_operations set result='{"deleted":true}',post_id=null
      where owner_id=${user} and post_id=${postID}`;
    }
    return { remaining: 0 };
  }
  if (prices().analytics !== p.expectedPrice)
    throw new PostError(400, "Prices changed. Reopen Server Tracking.");
  const expiry = Math.min(p.expiresAt ?? Infinity, Date.now() / 1000 + 7 * 86400);
  const due = Date.now() / 1000 + interval(p.publishedAt, p.sixHourly);
  if (expiry <= due)
    throw new PostError(400, "Account access expires before the next refresh. Refresh manually.");
  if (p.platform === "medium") {
    const verified = await verifyMediumReceiptAndLink(user, p, { bindLink: true });
    p = { ...p, remoteID: verified.normalizedRemoteID, postID };
  } else {
    await credentials(user, p, "analytics");
  }
  const encrypted = seal(user, postID, p);
  await sql`insert into post_schedules(owner_id,post_id,platform,account_id,encrypted,due,expires_at,remaining,price)
    values(${user},${postID},${p.platform},${p.accountID},${encrypted},${due},${expiry},${p.maxRefreshes},${prices().analytics})
    on conflict(owner_id,post_id) do update set platform=excluded.platform,account_id=excluded.account_id,encrypted=excluded.encrypted,due=excluded.due,
    expires_at=excluded.expires_at, remaining=excluded.remaining,price=excluded.price`;
  return {
    remaining: p.maxRefreshes,
    expiresAt: expiry,
    nextRefreshAt: due,
    ...(p.platform === "medium"
      ? {
          supportedMetrics: ["claps", "comments"] as const,
          maxCostPoints: p.expectedPrice * p.maxRefreshes,
        }
      : {}),
  };
}

export async function runDue() {
  await sql`delete from oauth_sessions where expires_at<=unixepoch()`;
  const pending = await sql<{
    reservation: string;
    amount: number;
  }>`select reservation,amount from post_operations where reservation is not null order by created_at limit 50`;
  await Promise.allSettled(pending.map((row) => reconcile(row.reservation, row.amount)));
  // Keep rows with remaining=0 whose due is still in the future: those are in-flight final refreshes.
  await sql`delete from post_schedules where expires_at<=unixepoch() or price<>${prices().analytics} or (remaining<=0 and due<=unixepoch())`;
  // Claim the slot before any API call. A worker crash can miss an observation,
  // but can never spend beyond the user's confirmed number of refreshes.
  const jobs = await sql<{
    owner_id: string;
    post_id: string;
    encrypted: string;
    remaining: number;
    expires_at: number;
  }>`update post_schedules set remaining=remaining-1,due=unixepoch()+21600
    where (owner_id,post_id) in (select owner_id,post_id from post_schedules
      where due<=unixepoch() and expires_at>unixepoch() and remaining>0 and price=${prices().analytics} order by due limit 20)
    returning *`;
  const results = await Promise.allSettled(
    jobs.map(async (row) => {
      const user = row.owner_id;
      const postID = row.post_id.toLowerCase();
      const p = openSchedule(user, row.post_id, row.encrypted);
      try {
        await metered(user, {
          action: "analytics",
          accountID: p.accountID,
          platform: p.platform,
          postID,
          remoteID: p.remoteID,
          publishedAt: p.publishedAt,
          key: randomUUID(),
          ...(p.platform === "medium"
            ? {
                publicationKey: p.publicationKey,
                consent: p.consent,
                expectedPrice: p.expectedPrice,
              }
            : {}),
        });
        if (row.remaining > 0) {
          const due = Date.now() / 1000 + interval(p.publishedAt, p.sixHourly);
          await sql`update post_schedules set due=${due}
            where owner_id=${user} and post_id=${postID} and encrypted=${row.encrypted}`;
          return;
        }
      } catch (e) {
        if (e instanceof PostError && [400, 402, 403, 404, 409].includes(e.status)) {
          await sql`delete from post_schedules where owner_id=${user} and post_id=${postID} and encrypted=${row.encrypted}`;
          return;
        }
        // Restore refresh allowance on provider failures (including on the final refresh)
        // without ever resurrecting a schedule that was cancelled/deleted mid-flight.
        const backoff =
          e instanceof PostError && e.retryAfterSeconds
            ? Math.min(21600, Math.max(60, e.retryAfterSeconds))
            : 900;
        const retryDue = Date.now() / 1000 + backoff;
        if (retryDue < row.expires_at) {
          await sql`update post_schedules set remaining=remaining+1, due=${retryDue}
            where owner_id=${user} and post_id=${postID} and encrypted=${row.encrypted}`;
          return;
        }
        await sql`delete from post_schedules where owner_id=${user} and post_id=${postID} and encrypted=${row.encrypted}`;
        return;
      }
      await sql`delete from post_schedules where owner_id=${user} and post_id=${postID} and encrypted=${row.encrypted}`;
    }),
  );
  return { processed: results.filter((r) => r.status === "fulfilled").length };
}
