// Run with bun test ./tests/post-server.integration.ts against isolated in-memory libSQL.
import assert from "node:assert/strict";
import { test } from "node:test";
import { GET } from "../src/app/api/oauth/[platform]/callback/route";
import { database, seal, sql as db } from "../src/lib/posts/storage";
import { credentials } from "../src/lib/posts/accounts";
import { createHash, randomBytes, randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { execute, runDue } from "../src/lib/posts/service";
import { prices } from "../src/lib/posts/billing";
import { requestSchema, type Operation } from "../src/lib/posts/contracts";

test("receipts, credit reservations, failure recovery, and private scheduled snapshots", async () => {
  process.env.TURSO_DATABASE_URL = "file::memory:";
  process.env.RXSUBSCRIPTION_SECRET_KEY = "test-key";
  process.env.POST_TRACKING_KEY = randomBytes(32).toString("base64");
  const user = randomUUID();
  const postID = randomUUID();
  const account = { platform: "x", accountID: "123" } as const;
  const publish: Operation = {
    ...account,
    action: "publish",
    title: "",
    caption: "Test",
    description: "",
    hashtags: [],
    visibility: "public",
    media: [],
    key: randomUUID(),
  };
  const track = { ...account, postID, remoteID: "12", publishedAt: Date.now() / 1000 };
  let deny = false,
    offline = false,
    reject = false;
  let submissions = 0,
    observations = 0,
    releases = 0;
  const held: number[] = [],
    billed: number[] = [];
  let rotations = 0,
    challenge = "";
  process.env.X_OAUTH_CLIENT_ID = "app";
  process.env.X_OAUTH_CLIENT_SECRET = "";
  const original = globalThis.fetch;
  globalThis.fetch = (async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    if (url.hostname === "subscription.rxlab.app") {
      assert.equal(headers.get("x-api-key"), "test-key");
      const body = JSON.parse(String(init?.body));
      if (url.pathname.endsWith("/reserve")) {
        assert.equal(body.rxlabUserId, user);
        if (deny) return Response.json({ error: "insufficient_balance" }, { status: 402 });
        held.push(body.amount);
        return Response.json({ reservationId: randomUUID(), duplicate: false });
      }
      if (url.pathname.endsWith("/release")) releases++;
      else {
        assert.equal(body.final, true);
        if (offline) return Response.json({ error: "offline" }, { status: 503 });
        billed.push(body.amount);
      }
      return Response.json({});
    }
    if (url.hostname === "gmail.googleapis.com" || url.hostname === "graph.microsoft.com") {
      assert.equal(headers.get("authorization"), "Bearer private-mail");
      const payload = JSON.parse(String(init?.body));
      if (url.hostname === "gmail.googleapis.com") {
        const mime = Buffer.from(payload.raw, "base64url").toString();
        assert.ok(
          mime.includes(
            "From: sender@example.org\r\nTo: to@example.org\r\nCc: cc@example.org\r\nBcc: bcc@example.org",
          ),
        );
        assert.ok(mime.includes("Subject: =?UTF-8?B?"));
        return Response.json({ id: "gmail-id" });
      }
      assert.equal(payload.message.subject, "Launch 🚀");
      assert.equal(payload.message.bccRecipients[0].emailAddress.address, "bcc@example.org");
      return new Response(null, { status: 202, headers: { "request-id": "graph-id" } });
    }
    assert.equal(url.hostname, "api.x.com");
    if (url.pathname === "/2/oauth2/token") {
      const form = new URLSearchParams(String(init?.body));
      assert.equal(form.get("client_id"), "app");
      if (form.get("grant_type") === "refresh_token") {
        rotations++;
        assert.equal(form.get("refresh_token"), "refresh-private");
        return Response.json({
          access_token: "private-social-token",
          refresh_token: "rotated",
          expires_in: 3600,
        });
      }
      assert.equal(form.get("code"), "secret-code");
      assert.equal(createHash("sha256").update(form.get("code_verifier")!).digest("base64url"), challenge);
      return Response.json({
        access_token: "initial-private",
        refresh_token: "refresh-private",
        expires_in: 1,
      });
    }
    if (url.pathname === "/2/users/me") {
      assert.equal(headers.get("authorization"), "Bearer initial-private");
      return Response.json({ data: { id: "123", username: "demo", name: "Demo" } });
    }
    assert.equal(headers.get("authorization"), "Bearer private-social-token");
    if (init?.method === "POST") {
      submissions++;
      if (reject) return Response.json({}, { status: 400 });
      return Response.json({ data: { id: "12" } });
    }
    observations++;
    return Response.json({ data: { public_metrics: { impression_count: 30, like_count: 0 } } });
  }) as typeof fetch;
  try {
    await database().executeMultiple(await readFile("scripts/posts.sql", "utf8"));
    const start = await execute(user, {
      action: "beginOAuth",
      platform: "x",
      grantPublishing: true,
      grantAnalytics: true,
    });
    challenge = new URL(start.url).searchParams.get("code_challenge")!;
    assert.ok(challenge);
    const callback = async (platform = "x") =>
      GET(
        new Request(
          "https://finetext.app/api/oauth/" +
            platform +
            "/callback?state=" +
            start.state +
            "&code=secret-code",
        ),
        { params: Promise.resolve({ platform }) },
      );
    assert.ok(!(await callback("gmail")).headers.get("location")?.includes("ticket="));
    const target = (await callback()).headers.get("location")!;
    assert.ok(target.startsWith("finetext://account-connected?") && !target.includes("secret-code"));
    assert.ok(!(await callback()).headers.get("location")?.includes("ticket="));
    const ticket = new URL(target).searchParams.get("ticket")!;
    assert.ok(ticket);
    const redeem: Operation = {
      action: "finishOAuth",
      platform: "x",
      state: start.state,
      ticket,
      existing: [],
    };
    await assert.rejects(execute("other", redeem), { status: 400 });
    await assert.rejects(execute(user, { ...redeem, ticket: randomUUID() }), { status: 400 });
    const profile = await execute(user, redeem);
    assert.equal(profile.remoteAccountID, "123");
    assert.ok(!JSON.stringify(profile).includes("private") && !("accessToken" in profile));
    await assert.rejects(execute(user, redeem), { status: 400 });
    const [savedGrant] = await db`select encrypted from oauth_accounts where owner_id=${user}`;
    assert.ok(!savedGrant.encrypted.includes("private"));
    await assert.rejects(credentials("other", account, "publish"), { status: 403 });
    await Promise.all([credentials(user, account, "publish"), credentials(user, account, "analytics")]);
    assert.equal(rotations, 1);
    for (const platform of ["gmail", "outlook"] as const) {
      const encrypted = seal(user, JSON.stringify(["oauth", platform, "mail"]), {
        handle: "sender@example.org",
        accessToken: "private-mail",
        publishingPermission: "direct",
      });
      await db`insert into oauth_accounts(owner_id,platform,account_id,encrypted) values(${user},${platform},'mail',${encrypted})`;
      const email = await execute(user, {
        action: "email",
        platform,
        accountID: "mail",
        to: ["to@example.org"],
        cc: ["cc@example.org"],
        bcc: ["bcc@example.org"],
        subject: "Launch 🚀",
        body: "Message",
      });
      assert.equal(email.remoteMessageID, platform === "gmail" ? "gmail-id" : "graph-id");
    }
    deny = true;
    await assert.rejects(execute(user, { ...publish, key: randomUUID() }), { status: 402 });
    assert.equal(submissions, 0);
    deny = false;
    reject = true;
    await assert.rejects(execute(user, { ...publish, key: randomUUID() }), { status: 422 });
    assert.equal(releases, 1);
    reject = false;
    offline = true;
    await Promise.allSettled([execute(user, publish), execute(user, publish)]);
    assert.equal((await execute(user, publish)).remotePostID, "12");
    assert.equal((await execute(user, { ...publish, key: publish.key.toUpperCase() })).remotePostID, "12");
    assert.equal(submissions, 2);
    assert.deepEqual(billed, []);
    offline = false;
    await runDue();
    await runDue();
    assert.deepEqual(billed, [prices().text]);
    const schedule: Operation = {
      ...track,
      action: "schedule",
      sixHourly: true,
      expectedPrice: prices().analytics,
      maxRefreshes: 2,
      expiresAt: null,
    };
    await assert.rejects(execute(user, { ...schedule, expectedPrice: prices().analytics + 1 }), {
      status: 400,
    });
    await execute(user, { ...schedule, postID: postID.toUpperCase() });
    await database().executeMultiple(await readFile("scripts/posts.sql", "utf8"));
    const [stored] = await db`select encrypted from post_schedules where owner_id=${user}`;
    assert.ok(!stored.encrypted.includes("private-social-token"));
    await db`update post_schedules set due=unixepoch()-60 where owner_id=${user}`;
    await Promise.all([runDue(), runDue()]);
    assert.equal(observations, 1);
    assert.deepEqual(held, [prices().text, prices().text, prices().analytics]);
    assert.deepEqual(billed, [prices().text, prices().analytics]);
    const history = await execute(user, { action: "history", postID });
    assert.equal(history.remaining, 1);
    assert.ok(history.nextRefreshAt > Date.now() / 1000 + 5 * 3600);
    assert.equal(history.snapshots[0].metrics.likes, 0);
    assert.equal((await execute("other", { action: "history", postID })).snapshots.length, 0);
    await execute(user, { action: "pause", postID });
    assert.equal((await execute(user, { action: "history", postID })).remaining, 0);
    const manual: Operation = { action: "record", postID, platform: "x", key: randomUUID(), value: 0 };
    const saved = await execute(user, manual);
    assert.deepEqual(saved.metrics, { impressions: 0 });
    assert.deepEqual(await execute(user, manual), saved);
    const correction = {
      action: "correctCount", postID, platform: "x", key: manual.key,
      capturedAtMS: Math.round(saved.capturedAt * 1000), previous: 0, value: 123,
    } as const;
    assert.ok(requestSchema.safeParse(correction).success);
    assert.ok(!requestSchema.safeParse({ ...correction, value: -1 }).success);
    await assert.rejects(execute("other", correction), { status: 409 });
    await assert.rejects(execute(user, { ...correction, postID: randomUUID() }), { status: 409 });
    const [automatic] = await db`select request_id from post_operations
      where owner_id=${user} and post_id=${postID} and operation='analytics'`;
    await assert.rejects(execute(user, {
      ...correction,
      key: automatic.request_id,
      capturedAtMS: Math.round(history.snapshots[0].capturedAt * 1000),
    }), { status: 409 });
    const corrected = await execute(user, correction);
    assert.deepEqual(corrected, { ...saved, metrics: { impressions: 123 } });
    assert.deepEqual(await execute(user, correction), corrected);
    await assert.rejects(execute(user, { ...correction, value: 42 }), { status: 409 });
    await execute(user, { ...correction, key: undefined, previous: 123, value: 0 });
    const after = await execute(user, { action: "history", postID });
    assert.equal(after.snapshots.length, 2);
    assert.deepEqual(after.snapshots[0], saved);
    assert.deepEqual(after.snapshots[1], history.snapshots[0]);
    assert.equal(billed.length, 2);
    await execute(user, schedule);
    await execute(user, { action: "disconnect", ...account });
    await assert.rejects(credentials(user, account, "analytics"), { status: 403 });
    assert.equal((await execute(user, { action: "history", postID })).remaining, 0);
    await execute(user, { action: "delete", postID });
    assert.equal((await execute(user, { action: "history", postID })).snapshots.length, 0);
  } finally {
    globalThis.fetch = original;
    database().close();
  }
});
