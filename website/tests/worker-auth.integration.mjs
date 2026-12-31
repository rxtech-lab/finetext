import assert from "node:assert/strict";
import { randomBytes } from "node:crypto";
import { test } from "node:test";
import { unstable_dev } from "wrangler";

// Run the built routes in workerd. Node and Bun accept Cipheriv inputs that Workers rejects.
test("Worker starts RxLab sign-in and reads the pending cookie on return", async (t) => {
  const worker = await unstable_dev(".open-next/worker.js", {
    local: true,
    logLevel: "error",
    persist: false,
    vars: {
      FLOWCY_OAUTH_CLIENT_ID: "test-client",
      POST_TRACKING_KEY: randomBytes(32).toString("base64"),
      OAUTH_BROKER_PUBLIC_ORIGIN: "https://finetext.app",
    },
    experimental: { disableExperimentalWarning: true },
  });
  t.after(() => worker.stop());

  const login = await worker.fetch("/api/auth/login?locale=zh-CN", { redirect: "manual" });
  assert.equal(login.status, 302);
  const target = new URL(login.headers.get("location"));
  assert.equal(target.origin, "https://auth.rxlab.app");
  assert.equal(target.pathname, "/api/oauth/authorize");
  assert.equal(target.searchParams.get("client_id"), "test-client");
  assert.equal(target.searchParams.get("redirect_uri"), "https://finetext.app/api/auth/callback");
  assert.equal(target.searchParams.get("code_challenge_method"), "S256");
  assert.ok(target.searchParams.get("code_challenge"));
  const cookie = login.headers.get("set-cookie");
  assert.match(cookie, /^finetext-oauth=.+?;/);
  assert.match(cookie, /HttpOnly/i);

  // A canceled login needs no real account. Only a readable cookie restores the non-default locale.
  const state = target.searchParams.get("state");
  assert.ok(state);
  const callback = await worker.fetch(`/api/auth/callback?error=access_denied&state=${state}`, {
    redirect: "manual",
    headers: { Cookie: cookie.split(";")[0] },
  });
  assert.equal(callback.status, 302);
  assert.equal(callback.headers.get("location"), "https://finetext.app/zh-CN?signin=failed");
});
