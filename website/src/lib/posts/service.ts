import { createHash, randomUUID } from "node:crypto";
import { sql, seal, unseal } from "./storage";
import { beginOAuth, finishOAuth, disconnect, credentials } from "./accounts";
import { sendEmail } from "./mail";
import { checkout, finish, PostError, prices, reserve, wallet } from "./billing";
import { interval, publicationKind, requestSchema, type Operation } from "./contracts";
import { loadMedia, upload } from "./media";
import { analytics, status } from "./provider";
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

type Paid = Extract<Operation, { action: "publish" | "analytics" }>;
async function metered(user: string, p: Paid) {
  const kind = p.action === "publish" ? publicationKind(p) : "analytics";
  const amount = prices()[kind];
  const postID = p.action === "analytics" ? p.postID : null;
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
    const access = await credentials(user, p, p.action === "publish" ? "publish" : "analytics");
    const held = await reserve(user, key, kind, amount);
    if (held.duplicate) throw new PostError(409, "This request has already been processed.");
    reservation = held.reservationId;
    if (p.action === "analytics") {
      const observation = await analytics({ ...p, ...access });
      result = { ...observation, nextRefreshAt: observation.capturedAt + interval(p.publishedAt) };
    } else {
      const files = await Promise.all(p.media.map((m) => loadMedia(user, m)));
      result = await publish({ ...p, ...access }, files);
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
      if (current.metrics[metric] === p.value) return { ...current, manualEntryID: row.request_id };
      if (current.metrics[metric] !== p.previous) throw conflict;
      current.metrics[metric] = p.value;
      const [updated] = await sql`update post_operations set result=${JSON.stringify(current)}
        where owner_id=${user} and request_id=${row.request_id} and post_id=${postID}
          and operation='record' and result=${row.result} returning request_id`;
      if (!updated) throw conflict;
      return { ...current, manualEntryID: row.request_id };
    }
    const result = { capturedAt: Date.now() / 1000, metrics: { [metric]: p.value } };
    const [saved] =
      await sql`insert into post_operations(owner_id,request_id,operation,platform,post_id,result)
      values(${user},${p.key},'record',${p.platform},${postID},${JSON.stringify(result)})
      on conflict(owner_id,request_id) do update set request_id=excluded.request_id
      where post_operations.operation='record' and post_operations.platform=excluded.platform
        and post_operations.post_id=excluded.post_id returning result`;
    if (!saved) throw new PostError(409, "This observation could not be saved.");
    return { ...JSON.parse(saved.result), manualEntryID: p.key };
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
    if (p.action === "delete")
      await sql`update post_operations set result='{"deleted":true}',post_id=null
      where owner_id=${user} and post_id=${postID}`;
    return { remaining: 0 };
  }
  if (prices().analytics !== p.expectedPrice)
    throw new PostError(400, "Prices changed. Reopen Server Tracking.");
  const expiry = Math.min(p.expiresAt ?? Infinity, Date.now() / 1000 + 7 * 86400);
  const due = Date.now() / 1000 + interval(p.publishedAt, p.sixHourly);
  if (expiry <= due)
    throw new PostError(400, "Account access expires before the next refresh. Refresh manually.");
  await credentials(user, p, "analytics");
  const encrypted = seal(user, postID, p);
  await sql`insert into post_schedules(owner_id,post_id,platform,account_id,encrypted,due,expires_at,remaining,price)
    values(${user},${postID},${p.platform},${p.accountID},${encrypted},${due},${expiry},${p.maxRefreshes},${prices().analytics})
    on conflict(owner_id,post_id) do update set platform=excluded.platform,account_id=excluded.account_id,encrypted=excluded.encrypted,due=excluded.due,
    expires_at=excluded.expires_at, remaining=excluded.remaining,price=excluded.price`;
  return { remaining: p.maxRefreshes, expiresAt: expiry, nextRefreshAt: due };
}

export async function runDue() {
  await sql`delete from oauth_sessions where expires_at<=unixepoch()`;
  const pending = await sql<{
    reservation: string;
    amount: number;
  }>`select reservation,amount from post_operations where reservation is not null order by created_at limit 50`;
  await Promise.allSettled(pending.map((row) => reconcile(row.reservation, row.amount)));
  await sql`delete from post_schedules where expires_at<=unixepoch() or remaining<=0 or price<>${prices().analytics}`;
  // Claim the slot before any API call. A worker crash can miss an observation,
  // but can never spend beyond the user's confirmed number of refreshes.
  const jobs = await sql<{
    owner_id: string;
    post_id: string;
    encrypted: string;
    remaining: number;
  }>`update post_schedules set remaining=remaining-1,due=unixepoch()+21600
    where (owner_id,post_id) in (select owner_id,post_id from post_schedules
      where due<=unixepoch() and expires_at>unixepoch() and remaining>0 and price=${prices().analytics} order by due limit 20)
    returning *`;
  const results = await Promise.allSettled(
    jobs.map(async (row) => {
      const user = row.owner_id;
      const p = openSchedule(user, row.post_id, row.encrypted);
      try {
        await metered(user, {
          action: "analytics",
          accountID: p.accountID,
          platform: p.platform,
          postID: p.postID,
          remoteID: p.remoteID,
          publishedAt: p.publishedAt,
          key: randomUUID(),
        });
        const due = Date.now() / 1000 + interval(p.publishedAt, p.sixHourly);
        await sql`update post_schedules set due=${due}
        where owner_id=${user} and post_id=${p.postID} and encrypted=${row.encrypted}`;
        if (row.remaining > 0) return;
      } catch (e) {
        if (!(e instanceof PostError) || ![402, 403, 404].includes(e.status)) throw e;
      }
      await sql`delete from post_schedules where owner_id=${user} and post_id=${p.postID} and encrypted=${row.encrypted}`;
    }),
  );
  return { processed: results.filter((r) => r.status === "fulfilled").length };
}
