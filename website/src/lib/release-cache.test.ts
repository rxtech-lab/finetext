import { test } from "node:test";
import assert from "node:assert/strict";
import { createReleaseCache } from "./release-cache";
import { repository, type Release } from "./release-data";

const sample: Release = {
  version: "v1.7.1",
  url: `${repository}/releases/tag/v1.7.1`,
  downloadUrl: `${repository}/releases/download/v1.7.1/FineText.dmg`,
  size: 21949233,
  publishedAt: "2026-11-09T12:27:30Z",
};

test("caches successful release lookups within the TTL and refreshes after expiry", async () => {
  let clock = 1000;
  let calls = 0;
  const getRelease = createReleaseCache(
    async () => {
      calls++;
      return { ...sample, version: `v1.7.${calls}` };
    },
    { ttlMs: 5000, now: () => clock },
  );

  assert.equal((await getRelease())?.version, "v1.7.1");
  clock += 4999;
  assert.equal((await getRelease())?.version, "v1.7.1");
  assert.equal(calls, 1);

  clock += 1;
  assert.equal((await getRelease())?.version, "v1.7.2");
  assert.equal(calls, 2);
});

test("coalesces concurrent in-flight lookups into a single request", async () => {
  let calls = 0;
  let resolveLoader!: (value: Release | null) => void;
  const getRelease = createReleaseCache(() => {
    calls++;
    return new Promise<Release | null>((resolve) => { resolveLoader = resolve; });
  });

  const first = getRelease();
  const second = getRelease();
  resolveLoader(sample);

  const [a, b] = await Promise.all([first, second]);
  assert.equal(calls, 1);
  assert.equal(a?.version, sample.version);
  assert.equal(b?.version, sample.version);
});

test("never caches failed or null lookups", async () => {
  let calls = 0;
  const getRelease = createReleaseCache(async () => {
    calls++;
    if (calls === 1) return null;
    if (calls === 2) throw new Error("network down");
    return sample;
  });

  assert.equal(await getRelease(), null);
  assert.equal(await getRelease(), null);
  assert.equal((await getRelease())?.version, sample.version);
  assert.equal(calls, 3);
});
