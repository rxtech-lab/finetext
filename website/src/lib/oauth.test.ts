import assert from "node:assert/strict";
import { test } from "node:test";
import {
  buildAuthorizeURL,
  exchangeAuthorizationCode,
  platforms,
  refreshPlatformToken,
} from "./oauth-platforms";
import { requestSchema } from "./posts/contracts";

test("all provider logins use server callbacks and never expose secrets", async () => {
  const env = {
    OAUTH_BROKER_PUBLIC_ORIGIN: "https://finetext.app",
    THREADS_CLIENT_SECRET: "private",
    META_APP_SECRET: "private",
    TIKTOK_CLIENT_SECRET: "private",
    LINKEDIN_CLIENT_SECRET: "private",
    THREADS_CLIENT_ID: "threads",
    META_APP_ID: "meta",
    LINKEDIN_CLIENT_ID: "li",
    TIKTOK_CLIENT_KEY: "tt",
    X_OAUTH_CLIENT_ID: "x",
    X_OAUTH_CLIENT_SECRET: "private",
    GMAIL_OAUTH_CLIENT_ID: "gmail",
    GMAIL_OAUTH_CLIENT_SECRET: "private",
    YOUTUBE_OAUTH_CLIENT_ID: "youtube",
    YOUTUBE_OAUTH_CLIENT_SECRET: "private",
    OUTLOOK_OAUTH_CLIENT_ID: "outlook",
    OUTLOOK_OAUTH_CLIENT_SECRET: "private",
    OUTLOOK_OAUTH_TENANT_ID: "common",
    MEDIUM_CLIENT_ID: "medium",
    MEDIUM_CLIENT_SECRET: "private",
  };
  const old = new Map(Object.keys(env).map((k) => [k, process.env[k]]));
  const original = globalThis.fetch;
  const common = {
    state: "challenge-state",
    codeChallenge: "challenge",
    requestOrigin: "https://untrusted.invalid",
    grantPublishing: true,
    grantAnalytics: true,
  };
  try {
    Object.assign(process.env, env);
    for (const platform of platforms) {
      const url = new URL(buildAuthorizeURL({ ...common, platform }));
      assert.equal(url.protocol, "https:");
      assert.equal(url.searchParams.get("state"), common.state);
      assert.equal(
        url.searchParams.get("redirect_uri"),
        "https://finetext.app/api/oauth/" + platform + "/callback",
      );
      assert.ok(!url.href.includes("private"));
      if (["x", "gmail", "youtube", "outlook", "tiktok"].includes(platform)) {
        assert.equal(url.searchParams.get("code_challenge_method"), "S256");
        assert.equal(url.searchParams.get("code_challenge"), common.codeChallenge);
      }
    }
    for (const platform of ["gmail", "outlook", "youtube"] as const) {
      const url = new URL(buildAuthorizeURL({ ...common, platform }));
      const scope = url.searchParams.get("scope")!;
      const permission = { gmail: "gmail.send", outlook: "Mail.Send", youtube: "youtube.upload" }[platform];
      assert.ok(scope.includes(permission));
      assert.ok(
        !new URL(buildAuthorizeURL({ ...common, platform, grantPublishing: false })).searchParams
          .get("scope")!
          .includes(permission),
      );
      globalThis.fetch = (async (input, init) => {
        if (init?.method === "POST") {
          const form = new URLSearchParams(String(init.body));
          assert.equal(form.get("client_id"), platform);
          assert.equal(form.get("client_secret"), "private");
          if (form.get("grant_type") === "authorization_code") {
            assert.equal(form.get("code_verifier"), "verifier");
            assert.equal(form.get("redirect_uri"), url.searchParams.get("redirect_uri"));
            return Response.json({ access_token: "access", refresh_token: "rotate", scope });
          }
          assert.equal(form.get("refresh_token"), "rotate");
          return Response.json({ access_token: "new" });
        }
        assert.equal(new Headers(init?.headers).get("Authorization"), "Bearer access");
        const host = new URL(String(input)).hostname;
        if (host === "www.googleapis.com")
          return Response.json({ items: [{ id: "channel", snippet: { title: "Video" } }] });
        if (host === "openidconnect.googleapis.com")
          return Response.json({ sub: "google", email: "test@example.org" });
        assert.equal(host, "graph.microsoft.com");
        return Response.json({ id: "microsoft", mail: "test@example.org" });
      }) as typeof fetch;
      const result = await exchangeAuthorizationCode({
        ...common,
        platform,
        codeVerifier: "verifier",
        code: "code",
      });
      assert.equal(
        result.remoteAccountID,
        { gmail: "google", outlook: "microsoft", youtube: "channel" }[platform],
      );
      assert.equal(result.publishingPermission, "direct");
      assert.equal(result.analyticsPermission, platform === "youtube" ? "active" : "noAccess");
      const next = await refreshPlatformToken({ platform, refreshToken: result.refreshToken });
      assert.equal(next.accessToken, "new");
      assert.equal(next.refreshToken, "rotate");
    }
  } finally {
    globalThis.fetch = original;
    for (const [k, v] of old)
      if (v === undefined) delete process.env[k];
      else process.env[k] = v;
  }
});

test("mail cannot provide sender credentials or inject headers", () => {
  const email = {
    action: "email",
    platform: "gmail",
    accountID: "google",
    to: ["user@example.org"],
    cc: [],
    bcc: [],
    subject: "Hello",
    body: "Test",
  };
  assert.ok(requestSchema.safeParse(email).success);
  for (const extra of [
    { subject: "Hello\r\nBcc: bad@example.org" },
    { token: "fake" },
    { handle: "fake@example.org" },
    { to: [] },
    { platform: "x" },
  ]) {
    assert.ok(!requestSchema.safeParse({ ...email, ...extra }).success);
  }
});
