"use client";

import { useEffect, useState } from "react";
import type { Messages } from "@/lib/messages";
import { repository, type Release } from "@/lib/release-data";
import { Icon } from "./icon";
import { REWRITE_FIELD } from "./rewrite/rewriter";

type HeroDownloadText = Pick<
  Messages,
  "download" | "github" | "tryOnline" | "requirements" | "releaseNotes" | "unavailable"
>;

function sameRelease(a: Release | null, b: Release): boolean {
  return a !== null
    && a.version === b.version
    && a.downloadUrl === b.downloadUrl
    && a.url === b.url
    && a.size === b.size;
}

export function HeroDownload({
  initialRelease,
  text: t,
}: {
  initialRelease: Release | null;
  text: HeroDownloadText;
}) {
  const [release, setRelease] = useState<Release | null>(initialRelease);

  useEffect(() => {
    const abort = new AbortController();
    fetch("/api/release", { signal: abort.signal })
      .then((response) => (response.ok ? response.json() as Promise<{ release?: Release | null }> : null))
      .then((data) => {
        const next = data?.release ?? null;
        if (next) setRelease((current) => (sameRelease(current, next) ? current : next));
      })
      .catch(() => {});
    return () => abort.abort();
  }, []);

  return <>
    <div className="hero-actions">
      <a className="download-link" href={release?.downloadUrl ?? `${repository}/releases`}>
        <Icon kind={release ? "apple" : "download"} />{release ? t.download : t.github}
      </a>
      <button type="button" className="try-link" onClick={() => document.getElementById(REWRITE_FIELD)?.focus()}>
        <Icon kind="rewrite" />{t.tryOnline}
      </button>
    </div>
    <div className="release-info">
      {t.requirements}
      {release ? <>
        {" · "}<a href={release.url} title={t.releaseNotes}>{release.version}</a>
        {release.size !== null && <> · {Math.ceil(release.size / 1024 / 1024)} MB</>}
      </> : <div>{t.unavailable}</div>}
    </div>
  </>;
}
