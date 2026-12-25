import "server-only";
import { fetchLatestRelease } from "./github-releases";
import { createReleaseCache } from "./release-cache";
import type { Release } from "./release-data";

const cachedLatestRelease = createReleaseCache(() => fetchLatestRelease(process.env.GITHUB_TOKEN));
const staticBuildRelease = createReleaseCache(() => fetchLatestRelease(process.env.GITHUB_TOKEN, "force-cache"));

export function getLatestRelease(): Promise<Release | null> {
  return cachedLatestRelease();
}

export function getBuildRelease(): Promise<Release | null> {
  return staticBuildRelease();
}
