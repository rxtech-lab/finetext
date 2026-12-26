import { createHash, randomBytes, randomUUID } from "node:crypto";
import {
  buildAuthorizeURL,
  exchangeAuthorizationCode,
  refreshPlatformToken,
  type BrokerExchangeResult,
  type BrokerPlatform,
} from "../oauth-platforms";
import type { Operation } from "./contracts";
import { PostError } from "./billing";
import { database, sql, seal, unseal } from "./storage";

type Start = Extract<Operation, { action: "beginOAuth" }>;
type Session = Start & { requestOrigin: string; codeVerifier: string; code: string };
type Account = { platform: BrokerPlatform; accountID: string };
type Grant = BrokerExchangeResult & { expiresAt: number | null };
const hash = (s: string) => createHash("sha256").update(s).digest("base64url");
const accountKey = (p: Account) => JSON.stringify(["oauth", p.platform, p.accountID]);
const expired = () => new PostError(403, "Reconnect this account in Accounts to renew access.");

export async function beginOAuth(owner: string, p: Start) {
  if (!p.grantPublishing && (!p.grantAnalytics || p.platform === "gmail" || p.platform === "outlook"))
    throw new PostError(400, "Choose a permission to connect this account.");
  const state = randomUUID();
  const codeVerifier = randomBytes(48).toString("base64url");
  const requestOrigin =
    process.env.NODE_ENV === "development" ? "http://localhost:3000" : "https://finetext.app";
  let url: string;
  try {
    url = buildAuthorizeURL({ ...p, requestOrigin, state, codeChallenge: hash(codeVerifier) });
  } catch {
    throw new PostError(503, "This provider is not configured on the FineText server.");
  }
  const encrypted = seal(owner, "session:" + state, { ...p, requestOrigin, codeVerifier });
  await sql`delete from oauth_sessions where expires_at<=unixepoch()`;
  await sql`insert into oauth_sessions(state,owner_id,platform,encrypted) values(${state},${owner},${p.platform},${encrypted})`;
  return { url, state };
}

// The browser can complete the pending session once. Only a signed-in app holding
// the returned ticket can exchange the code, which never appears in a deep link.
export async function receiveCallback(platform: BrokerPlatform, state: string, code: string) {
  const [row] =
    await sql`select owner_id,encrypted from oauth_sessions where state=${state} and platform=${platform}
    and expires_at>unixepoch() and ticket_hash is null`;
  if (!row) return null;
  const key = "session:" + state;
  const session = unseal<Session>(row.owner_id, key, row.encrypted);
  const ticket = randomUUID();
  const encrypted = seal(row.owner_id, key, { ...session, code });
  const claimed =
    await sql`update oauth_sessions set encrypted=${encrypted},ticket_hash=${hash(ticket)},expires_at=unixepoch()+120
    where state=${state} and ticket_hash is null and expires_at>unixepoch() returning state`;
  return claimed.length ? ticket : null;
}

export async function finishOAuth(owner: string, p: Extract<Operation, { action: "finishOAuth" }>) {
  const [row] =
    await sql`delete from oauth_sessions where owner_id=${owner} and platform=${p.platform} and state=${p.state}
    and ticket_hash=${hash(p.ticket)} and expires_at>unixepoch() returning encrypted`;
  if (!row) throw new PostError(400, "Sign-in expired. Please try again.");
  const session = unseal<Session>(owner, "session:" + p.state, row.encrypted);
  const grant = await exchangeAuthorizationCode(session).catch(() => {
    throw new PostError(422, "Could not connect this platform. Check the account and its permissions.");
  });
  const accountID = grant.remoteAccountID;
  if (!grant.accessToken || !accountID || !/^[a-zA-Z0-9_:.@-]{1,256}$/.test(accountID) || !grant.handle)
    throw new PostError(422, "Could not identify the connected account.");
  if (p.renewing && accountID !== p.renewing)
    throw new PostError(409, "Choose the original account to renew access.");
  if (!p.renewing && p.existing.includes(accountID))
    throw new PostError(409, "Already connected. Use Renew in Accounts.");
  const expiresAt = grant.expiresIn ? Date.now() + grant.expiresIn * 1000 : null;
  const encrypted = seal(owner, accountKey({ ...p, accountID }), { ...grant, expiresAt });
  await sql`insert into oauth_accounts(owner_id,platform,account_id,encrypted) values(${owner},${p.platform},${accountID},${encrypted})
    on conflict(owner_id,platform,account_id) do update set encrypted=excluded.encrypted, refresh_until=0`;
  return {
    platform: p.platform,
    remoteAccountID: accountID,
    handle: grant.handle,
    displayName: grant.displayName,
    accountKind: grant.accountKind,
    grantedScopes: grant.grantedScopes,
    publishingPermission: grant.publishingPermission,
    analyticsPermission: grant.analyticsPermission,
  };
}

export async function disconnect(owner: string, p: Account) {
  const args = [owner, p.platform, p.accountID];
  await database().batch(
    [
      { sql: "delete from post_schedules where owner_id=? and platform=? and account_id=?", args },
      { sql: "delete from oauth_accounts where owner_id=? and platform=? and account_id=?", args },
    ],
    "write",
  );
  return { disconnected: true };
}

export async function hasActiveAccount(owner: string, p: Account): Promise<boolean> {
  const [row] = await sql`select 1 as active from oauth_accounts
    where owner_id=${owner} and platform=${p.platform} and account_id=${p.accountID} limit 1`;
  return Boolean(row);
}

export async function credentials(owner: string, p: Account, operation: "publish" | "analytics") {
  // Take a short lease only when rotation is needed. Never hold a database
  // transaction open across a network call to the provider.
  const key = accountKey(p);
  const deadline = Date.now() + 18000;
  do {
    const [row] = await sql`select encrypted from oauth_accounts
      where owner_id=${owner} and platform=${p.platform} and account_id=${p.accountID}`;
    if (!row) throw expired();
    const grant = unseal<Grant>(owner, key, row.encrypted);
    if (
      operation === "publish"
        ? grant.publishingPermission !== "direct"
        : grant.analyticsPermission !== "active"
    )
      throw expired();
    if (!grant.expiresAt || grant.expiresAt >= Date.now() + 120000)
      return { token: grant.accessToken, handle: grant.handle };

    const [lease] = await sql<{
      refresh_until: number;
    }>`update oauth_accounts set refresh_until=unixepoch()+30
      where owner_id=${owner} and platform=${p.platform} and account_id=${p.accountID}
        and encrypted=${row.encrypted} and refresh_until<=unixepoch() returning refresh_until`;
    if (!lease) {
      await new Promise((resolve) => setTimeout(resolve, 300));
      continue;
    }
    try {
      const next = await refreshPlatformToken({
        platform: p.platform,
        accessToken: grant.accessToken,
        refreshToken: grant.refreshToken,
      }).catch(() => {
        throw expired();
      });
      if (!next.accessToken) throw expired();
      grant.accessToken = next.accessToken;
      grant.refreshToken = next.refreshToken || grant.refreshToken;
      grant.expiresAt = next.expiresIn ? Date.now() + next.expiresIn * 1000 : null;
      const updated = await sql`update oauth_accounts set encrypted=${seal(owner, key, grant)},refresh_until=0
        where owner_id=${owner} and platform=${p.platform} and account_id=${p.accountID}
          and encrypted=${row.encrypted} and refresh_until=${lease.refresh_until} returning account_id`;
      if (!updated.length) throw expired();
      return { token: grant.accessToken, handle: grant.handle };
    } catch (error) {
      await sql`update oauth_accounts set refresh_until=0 where owner_id=${owner} and platform=${p.platform}
        and account_id=${p.accountID} and encrypted=${row.encrypted} and refresh_until=${lease.refresh_until}`;
      throw error;
    }
  } while (Date.now() < deadline);
  throw new PostError(503, "Account refresh is busy. Try again shortly.");
}
