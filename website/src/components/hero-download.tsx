"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import type { Locale } from "@/lib/locales";
import type { Messages } from "@/lib/messages";
import { repository, type Release } from "@/lib/release-data";
import { Icon } from "./icon";

type HeroDownloadText = Pick<
  Messages,
  "download" | "github" | "tryPlayground" | "requirements" | "releaseNotes" | "unavailable"
>;

function sameRelease(a: Release | null, b: Release): boolean {
  return a !== null
    && a.version === b.version
    && a.downloadUrl === b.downloadUrl
    && a.url === b.url
    && a.size === b.size;
}

export function HeroDownload({
  locale,
  initialRelease,
  text: t,
}: {
  locale: Locale;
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
      <Link className="playground-link" href={`/${locale}/playground`}>
        {t.tryPlayground}<Icon kind="arrow" />
      </Link>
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
