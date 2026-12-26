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

test("Medium OAuth, Markdown publish receipts, sparse manual stats, and isolated RapidAPI medium2 analytics", async () => {
  const savedEnv = {
    TURSO_DATABASE_URL: process.env.TURSO_DATABASE_URL,
    RXSUBSCRIPTION_SECRET_KEY: process.env.RXSUBSCRIPTION_SECRET_KEY,
    POST_TRACKING_KEY: process.env.POST_TRACKING_KEY,
    MEDIUM_CLIENT_ID: process.env.MEDIUM_CLIENT_ID,
    MEDIUM_CLIENT_SECRET: process.env.MEDIUM_CLIENT_SECRET,
    MEDIUM_ANALYTICS_ENABLED: process.env.MEDIUM_ANALYTICS_ENABLED,
    MEDIUM_RAPIDAPI_KEY: process.env.MEDIUM_RAPIDAPI_KEY,
    MEDIUM_RAPIDAPI_HOST: process.env.MEDIUM_RAPIDAPI_HOST,
    MEDIUM_RAPIDAPI_USER_DAILY_LIMIT: process.env.MEDIUM_RAPIDAPI_USER_DAILY_LIMIT,
    MEDIUM_RAPIDAPI_GLOBAL_MONTHLY_LIMIT: process.env.MEDIUM_RAPIDAPI_GLOBAL_MONTHLY_LIMIT,
    POST_POINTS_ANALYTICS: process.env.POST_POINTS_ANALYTICS,
  };
  process.env.TURSO_DATABASE_URL = "file::memory:";
  process.env.RXSUBSCRIPTION_SECRET_KEY = "test-key";
  process.env.POST_TRACKING_KEY = randomBytes(32).toString("base64");
  process.env.MEDIUM_CLIENT_ID = "med-client";
  process.env.MEDIUM_CLIENT_SECRET = "med-secret";
  process.env.MEDIUM_ANALYTICS_ENABLED = "1";
  process.env.MEDIUM_RAPIDAPI_KEY = "rapid-secret";
  process.env.MEDIUM_RAPIDAPI_HOST = "medium2.p.rapidapi.com";
  process.env.MEDIUM_RAPIDAPI_USER_DAILY_LIMIT = "50";
  process.env.MEDIUM_RAPIDAPI_GLOBAL_MONTHLY_LIMIT = "200";
  delete process.env.POST_POINTS_ANALYTICS;

  const user = randomUUID();
  const otherUser = randomUUID();
  let mediumRefreshCount = 0;
  let mediumPostBodies: Array<Record<string, unknown>> = [];
  let rapidCalls = 0;
  let rapidHandler: (articleID: string, headers: Headers) => Promise<Response> | Response = async (id) =>
    Response.json({ id, claps: 128, responses_count: 4, is_locked: true, voters: 55, views: 9999, reads: 8888 });

  let releases = 0;
  const billed: number[] = [];
  const held: number[] = [];

  const original = globalThis.fetch;
  globalThis.fetch = (async (input, init) => {
    const url = new URL(String(input));
    const headers = new Headers(init?.headers);
    if (url.hostname === "subscription.rxlab.app") {
      const body = JSON.parse(String(init?.body));
      if (url.pathname.endsWith("/reserve")) {
        held.push(body.amount);
        return Response.json({ reservationId: randomUUID(), duplicate: false });
      }
      if (url.pathname.endsWith("/release")) {
        releases++;
        return Response.json({});
      }
      billed.push(body.amount);
      return Response.json({});
    }
    if (url.hostname === "api.medium.com") {
      if (url.pathname === "/v1/tokens") {
        const form = new URLSearchParams(String(init?.body));
        assert.equal(form.get("client_id"), "med-client");
        assert.equal(form.get("client_secret"), "med-secret");
        if (form.get("grant_type") === "refresh_token") {
          mediumRefreshCount++;
          assert.equal(form.get("refresh_token"), "med-refresh-1");
          return Response.json({
            access_token: "med-access-2",
            refresh_token: "med-refresh-2",
            expires_in: 3600,
          });
        }
        assert.equal(form.get("code"), "med-code");
        return Response.json({
          access_token: "med-access-1",
          refresh_token: "med-refresh-1",
          expires_at: Date.now() + 1000, // expires soon to trigger rotation on publish
          scope: ["basicProfile", "publishPost"],
        });
      }
      if (url.pathname === "/v1/me") {
        assert.equal(headers.get("authorization"), "Bearer med-access-1");
        return Response.json({
          data: { id: "author123", username: "alexwrites", name: "Alex Chen" },
        });
      }
      if (url.pathname === "/v1/users/author123/posts") {
        assert.equal(headers.get("authorization"), "Bearer med-access-2");
        const body = JSON.parse(String(init?.body)) as Record<string, unknown>;
        mediumPostBodies.push(body);
        const status = body.publishStatus as string;
        const id =
          status === "public"
            ? "67FA62FC197B"
            : status === "unlisted"
              ? "aabbccdd1122"
              : "112233445566";
        return Response.json({
          data: {
            id,
            url: `https://medium.com/@alexwrites/story-${id.toLowerCase()}`,
            publishStatus: status,
          },
        });
      }
      throw new Error("Unexpected Medium path " + url.pathname);
    }
    if (url.hostname === "medium2.p.rapidapi.com") {
      rapidCalls++;
      // Strictly verify RapidAPI headers and zero OAuth token leakage.
      assert.equal(headers.get("authorization"), null);
      assert.equal(headers.get("x-rapidapi-key"), "rapid-secret");
      assert.equal(headers.get("x-rapidapi-host"), "medium2.p.rapidapi.com");
      assert.match(url.pathname, /^\/article\/[0-9a-f]{8,16}$/);
      const articleID = url.pathname.slice("/article/".length);
      return await rapidHandler(articleID, headers);
    }
    throw new Error("Unexpected host " + url.hostname);
  }) as typeof fetch;

  try {
    await database().executeMultiple(await readFile("scripts/posts.sql", "utf8"));

    // 1. OAuth flow: beginOAuth -> callback -> finishOAuth
    const start = await execute(user, {
      action: "beginOAuth",
      platform: "medium",
      grantPublishing: true,
      grantAnalytics: false,
    });
    const authURL = new URL(start.url);
    assert.equal(authURL.origin, "https://medium.com");
    assert.equal(authURL.pathname, "/m/oauth/authorize");
    assert.equal(authURL.searchParams.get("scope"), "basicProfile,publishPost");

    const callbackResp = await GET(
      new Request(`https://finetext.app/api/oauth/medium/callback?state=${start.state}&code=med-code`),
      { params: Promise.resolve({ platform: "medium" }) },
    );
    const location = callbackResp.headers.get("location")!;
    assert.ok(location.startsWith("finetext://account-connected?platform=medium&"));
    const ticket = new URL(location).searchParams.get("ticket")!;
    const profile = await execute(user, {
      action: "finishOAuth",
      platform: "medium",
      state: start.state,
      ticket,
      existing: [],
    });
    assert.equal(profile.remoteAccountID, "author123");
    assert.equal(profile.handle, "@alexwrites");
    assert.equal(profile.publishingPermission, "direct");
    assert.equal(profile.analyticsPermission, "noAccess");

    // 2. Publish public, draft, and unlisted stories (verifying token rotation, 5-tag cap, 25-char tag limit, trusted publishStatus)
    const publicPubKey = randomUUID();
    const publicReceipt = await execute(user, {
      action: "publish",
      platform: "medium",
      accountID: "author123",
      key: publicPubKey,
      title: "Reusable Flows",
      caption: "# Reusable Flows\n\nBody text.",
      description: "",
      hashtags: ["#swift", "ai", "writing", "macos", "productivity-tool-extra-long-tag", "sixth-ignored"],
      visibility: "public",
      media: [],
    });
    assert.equal(mediumRefreshCount, 1);
    assert.equal(publicReceipt.remotePostID, "67fa62fc197b");
    assert.equal(publicReceipt.publishStatus, "public");
    assert.deepEqual(mediumPostBodies[0].tags, [
      "swift",
      "ai",
      "writing",
      "macos",
      "productivity-tool-extra-l",
    ]);
    assert.equal(mediumPostBodies[0].contentFormat, "markdown");

    // Status returns saved receipt directly; unknown status returns 409 to prevent duplicates.
    const verifiedStatus = await execute(user, {
      action: "status",
      platform: "medium",
      accountID: "author123",
      key: publicPubKey,
      remoteID: "",
    });
    assert.equal(verifiedStatus.remotePostID, "67fa62fc197b");
    await assert.rejects(
      execute(user, {
        action: "status",
        platform: "medium",
        accountID: "author123",
        key: randomUUID(),
        remoteID: "67fa62fc197b",
      }),
      { status: 409 },
    );

    const draftPubKey = randomUUID();
    const draftReceipt = await execute(user, {
      action: "publish",
      platform: "medium",
      accountID: "author123",
      key: draftPubKey,
      title: "Draft Story",
      caption: "Work in progress",
      description: "",
      hashtags: [],
      visibility: "private",
      media: [],
    });
    assert.equal(draftReceipt.publishStatus, "draft");

    const unlistedPubKey = randomUUID();
    const unlistedReceipt = await execute(user, {
      action: "publish",
      platform: "medium",
      accountID: "author123",
      key: unlistedPubKey,
      title: "Unlisted Story",
      caption: "Private link only",
      description: "",
      hashtags: [],
      visibility: "unlisted",
      media: [],
    });
    assert.equal(unlistedReceipt.publishStatus, "unlisted");
    const billedAfterPublish = billed.length;

    // 3. Sparse multi-metric manual stats at 0 points + conflict detection + unknown-key rejection + explicit-zero preservation
    const postID = randomUUID();
    assert.equal(
      requestSchema.safeParse({
        action: "record",
        postID,
        key: randomUUID(),
        platform: "medium",
        metrics: { views: 10, voters: 5 },
      }).success,
      false,
    );
    const manualKey = randomUUID();
    const manualSaved = await execute(user, {
      action: "record",
      postID,
      key: manualKey,
      platform: "medium",
      metrics: { views: 100, reads: 0 },
    });
    assert.deepEqual(manualSaved.metrics, { views: 100, reads: 0 });
    assert.equal(manualSaved.manualEntryID, manualKey);
    assert.equal(manualSaved.observationID, manualKey);
    assert.equal(billed.length, billedAfterPublish); // 0 points

    // Idempotent replay
    assert.deepEqual(
      await execute(user, {
        action: "record",
        postID,
        key: manualKey,
        platform: "medium",
        metrics: { views: 100, reads: 0 },
      }),
      manualSaved,
    );

    // Full-map optimistic correction + conflict check
    const capturedAtMS = Math.round(manualSaved.capturedAt * 1000);
    await assert.rejects(
      execute(user, {
        action: "correctCount",
        postID,
        key: manualKey,
        platform: "medium",
        capturedAtMS,
        previous: { views: 100, reads: 40 }, // stale previous
        metrics: { views: 120, reads: 45 },
      }),
      { status: 409 },
    );
    const manualCorrected = await execute(user, {
      action: "correctCount",
      postID,
      key: manualKey,
      platform: "medium",
      capturedAtMS,
      previous: { views: 100, reads: 0 },
      metrics: { views: 120, reads: 48 },
    });
    assert.deepEqual(manualCorrected.metrics, { views: 120, reads: 48 });
    // Replay same correction idempotently
    assert.deepEqual(
      await execute(user, {
        action: "correctCount",
        postID,
        key: manualKey,
        platform: "medium",
        capturedAtMS,
        previous: { views: 100, reads: 0 },
        metrics: { views: 120, reads: 48 },
      }),
      manualCorrected,
    );
    assert.equal(billed.length, billedAfterPublish); // Still 0 points

    // 4. Eligibility & config gates before contacting RapidAPI or reserving points
    const analyticsBase = {
      action: "analytics" as const,
      platform: "medium" as const,
      accountID: "author123",
      postID,
      remoteID: "67FA62FC197B",
      publishedAt: Date.now() / 1000 - 3600,
      publicationKey: publicPubKey,
      consent: true,
      expectedPrice: prices().analytics,
    };
    // Missing consent or stale price rejected
    assert.equal(requestSchema.safeParse({ ...analyticsBase, key: randomUUID(), consent: false }).success, false);
    await assert.rejects(
      execute(user, { ...analyticsBase, key: randomUUID(), expectedPrice: prices().analytics + 1 }),
      { status: 400 },
    );
    // Disabled provider -> 422
    process.env.MEDIUM_ANALYTICS_ENABLED = "0";
    await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), { status: 422 });
    process.env.MEDIUM_ANALYTICS_ENABLED = "1";
    // Missing key or bad pinned host -> 503
    process.env.MEDIUM_RAPIDAPI_KEY = "";
    await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), { status: 503 });
    process.env.MEDIUM_RAPIDAPI_KEY = "rapid-secret";
    process.env.MEDIUM_RAPIDAPI_HOST = "evil.example.com";
    await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), { status: 503 });
    process.env.MEDIUM_RAPIDAPI_HOST = "medium2.p.rapidapi.com";
    // Draft, unlisted, missing receipt, another user, mismatched remoteID/accountID all rejected before RapidAPI
    await assert.rejects(
      execute(user, { ...analyticsBase, key: randomUUID(), publicationKey: draftPubKey, remoteID: "112233445566" }),
      { status: 422 },
    );
    await assert.rejects(
      execute(user, { ...analyticsBase, key: randomUUID(), publicationKey: unlistedPubKey, remoteID: "aabbccdd1122" }),
      { status: 422 },
    );
    await assert.rejects(
      execute(user, { ...analyticsBase, key: randomUUID(), publicationKey: randomUUID() }),
      { status: 422 },
    );
    await assert.rejects(execute(otherUser, { ...analyticsBase, key: randomUUID() }), { status: 403 });
    await assert.rejects(
      execute(user, { ...analyticsBase, key: randomUUID(), remoteID: "ffffffffffff" }),
      { status: 422 },
    );
    assert.equal(rapidCalls, 0);
    assert.equal(billed.length, billedAfterPublish);

    // 5. Prove medium2 collection NEVER decrypts or refreshes OAuth tokens
    const [savedOAuth] = await db`select encrypted from oauth_accounts where owner_id=${user} and platform='medium'`;
    await db`update oauth_accounts set encrypted='undecryptable-sentinel' where owner_id=${user} and platform='medium'`;
    const refreshesBefore = mediumRefreshCount;

    // Valid public payload -> persists sparse { claps, comments } only (omits views/reads/voters), settles 1 point
    const obs1 = await execute(user, { ...analyticsBase, key: randomUUID() });
    assert.deepEqual(obs1.metrics, { claps: 128, comments: 4 });
    assert.equal(obs1.source, "medium2");
    assert.equal(mediumRefreshCount, refreshesBefore);
    assert.equal(billed.length, billedAfterPublish + 1);

    // Explicit zeroes & valid partial responses
    rapidHandler = (id) => Response.json({ id, claps: 0, responses_count: 0 });
    const obsZero = await execute(user, { ...analyticsBase, key: randomUUID() });
    assert.deepEqual(obsZero.metrics, { claps: 0, comments: 0 });
    rapidHandler = (id) => Response.json({ id, claps: 19, responses_count: null });
    const obsPartial = await execute(user, { ...analyticsBase, key: randomUUID() });
    assert.deepEqual(obsPartial.metrics, { claps: 19 });
    const billedAfterValid = billed.length;

    // Duplicate receipt association on a different local postID rejected with 409 before RapidAPI
    const rapidBeforeDup = rapidCalls;
    await assert.rejects(
      execute(user, { ...analyticsBase, postID: randomUUID(), key: randomUUID() }),
      { status: 409 },
    );
    assert.equal(rapidCalls, rapidBeforeDup);

    // 6. Schema drift, voters-only, coercion traps, cache lag, and malformed mixed payloads bill 0 points
    const badPayloads: Array<{ resp: () => Response; expectedStatus: number }> = [
      { resp: () => Response.json({ id: "deadbeef1234", claps: 10, responses_count: 1 }), expectedStatus: 502 },
      { resp: () => Response.json({ id: "67fa62fc197b", claps: "", responses_count: false }), expectedStatus: 502 },
      { resp: () => Response.json({ id: "67fa62fc197b", claps: 12, responses_count: "bad" }), expectedStatus: 502 },
      { resp: () => Response.json({ id: "67fa62fc197b", claps: null, responses_count: null }), expectedStatus: 422 },
      { resp: () => Response.json({ id: "67fa62fc197b", voters: 40, views: 500, reads: 200 }), expectedStatus: 422 },
      { resp: () => Response.json({ error: "Article not found" }, { status: 200 }), expectedStatus: 422 },
      { resp: () => Response.json({ error: "Invalid article_id" }, { status: 200 }), expectedStatus: 422 },
      { resp: () => Response.json({ error: "Not found" }, { status: 404 }), expectedStatus: 422 },
    ];
    for (const item of badPayloads) {
      rapidHandler = () => item.resp();
      const releasesBefore = releases;
      await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), {
        status: item.expectedStatus,
      });
      assert.equal(releases, releasesBefore + 1);
      assert.equal(billed.length, billedAfterValid);
    }

    // 7. Gateway/outage errors (401/403/429/502 HTML/network timeout) -> 503, 0 pts, restore remaining even when remaining=1
    const scheduleRes = await execute(user, {
      action: "schedule",
      platform: "medium",
      accountID: "author123",
      postID,
      remoteID: "67fa62fc197b",
      publishedAt: Date.now() / 1000 - 3600,
      expiresAt: null,
      expectedPrice: prices().analytics,
      sixHourly: true,
      maxRefreshes: 1,
      publicationKey: publicPubKey,
      consent: true,
    });
    assert.equal(scheduleRes.remaining, 1);
    assert.equal(scheduleRes.maxCostPoints, prices().analytics);

    const outageCases: Array<() => Response | Promise<Response>> = [
      () => Response.json({ message: "Invalid API key" }, { status: 401 }),
      () => Response.json({ message: "You are not subscribed to this API." }, { status: 403 }),
      () => new Response("<html>Bad Gateway</html>", { status: 502, headers: { "content-type": "text/html" } }),
      () => Promise.reject(new Error("ETIMEDOUT")),
      () =>
        Response.json(
          { message: "Rate limit exceeded" },
          { status: 429, headers: { "retry-after": "120" } },
        ),
    ];
    for (const makeResp of outageCases) {
      // Clear any previous quota breaker so we exercise each provider failure cleanly
      await db`delete from provider_usage where scope='global' and window_key='status'`;
      await db`update post_schedules set due=unixepoch()-60 where owner_id=${user} and post_id=${postID}`;
      rapidHandler = () => makeResp();
      const releasesBefore = releases;
      await runDue();
      assert.equal(releases, releasesBefore + 1);
      assert.equal(billed.length, billedAfterValid);
      const h = await execute(user, { action: "history", postID });
      // Schedule MUST stay alive with remaining restored to 1!
      assert.equal(h.remaining, 1);
    }

    // Circuit breaker from 429 blocks immediate retries until reset while manual logging stays free & working
    await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), { status: 503 });
    const manualDuringOutage = await execute(user, {
      action: "record",
      postID,
      key: randomUUID(),
      platform: "medium",
      metrics: { views: 150, reads: 60 },
    });
    assert.deepEqual(manualDuringOutage.metrics, { views: 150, reads: 60 });

    // 8. Clear breaker, verify cancellation mid-flight does not resurrect schedule
    await db`delete from provider_usage where scope='global' and window_key='status'`;
    await db`update post_schedules set due=unixepoch()-60 where owner_id=${user} and post_id=${postID}`;
    let releaseSlow!: () => void;
    rapidHandler = () =>
      new Promise<Response>((resolve) => {
        releaseSlow = () => resolve(Response.json({ message: "temp outage" }, { status: 503 }));
      });
    const inFlight = runDue();
    await new Promise((r) => setTimeout(r, 40));
    await execute(user, { action: "pause", postID });
    releaseSlow();
    await inFlight;
    assert.equal((await execute(user, { action: "history", postID })).remaining, 0);

    // 9. Price change pauses/clears schedule and requires renewed consent
    await execute(user, {
      action: "schedule",
      platform: "medium",
      accountID: "author123",
      postID,
      remoteID: "67fa62fc197b",
      publishedAt: Date.now() / 1000 - 3600,
      expiresAt: null,
      expectedPrice: 1,
      sixHourly: true,
      maxRefreshes: 2,
      publicationKey: publicPubKey,
      consent: true,
    });
    process.env.POST_POINTS_ANALYTICS = "2";
    await runDue();
    assert.equal((await execute(user, { action: "history", postID })).remaining, 0);
    process.env.POST_POINTS_ANALYTICS = "1";

    // 10. Atomic per-user daily spending limit under concurrent requests
    process.env.MEDIUM_RAPIDAPI_USER_DAILY_LIMIT = "1";
    await db`delete from provider_usage`;
    rapidHandler = (id) => Response.json({ id, claps: 300, responses_count: 10 });
    const concurrent = await Promise.allSettled([
      execute(user, { ...analyticsBase, key: randomUUID() }),
      execute(user, { ...analyticsBase, key: randomUUID() }),
    ]);
    assert.equal(concurrent.filter((r) => r.status === "fulfilled").length, 1);
    assert.equal(concurrent.filter((r) => r.status === "rejected").length, 1);

    // 11. Restore OAuth row, check capabilities restorableReceipt, then disconnect
    await db`update oauth_accounts set encrypted=${savedOAuth.encrypted} where owner_id=${user} and platform='medium'`;
    const caps = await execute(user, {
      action: "trackingCapabilities",
      platform: "medium",
      remoteID: "67fa62fc197b",
    });
    assert.equal(caps.available, true);
    assert.equal(caps.restorableReceipt?.publicationKey, publicPubKey);

    await execute(user, { action: "disconnect", platform: "medium", accountID: "author123" });
    await assert.rejects(execute(user, { ...analyticsBase, key: randomUUID() }), { status: 403 });
  } finally {
    globalThis.fetch = original;
    for (const [k, v] of Object.entries(savedEnv)) {
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
    }
    database().close();
  }
});
