export const platforms = [
  "x",
  "youtube",
  "gmail",
  "outlook",
  "threads",
  "instagram",
  "facebook",
  "linkedin",
  "tiktok",
  "medium",
] as const;
export type BrokerPlatform = (typeof platforms)[number];

export function isBrokerPlatform(value: string): value is BrokerPlatform {
  return platforms.some((p) => p === value);
}

export interface BrokerExchangeResult {
  remoteAccountID: string;
  handle: string;
  displayName: string;
  accountKind: string;
  accessToken: string;
  refreshToken: string | null;
  expiresIn: number | null;
  grantedScopes: string[];
  publishingPermission: string;
  analyticsPermission: string;
}

export interface BrokerRefreshResult {
  accessToken: string;
  refreshToken: string | null;
  expiresIn: number | null;
}

function getEnv(name: string): string {
  const val = process.env[name]?.trim();
  if (!val) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return val;
}

export function getCallbackURL(requestOrigin: string, platform: BrokerPlatform): string {
  const base = process.env.OAUTH_BROKER_PUBLIC_ORIGIN?.trim() || requestOrigin;
  return `${base.replace(/\/$/, "")}/api/oauth/${platform}/callback`;
}

export function buildAuthorizeURL(params: {
  platform: BrokerPlatform;
  requestOrigin: string;
  state: string;
  codeChallenge: string;
  grantPublishing: boolean;
  grantAnalytics: boolean;
}): string {
  const { platform, requestOrigin, state, codeChallenge, grantPublishing, grantAnalytics } = params;
  const redirectURI = getCallbackURL(requestOrigin, platform);

  switch (platform) {
    case "x":
    case "youtube":
    case "gmail":
    case "outlook": {
      const config = pkceProvider(platform, grantPublishing, grantAnalytics);
      const url = new URL(config.authorize);
      url.search = new URLSearchParams({
        client_id: config.id,
        redirect_uri: redirectURI,
        response_type: "code",
        state,
        scope: config.scopes.join(" "),
        code_challenge: codeChallenge,
        code_challenge_method: "S256",
      }).toString();
      if (platform === "gmail" || platform === "youtube") {
        url.searchParams.set("access_type", "offline");
        url.searchParams.set("prompt", "select_account consent");
      }
      if (platform === "outlook") url.searchParams.set("prompt", "select_account");
      return url.toString();
    }
    case "threads": {
      const clientID = getEnv("THREADS_CLIENT_ID");
      getEnv("THREADS_CLIENT_SECRET");
      const scopes = ["threads_basic"];
      if (grantPublishing) scopes.push("threads_content_publish");
      if (grantAnalytics) scopes.push("threads_manage_insights");
      const url = new URL("https://threads.net/oauth/authorize");
      url.searchParams.set("client_id", clientID);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(","));
      url.searchParams.set("response_type", "code");
      url.searchParams.set("state", state);
      return url.toString();
    }

    case "instagram": {
      const clientID = getEnv("META_APP_ID");
      getEnv("META_APP_SECRET");
      const scopes = ["instagram_basic", "pages_show_list", "pages_read_engagement"];
      if (grantPublishing) scopes.push("instagram_content_publish");
      if (grantAnalytics) scopes.push("instagram_manage_insights");
      const url = new URL("https://www.facebook.com/v21.0/dialog/oauth");
      url.searchParams.set("client_id", clientID);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(","));
      url.searchParams.set("response_type", "code");
      url.searchParams.set("state", state);
      return url.toString();
    }

    case "facebook": {
      const clientID = getEnv("META_APP_ID");
      getEnv("META_APP_SECRET");
      const scopes = ["pages_show_list"];
      if (grantPublishing) scopes.push("pages_manage_posts");
      if (grantAnalytics) scopes.push("pages_read_engagement", "read_insights");
      const url = new URL("https://www.facebook.com/v21.0/dialog/oauth");
      url.searchParams.set("client_id", clientID);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(","));
      url.searchParams.set("response_type", "code");
      url.searchParams.set("state", state);
      return url.toString();
    }

    case "linkedin": {
      const clientID = getEnv("LINKEDIN_CLIENT_ID");
      getEnv("LINKEDIN_CLIENT_SECRET");
      const scopes = ["openid", "profile"];
      if (grantPublishing) scopes.push("w_member_social");
      if (grantAnalytics && process.env.LINKEDIN_COMMUNITY_API_ENABLED === "1") {
        scopes.push("r_member_postAnalytics");
      }
      const url = new URL("https://www.linkedin.com/oauth/v2/authorization");
      url.searchParams.set("response_type", "code");
      url.searchParams.set("client_id", clientID);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(" "));
      url.searchParams.set("state", state);
      return url.toString();
    }

    case "tiktok": {
      const clientKey = getEnv("TIKTOK_CLIENT_KEY");
      getEnv("TIKTOK_CLIENT_SECRET");
      const scopes = ["user.info.basic"];
      if (grantAnalytics) scopes.push("video.list");
      if (grantPublishing) scopes.push("video.publish", "video.upload");
      const url = new URL("https://www.tiktok.com/v2/auth/authorize/");
      url.searchParams.set("client_key", clientKey);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(","));
      url.searchParams.set("response_type", "code");
      url.searchParams.set("state", state);
      url.searchParams.set("code_challenge", codeChallenge);
      url.searchParams.set("code_challenge_method", "S256");
      return url.toString();
    }

    case "medium": {
      const clientID = getEnv("MEDIUM_CLIENT_ID");
      getEnv("MEDIUM_CLIENT_SECRET");
      const scopes = ["basicProfile"];
      if (grantPublishing) scopes.push("publishPost");
      const url = new URL("https://medium.com/m/oauth/authorize");
      url.searchParams.set("client_id", clientID);
      url.searchParams.set("redirect_uri", redirectURI);
      url.searchParams.set("scope", scopes.join(","));
      url.searchParams.set("response_type", "code");
      url.searchParams.set("state", state);
      return url.toString();
    }
  }
}

export async function exchangeAuthorizationCode(params: {
  platform: BrokerPlatform;
  requestOrigin: string;
  code: string;
  codeVerifier: string;
  grantPublishing: boolean;
  grantAnalytics: boolean;
}): Promise<BrokerExchangeResult> {
  const { platform, requestOrigin, code, codeVerifier, grantPublishing, grantAnalytics } = params;
  const redirectURI = getCallbackURL(requestOrigin, platform);

  switch (platform) {
    case "x":
    case "youtube":
    case "gmail":
    case "outlook":
      return exchangePKCE(platform, code, redirectURI, codeVerifier, grantPublishing, grantAnalytics);
    case "threads":
      return exchangeThreads(code, redirectURI, grantPublishing, grantAnalytics);
    case "instagram":
      return exchangeInstagram(code, redirectURI, grantPublishing, grantAnalytics);
    case "facebook":
      return exchangeFacebook(code, redirectURI, grantPublishing, grantAnalytics);
    case "linkedin":
      return exchangeLinkedIn(code, redirectURI, grantPublishing, grantAnalytics);
    case "tiktok":
      return exchangeTikTok(code, redirectURI, codeVerifier, grantPublishing, grantAnalytics);
    case "medium":
      return exchangeMedium(code, redirectURI, grantPublishing);
  }
}

export async function refreshPlatformToken(params: {
  platform: BrokerPlatform;
  refreshToken?: string | null;
  accessToken?: string | null;
}): Promise<BrokerRefreshResult> {
  const { platform, refreshToken, accessToken } = params;

  switch (platform) {
    case "x":
    case "youtube":
    case "gmail":
    case "outlook": {
      if (!refreshToken) throw new Error("Reconnect the account.");
      const token = await pkceToken(platform, { grant_type: "refresh_token", refresh_token: refreshToken });
      return {
        accessToken: token.access_token,
        refreshToken: token.refresh_token || refreshToken,
        expiresIn: token.expires_in ?? 3600,
      };
    }
    case "threads": {
      if (!accessToken) throw new Error("Missing Threads access token to refresh.");
      const url = new URL("https://graph.threads.net/refresh_access_token");
      url.searchParams.set("grant_type", "th_refresh_token");
      url.searchParams.set("access_token", accessToken);
      const data = await fetchJSON<{ access_token: string; expires_in?: number }>(url.toString());
      return { accessToken: data.access_token, refreshToken: null, expiresIn: data.expires_in ?? 5184000 };
    }

    case "instagram":
    case "facebook": {
      if (!accessToken) throw new Error("Missing Meta access token to refresh.");
      const url = new URL("https://graph.facebook.com/v21.0/oauth/access_token");
      url.searchParams.set("grant_type", "fb_exchange_token");
      url.searchParams.set("client_id", getEnv("META_APP_ID"));
      url.searchParams.set("client_secret", getEnv("META_APP_SECRET"));
      url.searchParams.set("fb_exchange_token", accessToken);
      const data = await fetchJSON<{ access_token: string; expires_in?: number }>(url.toString());
      return { accessToken: data.access_token, refreshToken: null, expiresIn: data.expires_in ?? 5184000 };
    }

    case "linkedin": {
      if (!refreshToken) throw new Error("Missing LinkedIn refresh token.");
      const data = await postFormJSON<{ access_token: string; refresh_token?: string; expires_in?: number }>(
        "https://www.linkedin.com/oauth/v2/accessToken",
        {
          grant_type: "refresh_token",
          refresh_token: refreshToken,
          client_id: getEnv("LINKEDIN_CLIENT_ID"),
          client_secret: getEnv("LINKEDIN_CLIENT_SECRET"),
        },
      );
      return {
        accessToken: data.access_token,
        refreshToken: data.refresh_token ?? refreshToken,
        expiresIn: data.expires_in ?? 5184000,
      };
    }

    case "tiktok": {
      if (!refreshToken) throw new Error("Missing TikTok refresh token.");
      const data = await postFormJSON<{ access_token: string; refresh_token?: string; expires_in?: number }>(
        "https://open.tiktokapis.com/v2/oauth/token/",
        {
          client_key: getEnv("TIKTOK_CLIENT_KEY"),
          client_secret: getEnv("TIKTOK_CLIENT_SECRET"),
          grant_type: "refresh_token",
          refresh_token: refreshToken,
        },
      );
      return {
        accessToken: data.access_token,
        refreshToken: data.refresh_token ?? refreshToken,
        expiresIn: data.expires_in ?? 86400,
      };
    }

    case "medium": {
      if (!refreshToken) throw new Error("Missing Medium refresh token.");
      const data = await postFormJSON<{
        access_token: string;
        refresh_token?: string;
        expires_in?: number;
        expires_at?: number;
      }>("https://api.medium.com/v1/tokens", {
        refresh_token: refreshToken,
        client_id: getEnv("MEDIUM_CLIENT_ID"),
        client_secret: getEnv("MEDIUM_CLIENT_SECRET"),
        grant_type: "refresh_token",
      });
      return {
        accessToken: data.access_token,
        refreshToken: data.refresh_token ?? refreshToken,
        expiresIn: resolveMediumExpiresIn(data.expires_in, data.expires_at),
      };
    }
  }
}

// MARK: - Platform Exchanges

async function exchangeThreads(
  code: string,
  redirectURI: string,
  grantPublishing: boolean,
  grantAnalytics: boolean,
): Promise<BrokerExchangeResult> {
  const clientID = getEnv("THREADS_CLIENT_ID");
  const clientSecret = getEnv("THREADS_CLIENT_SECRET");

  const shortToken = await postFormJSON<{ access_token: string; user_id?: string | number }>(
    "https://graph.threads.net/oauth/access_token",
    {
      client_id: clientID,
      client_secret: clientSecret,
      grant_type: "authorization_code",
      redirect_uri: redirectURI,
      code,
    },
  );

  // Exchange for 60-day long-lived Threads token
  const longURL = new URL("https://graph.threads.net/access_token");
  longURL.searchParams.set("grant_type", "th_exchange_token");
  longURL.searchParams.set("client_secret", clientSecret);
  longURL.searchParams.set("access_token", shortToken.access_token);
  const longToken = await fetchJSON<{ access_token: string; expires_in?: number }>(longURL.toString());

  const meURL = new URL("https://graph.threads.net/v1.0/me");
  meURL.searchParams.set("fields", "id,username,name");
  meURL.searchParams.set("access_token", longToken.access_token);
  const me = await fetchJSON<{ id: string; username?: string; name?: string }>(meURL.toString());

  return {
    remoteAccountID: me.id,
    handle: me.username ? `@${me.username}` : me.id,
    displayName: me.name || me.username || "Threads Account",
    accountKind: "Creator",
    accessToken: longToken.access_token,
    refreshToken: null,
    expiresIn: longToken.expires_in ?? 5184000,
    grantedScopes: [
      "threads_basic",
      ...(grantPublishing ? ["threads_content_publish"] : []),
      ...(grantAnalytics ? ["threads_manage_insights"] : []),
    ],
    publishingPermission: grantPublishing ? "direct" : "missingPermission",
    analyticsPermission: grantAnalytics ? "active" : "noAccess",
  };
}

async function exchangeInstagram(
  code: string,
  redirectURI: string,
  grantPublishing: boolean,
  grantAnalytics: boolean,
): Promise<BrokerExchangeResult> {
  const appID = getEnv("META_APP_ID");
  const appSecret = getEnv("META_APP_SECRET");

  const tokenURL = new URL("https://graph.facebook.com/v21.0/oauth/access_token");
  tokenURL.searchParams.set("client_id", appID);
  tokenURL.searchParams.set("client_secret", appSecret);
  tokenURL.searchParams.set("redirect_uri", redirectURI);
  tokenURL.searchParams.set("code", code);
  const shortToken = await fetchJSON<{ access_token: string }>(tokenURL.toString());

  const longURL = new URL("https://graph.facebook.com/v21.0/oauth/access_token");
  longURL.searchParams.set("grant_type", "fb_exchange_token");
  longURL.searchParams.set("client_id", appID);
  longURL.searchParams.set("client_secret", appSecret);
  longURL.searchParams.set("fb_exchange_token", shortToken.access_token);
  const longToken = await fetchJSON<{ access_token: string; expires_in?: number }>(longURL.toString());

  const pagesURL = new URL("https://graph.facebook.com/v21.0/me/accounts");
  pagesURL.searchParams.set("fields", "id,name,instagram_business_account{id,username,name}");
  pagesURL.searchParams.set("access_token", longToken.access_token);
  const pages = await fetchJSON<{
    data?: Array<{
      id: string;
      name: string;
      instagram_business_account?: { id: string; username?: string; name?: string };
    }>;
  }>(pagesURL.toString());

  const ig = pages.data?.find((p) => p.instagram_business_account)?.instagram_business_account;
  if (!ig) {
    throw new Error(
      "No linked Instagram Professional (Business or Creator) account found on your Facebook Pages.",
    );
  }

  return {
    remoteAccountID: ig.id,
    handle: ig.username ? `@${ig.username}` : ig.id,
    displayName: ig.name || ig.username || "Instagram Professional",
    accountKind: "Professional",
    accessToken: longToken.access_token,
    refreshToken: null,
    expiresIn: longToken.expires_in ?? 5184000,
    grantedScopes: [
      "instagram_basic",
      ...(grantPublishing ? ["instagram_content_publish"] : []),
      ...(grantAnalytics ? ["instagram_manage_insights"] : []),
    ],
    publishingPermission: grantPublishing ? "direct" : "missingPermission",
    analyticsPermission: grantAnalytics ? "active" : "noAccess",
  };
}

async function exchangeFacebook(
  code: string,
  redirectURI: string,
  grantPublishing: boolean,
  grantAnalytics: boolean,
): Promise<BrokerExchangeResult> {
  const appID = getEnv("META_APP_ID");
  const appSecret = getEnv("META_APP_SECRET");

  const tokenURL = new URL("https://graph.facebook.com/v21.0/oauth/access_token");
  tokenURL.searchParams.set("client_id", appID);
  tokenURL.searchParams.set("client_secret", appSecret);
  tokenURL.searchParams.set("redirect_uri", redirectURI);
  tokenURL.searchParams.set("code", code);
  const shortToken = await fetchJSON<{ access_token: string }>(tokenURL.toString());

  const longURL = new URL("https://graph.facebook.com/v21.0/oauth/access_token");
  longURL.searchParams.set("grant_type", "fb_exchange_token");
  longURL.searchParams.set("client_id", appID);
  longURL.searchParams.set("client_secret", appSecret);
  longURL.searchParams.set("fb_exchange_token", shortToken.access_token);
  const longToken = await fetchJSON<{ access_token: string; expires_in?: number }>(longURL.toString());

  const pagesURL = new URL("https://graph.facebook.com/v21.0/me/accounts");
  pagesURL.searchParams.set("fields", "id,name,access_token");
  pagesURL.searchParams.set("access_token", longToken.access_token);
  const pages = await fetchJSON<{
    data?: Array<{ id: string; name: string; access_token?: string }>;
  }>(pagesURL.toString());

  const page = pages.data?.[0];
  if (!page || !page.access_token) {
    throw new Error("No managed Facebook Page found for this account.");
  }

  return {
    remoteAccountID: page.id,
    handle: page.name,
    displayName: page.name,
    accountKind: "Managed Page",
    accessToken: page.access_token,
    refreshToken: null,
    expiresIn: null, // Page tokens derived from long-lived user tokens do not expire until revoked
    grantedScopes: [
      "pages_show_list",
      ...(grantPublishing ? ["pages_manage_posts"] : []),
      ...(grantAnalytics ? ["pages_read_engagement", "read_insights"] : []),
    ],
    publishingPermission: grantPublishing ? "direct" : "missingPermission",
    analyticsPermission: grantAnalytics ? "active" : "noAccess",
  };
}

async function exchangeLinkedIn(
  code: string,
  redirectURI: string,
  grantPublishing: boolean,
  grantAnalytics: boolean,
): Promise<BrokerExchangeResult> {
  const token = await postFormJSON<{
    access_token: string;
    refresh_token?: string;
    expires_in?: number;
    scope?: string;
  }>("https://www.linkedin.com/oauth/v2/accessToken", {
    grant_type: "authorization_code",
    code,
    redirect_uri: redirectURI,
    client_id: getEnv("LINKEDIN_CLIENT_ID"),
    client_secret: getEnv("LINKEDIN_CLIENT_SECRET"),
  });

  const me = await fetchJSON<{ sub: string; name?: string }>("https://api.linkedin.com/v2/userinfo", {
    headers: { Authorization: `Bearer ${token.access_token}` },
  });

  const grantedScopes = (token.scope || "").split(/[ ,]+/).filter(Boolean);
  const hasPublish =
    grantedScopes.includes("w_member_social") || grantedScopes.includes("w_organization_social");
  const hasAnalytics =
    grantedScopes.includes("r_member_postAnalytics") || grantedScopes.includes("r_organization_social");

  return {
    remoteAccountID: me.sub ? `urn:li:person:${me.sub}` : "",
    handle: me.name || me.sub,
    displayName: me.name || "LinkedIn Member",
    accountKind: "Member",
    accessToken: token.access_token,
    refreshToken: token.refresh_token ?? null,
    expiresIn: token.expires_in ?? 5184000,
    grantedScopes,
    publishingPermission: grantPublishing && hasPublish ? "direct" : "missingPermission",
    analyticsPermission: grantAnalytics && hasAnalytics ? "active" : "noAccess",
  };
}

async function exchangeTikTok(
  code: string,
  redirectURI: string,
  codeVerifier: string,
  grantPublishing: boolean,
  grantAnalytics: boolean,
): Promise<BrokerExchangeResult> {
  const token = await postFormJSON<{
    access_token: string;
    refresh_token?: string;
    expires_in?: number;
    open_id?: string;
    scope?: string;
  }>("https://open.tiktokapis.com/v2/oauth/token/", {
    client_key: getEnv("TIKTOK_CLIENT_KEY"),
    client_secret: getEnv("TIKTOK_CLIENT_SECRET"),
    code,
    grant_type: "authorization_code",
    redirect_uri: redirectURI,
    code_verifier: codeVerifier,
  });

  const userResp = await fetchJSON<{
    data?: { user?: { open_id?: string; display_name?: string; username?: string } };
  }>("https://open.tiktokapis.com/v2/user/info/?fields=open_id,display_name", {
    headers: { Authorization: `Bearer ${token.access_token}` },
  });

  const user = userResp.data?.user;
  const openID = user?.open_id || token.open_id || "";
  const grantedScopes = (token.scope || "").split(/[ ,]+/).filter(Boolean);
  const audited = process.env.TIKTOK_CONTENT_API_AUDITED === "1";

  return {
    remoteAccountID: openID,
    handle: user?.username ? `@${user.username}` : user?.display_name || openID,
    displayName: user?.display_name || user?.username || "TikTok Creator",
    accountKind: "Creator",
    accessToken: token.access_token,
    refreshToken: token.refresh_token ?? null,
    expiresIn: token.expires_in ?? 86400,
    grantedScopes,
    publishingPermission:
      grantPublishing && grantedScopes.includes("video.publish")
        ? audited
          ? "direct"
          : "auditPending"
        : "exportOnly",
    analyticsPermission: grantAnalytics && grantedScopes.includes("video.list") ? "active" : "pending",
  };
}

function resolveMediumExpiresIn(expiresIn?: number, expiresAt?: number): number {
  if (typeof expiresIn === "number" && Number.isFinite(expiresIn) && expiresIn > 0) {
    return Math.floor(expiresIn);
  }
  if (typeof expiresAt === "number" && Number.isFinite(expiresAt) && expiresAt > 0) {
    const ms = expiresAt > 1e12 ? expiresAt : expiresAt * 1000;
    return Math.max(1, Math.floor((ms - Date.now()) / 1000));
  }
  return 5184000;
}

async function exchangeMedium(
  code: string,
  redirectURI: string,
  grantPublishing: boolean,
): Promise<BrokerExchangeResult> {
  const token = await postFormJSON<{
    access_token: string;
    refresh_token?: string;
    expires_in?: number;
    expires_at?: number;
    scope?: string[] | string;
  }>("https://api.medium.com/v1/tokens", {
    code,
    client_id: getEnv("MEDIUM_CLIENT_ID"),
    client_secret: getEnv("MEDIUM_CLIENT_SECRET"),
    grant_type: "authorization_code",
    redirect_uri: redirectURI,
  });

  const meResp = await fetchJSON<{
    data?: { id?: string; username?: string; name?: string };
  }>("https://api.medium.com/v1/me", {
    headers: { Authorization: `Bearer ${token.access_token}` },
  });

  const me = meResp.data;
  const authorID = me?.id?.trim() || "";
  const grantedScopes = Array.isArray(token.scope)
    ? token.scope.map((s) => String(s).trim()).filter(Boolean)
    : typeof token.scope === "string" && token.scope.trim()
      ? token.scope.split(/[ ,]+/).filter(Boolean)
      : ["basicProfile", ...(grantPublishing ? ["publishPost"] : [])];
  const hasPublish = grantedScopes.includes("publishPost");

  return {
    remoteAccountID: authorID,
    handle: me?.username ? `@${me.username}` : authorID,
    displayName: me?.name || me?.username || "Medium Author",
    accountKind: "Author",
    accessToken: token.access_token,
    refreshToken: token.refresh_token ?? null,
    expiresIn: resolveMediumExpiresIn(token.expires_in, token.expires_at),
    grantedScopes,
    publishingPermission: grantPublishing && hasPublish ? "direct" : "missingPermission",
    // Medium's OAuth API has no analytics scope; RapidAPI medium2 is an independent opt-in capability.
    analyticsPermission: "noAccess",
  };
}

// MARK: - HTTP Helpers

async function fetchJSON<T>(url: string, init?: RequestInit): Promise<T> {
  const res = await fetch(url, {
    ...init,
    cache: "no-store",
    redirect: "error",
    signal: AbortSignal.timeout(15000),
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`Upstream HTTP ${res.status}`);
  }
  return JSON.parse(text) as T;
}

async function postFormJSON<T>(url: string, params: Record<string, string>): Promise<T> {
  const body = new URLSearchParams(params).toString();
  return fetchJSON<T>(url, {
    method: "POST",
    headers: { "Content-Type": "application/x-www-form-urlencoded" },
    body,
  });
}

type PKCEProvider = "x" | "youtube" | "gmail" | "outlook";
const google = "https://www.googleapis.com/auth/";
function pkceProvider(platform: PKCEProvider, publishing: boolean, analytics: boolean) {
  const prefix = platform.toUpperCase() + "_OAUTH_CLIENT_";
  const id = getEnv(prefix + "ID");
  const secret = platform === "x" ? process.env.X_OAUTH_CLIENT_SECRET?.trim() : getEnv(prefix + "SECRET");
  if (platform === "x") {
    return {
      id,
      secret,
      authorize: "https://x.com/i/oauth2/authorize",
      token: "https://api.x.com/2/oauth2/token",
      scopes: [
        "users.read",
        "tweet.read",
        "offline.access",
        ...(publishing ? ["tweet.write", "media.write"] : []),
      ],
    };
  }
  if (platform === "outlook") {
    const tenant = process.env.OUTLOOK_OAUTH_TENANT_ID?.trim() || "common";
    if (!/^[a-zA-Z0-9][a-zA-Z0-9.-]*$/.test(tenant)) throw new Error("Invalid tenant");
    const base = "https://login.microsoftonline.com/" + tenant + "/oauth2/v2.0/";
    return {
      id,
      secret,
      authorize: base + "authorize",
      token: base + "token",
      scopes: [
        "openid",
        "profile",
        "email",
        "offline_access",
        "User.Read",
        ...(publishing ? ["Mail.Send"] : []),
      ],
    };
  }
  return {
    id,
    secret,
    authorize: "https://accounts.google.com/o/oauth2/v2/auth",
    token: "https://oauth2.googleapis.com/token",
    scopes:
      platform === "gmail"
        ? ["openid", "email", "profile", ...(publishing ? [google + "gmail.send"] : [])]
        : [
            google + "youtube.readonly",
            ...(publishing ? [google + "youtube.upload"] : []),
            ...(analytics ? [google + "yt-analytics.readonly"] : []),
          ],
  };
}

async function pkceToken(platform: PKCEProvider, params: Record<string, string>) {
  const { id, secret, token } = pkceProvider(platform, false, false);
  const headers = new Headers();
  if (platform === "x" && secret) {
    headers.set("Authorization", "Basic " + Buffer.from(id + ":" + secret).toString("base64"));
  } else {
    params.client_id = id;
    if (secret) params.client_secret = secret;
  }
  return fetchJSON<{ access_token: string; refresh_token?: string; expires_in?: number; scope?: string }>(
    token,
    {
      method: "POST",
      headers,
      body: new URLSearchParams(params),
    },
  );
}
async function exchangePKCE(
  platform: PKCEProvider,
  code: string,
  redirect_uri: string,
  code_verifier: string,
  publishing: boolean,
  analytics: boolean,
): Promise<BrokerExchangeResult> {
  const token = await pkceToken(platform, {
    code,
    redirect_uri,
    code_verifier,
    grant_type: "authorization_code",
  });
  if (!token.access_token) throw new Error("Authorization failed");
  const grantedScopes = token.scope?.trim()
    ? token.scope.trim().split(/[ ,]+/)
    : pkceProvider(platform, publishing, analytics).scopes;
  const options = { headers: { Authorization: "Bearer " + token.access_token } };
  const result = (
    remoteAccountID: string,
    handle: string,
    displayName: string,
    accountKind: string,
    canPublish: boolean,
    canRead = false,
  ): BrokerExchangeResult => ({
    remoteAccountID,
    handle,
    displayName,
    accountKind,
    grantedScopes,
    accessToken: token.access_token,
    refreshToken: token.refresh_token ?? null,
    expiresIn: token.expires_in ?? 3600,
    publishingPermission: publishing && canPublish ? "direct" : "missingPermission",
    analyticsPermission: analytics && canRead ? "active" : "noAccess",
  });
  if (platform === "x") {
    const { data } = await fetchJSON<{ data: { id: string; username: string; name: string } }>(
      "https://api.x.com/2/users/me",
      options,
    );
    return result(
      data.id,
      "@" + data.username,
      data.name || data.username,
      "X Account",
      grantedScopes.includes("tweet.write"),
      grantedScopes.includes("tweet.read"),
    );
  }
  if (platform === "youtube") {
    const { items } = await fetchJSON<{
      items: { id: string; snippet: { title: string; customUrl?: string } }[];
    }>("https://www.googleapis.com/youtube/v3/channels?part=snippet&mine=true", options);
    const channel = items[0];
    return result(
      channel.id,
      channel.snippet.customUrl || channel.snippet.title,
      channel.snippet.title,
      "Channel",
      grantedScopes.includes(google + "youtube.upload") || grantedScopes.includes(google + "youtube"),
      grantedScopes.includes(google + "youtube.readonly") ||
        grantedScopes.includes(google + "yt-analytics.readonly"),
    );
  }
  if (platform === "gmail") {
    const me = await fetchJSON<{ sub: string; email: string; name?: string }>(
      "https://openidconnect.googleapis.com/v1/userinfo",
      options,
    );
    return result(
      me.sub,
      me.email,
      me.name || me.email,
      "Gmail",
      grantedScopes.includes(google + "gmail.send"),
    );
  }
  const me = await fetchJSON<{ id: string; mail?: string; userPrincipalName: string; displayName?: string }>(
    "https://graph.microsoft.com/v1.0/me",
    options,
  );
  const mail = me.mail || me.userPrincipalName;
  return result(
    me.id,
    mail,
    me.displayName || mail,
    "Outlook",
    grantedScopes.some((s) => /(^|\/)mail\.send$/i.test(s)),
  );
}
