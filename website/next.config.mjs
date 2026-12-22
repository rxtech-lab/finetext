import { existsSync, readFileSync } from "node:fs";
import { parseEnv } from "node:util";

// Only import broker settings. Deployment and website overrides take priority.
const rootEnv = new URL("../.env", import.meta.url);
if (existsSync(rootEnv)) {
  const values = parseEnv(readFileSync(rootEnv, "utf8"));
  for (const key of [
    "OAUTH_BROKER_PUBLIC_ORIGIN",
    "THREADS_CLIENT_ID",
    "THREADS_CLIENT_SECRET",
    "META_APP_ID",
    "META_APP_SECRET",
    "LINKEDIN_CLIENT_ID",
    "LINKEDIN_CLIENT_SECRET",
    "LINKEDIN_COMMUNITY_API_ENABLED",
    "TIKTOK_CLIENT_KEY",
    "TIKTOK_CLIENT_SECRET",
    "TIKTOK_CONTENT_API_AUDITED",
  ]) {
    if (values[key] !== undefined) process.env[key] ??= values[key];
  }
}

export default {};
