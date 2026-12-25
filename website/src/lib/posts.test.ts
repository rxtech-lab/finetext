import { test } from "node:test";
import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { requestSchema, publicationKind, type Publish } from "./posts/contracts";
import { checkout, prices, wallet } from "./posts/billing";
import { analytics } from "./posts/provider";
import { publish } from "./posts/publish";
import { POST } from "../app/api/posts/route";
import { upload, type Attachment } from "./posts/media";

const base = { platform: "x", accountID: "123", handle: "test", token: "social-token" } as const;
const post: Publish = {
  ...base,
  action: "publish",
  key: randomUUID(),
  title: "",
  caption: "A post",
  hashtags: [],
  visibility: "public",
  description: "",
  media: [],
};
const image: Attachment = {
  id: randomUUID(),
  size: 5,
  mime: "image/jpeg",
  url: "https://media.invalid/test",
  bytes: async (start = 0, end = 4) => new Uint8Array([0, 1, 2, 3, 4].slice(start, end + 1)),
};

test("only the server chooses identity and prices", async () => {
  assert.equal((await POST(new Request("https://finetext.app/api/posts", { method: "POST" }))).status, 401);
  const { token, handle, ...clientPost } = post;
  assert.ok(requestSchema.safeParse(clientPost).success);
  for (const extra of [
    { token },
    { handle },
    { amount: 0 },
    { rxlabUserId: "other" },
    { media: [{ ...image, url: "https://example.org" }] },
  ])
    assert.equal(requestSchema.safeParse({ ...clientPost, ...extra }).success, false);
  assert.equal(publicationKind(post), "text");
  assert.equal(publicationKind({ ...post, media: [image] }), "image");
  assert.equal(
    publicationKind({ ...post, platform: "youtube", media: [{ ...image, mime: "video/mp4" }] }),
    "video",
  );
  assert.throws(() => publicationKind({ ...post, platform: "youtube" }));
  assert.equal(prices().status, 0);
});

test("R2 uploads bind the bucket, owner, length, type and overwrite protection", async () => {
  const env = {
    R2_ACCOUNT_ID: "a".repeat(32),
    R2_ACCESS_KEY_ID: "test-r2",
    R2_SECRET_ACCESS_KEY: "test-secret",
    POST_MEDIA_BUCKET: "test-bucket",
  };
  const old = Object.fromEntries(Object.keys(env).map((k) => [k, process.env[k]]));
  try {
    Object.assign(process.env, env);
    const ticket = await upload("test", { mime: "image/jpeg", size: 128 });
    const url = new URL(ticket.url);
    assert.equal(url.origin, `https://${env.R2_ACCOUNT_ID}.r2.cloudflarestorage.com`);
    assert.match(url.pathname, /^\/test-bucket\/posts\/[a-f0-9]{64}\//);
    assert.ok(url.pathname.endsWith("/" + ticket.id));
    assert.equal(url.searchParams.get("X-Amz-Expires"), "900");
    assert.match(url.searchParams.get("X-Amz-Credential")!, /^test-r2\/\d{8}\/auto\/s3\/aws4_request$/);
    assert.match(
      url.searchParams.get("X-Amz-SignedHeaders")!,
      /content-length;content-type;host;if-none-match/,
    );
    process.env.R2_ACCOUNT_ID = "invalid.example.org";
    await assert.rejects(upload("test", { mime: "image/jpeg", size: 128 }), /Invalid R2 account/);
    process.env.R2_ACCOUNT_ID = env.R2_ACCOUNT_ID;
    delete process.env.R2_SECRET_ACCESS_KEY;
    await assert.rejects(upload("test", { mime: "image/jpeg", size: 128 }), /configuration is incomplete/);
  } finally {
    for (const [k, v] of Object.entries(old))
      if (v == null) delete process.env[k];
      else process.env[k] = v;
  }
});

test("eligible packs and available balance are user-scoped, checkout rejects unknown products", async () => {
  const original = globalThis.fetch;
  const key = process.env.RXSUBSCRIPTION_SECRET_KEY;
  const pack = {
    name: "Test",
    amount: 100,
    currency: "USD",
    priceAmountCents: 199,
    unit: "points",
    eligible: true,
    id: "pack",
  };
  process.env.RXSUBSCRIPTION_SECRET_KEY = "test";
  globalThis.fetch = (async (url, init) => {
    assert.equal(new Headers(init?.headers).get("X-Api-Key"), "test");
    if (String(url).endsWith("checkout")) {
      assert.deepEqual(JSON.parse(String(init?.body)), { rxlabUserId: "me", kind: "topup", topupId: "pack" });
      return Response.json({ checkoutUrl: "https://checkout.stripe.com/test" });
    }
    assert.match(String(url), /rxlabUserId=me/);
    return Response.json({
      balances: [{ unit: "points", available: 12 }],
      topups: [pack, { ...pack, id: "off", eligible: false }, { ...pack, unit: "other" }],
    });
  }) as typeof fetch;
  try {
    const result = await wallet("me");
    assert.equal(result.balance, 12);
    assert.deepEqual(result.topups, [pack]);
    await assert.rejects(checkout("me", "off"));
    assert.equal((await checkout("me", "pack")).url, "https://checkout.stripe.com/test");
  } finally {
    globalThis.fetch = original;
    if (key == null) delete process.env.RXSUBSCRIPTION_SECRET_KEY;
    else process.env.RXSUBSCRIPTION_SECRET_KEY = key;
  }
});

test("native metrics preserve zeros on all seven platforms", async () => {
  const original = globalThis.fetch;
  globalThis.fetch = (async (url, init) => {
    assert.equal(new Headers(init?.headers).get("authorization"), "Bearer social-token");
    const host = new URL(String(url)).hostname;
    if (host === "api.x.com") return Response.json({ data: { public_metrics: { like_count: 0 } } });
    if (host === "api.linkedin.com") return Response.json({ elements: [{ count: 0 }] });
    if (host === "www.googleapis.com") return Response.json({ items: [{ statistics: { viewCount: "0" } }] });
    if (host === "open.tiktokapis.com") return Response.json({ data: { videos: [{ view_count: 0 }] } });
    return Response.json({
      comments: { summary: { total_count: 0 } },
      data: [{ name: "likes", values: [{ value: 0 }] }],
    });
  }) as typeof fetch;
  try {
    for (const platform of [
      "x",
      "threads",
      "instagram",
      "facebook",
      "linkedin",
      "youtube",
      "tiktok",
    ] as const) {
      const result = await analytics({
        ...base,
        platform,
        action: "analytics",
        remoteID: "123",
        publishedAt: 1,
        key: randomUUID(),
        postID: randomUUID(),
      });
      assert.equal(Object.values(result.metrics)[0], 0);
    }
  } finally {
    globalThis.fetch = original;
  }
});

test("LinkedIn validates part ranges and receipts and never sends a post before the video is available", async () => {
  const original = globalThis.fetch;
  let failure = "",
    posts = 0;
  globalThis.fetch = (async (url, init) => {
    const target = String(url);
    const headers = new Headers(init?.headers);
    if (init?.method === "PUT") {
      assert.equal(headers.get("authorization"), null);
      assert.deepEqual(Array.from(init.body as Uint8Array), target.endsWith("1") ? [0, 1, 2] : [3, 4]);
      return new Response(null, { headers: failure === "etag" ? {} : { etag: '"abc"' } });
    }
    assert.equal(headers.get("linkedin-version"), "202611");
    if (target.endsWith("initializeUpload"))
      return Response.json({
        value: {
          video: "urn:li:video:1",
          uploadInstructions: [
            { firstByte: 0, lastByte: 2, uploadUrl: "https://www.linkedin.com/1" },
            { firstByte: failure === "range" ? 4 : 3, lastByte: 5, uploadUrl: "https://www.linkedin.com/2" },
          ],
        },
      });
    if (target.endsWith("finalizeUpload")) return Response.json({});
    if (init?.method === "GET")
      return Response.json({ status: failure === "processing" ? "PROCESSING_FAILED" : "AVAILABLE" });
    posts++;
    assert.deepEqual(JSON.parse(String(init?.body)).content.media, { id: "urn:li:video:1" });
    return new Response(null, {
      status: 201,
      headers: failure === "receipt" ? {} : { "x-restli-id": "urn:li:share:22" },
    });
  }) as typeof fetch;
  try {
    const send = () => publish({ ...post, platform: "linkedin" }, [{ ...image, mime: "video/mp4" }]);
    for (failure of ["etag", "range", "processing"]) await assert.rejects(send(), { status: 422 });
    assert.equal(posts, 0);
    failure = "receipt";
    await assert.rejects(send(), { status: 409 });
    failure = "";
    assert.equal((await send()).remotePostID, "urn:li:share:22");
    assert.equal(posts, 2);
  } finally {
    globalThis.fetch = original;
  }
});

test("publishing dispatches to each social destination and preserves processing receipts", async () => {
  const original = globalThis.fetch;
  const video = { ...image, mime: "video/mp4" as const };
  const posted: string[] = [];
  globalThis.fetch = (async (input, init) => {
    const url = new URL(String(input));
    const path = url.pathname;
    if (init?.method === "PUT") {
      assert.equal(new Headers(init.headers).get("authorization"), null);
      assert.equal(new Headers(init.headers).get("content-range"), "bytes 0-4/5");
      return Response.json({ id: "yt" });
    }
    if (init?.method === "POST") posted.push(path);
    if (path.endsWith("/tweets")) return Response.json({ data: { id: "x" } });
    if (path.endsWith("/media") || path.endsWith("/threads")) return Response.json({ id: "container" });
    if (path.endsWith("/container")) return Response.json({ status_code: "FINISHED" });
    if (path.endsWith("/media_publish") || path.endsWith("/threads_publish"))
      return Response.json({ id: "graph" });
    if (path.endsWith("/graph")) return Response.json({ permalink: "https://www.instagram.com/p/test/" });
    if (path.endsWith("/feed")) return Response.json({ id: "fb" });
    if (path.endsWith("/videos"))
      return new Response(null, { headers: { location: "https://www.googleapis.com/upload/test" } });
    if (path.endsWith("/init/"))
      return Response.json({
        data: { publish_id: "tk", upload_url: "https://open.tiktokapis.com/upload/test" },
      });
    if (path.endsWith("/posts"))
      return new Response(null, { status: 201, headers: { "x-restli-id": "urn:li:share:100" } });
    throw new Error("Unexpected path " + path);
  }) as typeof fetch;
  try {
    for (const platform of [
      "x",
      "threads",
      "facebook",
      "instagram",
      "linkedin",
      "youtube",
      "tiktok",
    ] as const) {
      const files =
        platform === "instagram" ? [image] : ["youtube", "tiktok"].includes(platform) ? [video] : [];
      const result = await publish({ ...post, platform, media: files }, files);
      assert.ok(result.remotePostID);
      assert.equal(result.state, files[0] === video ? "processing" : "published");
    }
    assert.equal(posted.length, 9);
  } finally {
    globalThis.fetch = original;
  }
});
