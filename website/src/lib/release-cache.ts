import type { Release } from "./release-data";

export interface ReleaseCacheOptions {
  ttlMs?: number;
  now?: () => number;
}

/**
 * Caches successful release lookups for a short TTL and coalesces concurrent
 * requests so traffic spikes don't stampede GitHub. Failed lookups (null or
 * thrown errors) are never cached, so recovery happens on the next request.
 */
export function createReleaseCache(
  loader: () => Promise<Release | null>,
  { ttlMs = 5 * 60 * 1000, now = Date.now }: ReleaseCacheOptions = {},
): () => Promise<Release | null> {
  let cached: { value: Release; expiresAt: number } | null = null;
  let pending: Promise<Release | null> | null = null;

  return async function getCachedRelease(): Promise<Release | null> {
    if (cached && now() < cached.expiresAt) return cached.value;
    if (pending) return pending;

    const run = (async () => {
      try {
        const release = await loader();
        if (release) {
          cached = { value: release, expiresAt: now() + ttlMs };
        }
        return release;
      } catch {
        return null;
      } finally {
        pending = null;
      }
    })();

    pending = run;
    return run;
  };
}
