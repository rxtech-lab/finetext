// Run separately so the Next cookie store and AI SDK replacements stay in this test process.
import { mock, test, expect, afterEach } from "bun:test";
import { randomBytes } from "node:crypto";

process.env.POST_TRACKING_KEY = randomBytes(32).toString("base64");
process.env.TURSO_DATABASE_URL = "file::memory:";
const jar = new Map();
mock.module("next/headers", () => ({
  cookies: async () => ({
    get: (key) => jar.has(key) ? { value: jar.get(key) } : undefined,
    set: (key, value) => jar.set(key, value),
    delete: (key) => jar.delete(key),
  }),
}));
mock.module("ai", () => ({
  experimental_decide: async () => { throw new Error("No grading in this test"); },
  streamText: () => ({ stream: [{ type: "text-delta", text: "Free result" }] }),
}));

const { database, seal } = await import("../src/lib/posts/storage");
const { POST } = await import("../src/app/api/rewrite/route");
const { rewriteAccount } = await import("../src/app/actions");
const db = database();
await db.executeMultiple(await Bun.file(new URL("../scripts/posts.sql", import.meta.url)).text());
const original = globalThis.fetch;
afterEach(async () => {
  globalThis.fetch = original;
  jar.clear();
  await db.execute("delete from provider_usage");
});

function signIn(plan, status = 200, chatStatus = 200) {
  const calls = [];
  jar.set("finetext-session", seal("web", "finetext-session", {
    access: "sample-token", name: "Test", expires: Date.now() + 120000,
  }));
  globalThis.fetch = async (url, options) => {
    expect(options.headers.Authorization).toBe("Bearer sample-token");
    expect(options.cache).toBe("no-store");
    calls.push(url);
    if (url === "https://flowcy.dev/api/v1/subscriptions") return Response.json(plan, { status });
    expect(url).toBe("https://flowcy.dev/api/v1/agent/chat");
    expect(options.headers["X-Flowcy-Require-Subscription"]).toBe("true");
    if (chatStatus !== 200) return Response.json({ code: "allowance_insufficient" }, { status: chatStatus });
    return new Response('{"type":"text","text":"Paid result"}\n{"type":"finish"}\n');
  };
  return calls;
}
async function rewrite() {
  const response = await POST(new Request("http://localhost/api/rewrite", {
    method: "POST", headers: { origin: "http://localhost", host: "localhost" },
    body: JSON.stringify({ text: "A sentence", preset: "native", locale: "en" }),
  }));
  return JSON.parse((await response.text()).trim().split("\n").at(-1));
}
const quota = async () => (await db.execute("select * from provider_usage")).rows;

for (const status of ["active", "trialing"]) {
  test(`Flowcy ${status} uses chat before any free rewrite or visitor check`, async () => {
    const calls = signIn({ tier: "plus", status });
    expect(await rewriteAccount()).toEqual({ name: "Test", freeLeft: null });
    expect(await rewrite()).toMatchObject({ type: "done", text: "Paid result" });
    expect(calls.at(-1)).toBe("https://flowcy.dev/api/v1/agent/chat");
    expect(jar.has("finetext-visitor")).toBe(false);
    expect(await quota()).toHaveLength(0);
  });
}

test("an exhausted plan and a failed subscription check never spend free quota", async () => {
  signIn({ tier: "plus", status: "active" }, 200, 429);
  expect(await rewrite()).toMatchObject({ code: "limit" });
  signIn({}, 503);
  expect(await rewrite()).toMatchObject({ code: "failed" });
  signIn({}, 401);
  expect(await rewrite()).toMatchObject({ code: "signin" });
  signIn({});
  expect(await rewrite()).toMatchObject({ code: "failed" });
  expect(await quota()).toHaveLength(0);
});

test("free and inactive accounts share the existing browser quota with guests", async () => {
  expect(await rewrite()).toMatchObject({ text: "Free result" });
  signIn({ tier: "free", status: "active" });
  expect(await rewrite()).toMatchObject({ text: "Free result" });
  signIn({ tier: "plus", status: "canceled" });
  expect(await rewrite()).toMatchObject({ text: "Free result" });
  expect(await rewriteAccount()).toEqual({ name: "Test", freeLeft: 7 });
  signIn({ tier: "plus", status: "active" });
  expect(await rewrite()).toMatchObject({ text: "Paid result" });
  expect((await quota()).find((row) => row.window_key === "total").used).toBe(3);
});
