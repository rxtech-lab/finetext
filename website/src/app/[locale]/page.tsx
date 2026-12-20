import type { Metadata } from "next";
import Image from "next/image";
import { notFound } from "next/navigation";
import { connection } from "next/server";
import Link from "next/link";
import { isLocale } from "@/lib/locales";
import { headline, messages } from "@/lib/messages";
import { getLatestRelease } from "@/lib/releases";
import { repository } from "@/lib/release-data";
import { SiteHeader, SiteFooter } from "@/components/site-chrome";
import { Icon } from "@/components/icon";
import { ModelChips } from "@/components/model-chips";
import { FeaturePreview } from "@/components/feature-preview";
import { tutorialsFor, tutorialUI } from "@/lib/tutorials";
import "./home.css";

export async function generateMetadata({ params }: { params: Promise<{ locale: string }> }): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const t = messages[locale];
  return {
    metadataBase: new URL("https://finetext.app"),
    title: `FineText — ${t.title}`, description: t.description,
    icons: { icon: "/icon.svg", apple: "/icon.svg" },
    alternates: { canonical: `/${locale}`, languages: { en: "/en", "zh-CN": "/zh-CN", "zh-TW": "/zh-TW", "zh-HK": "/zh-HK", "x-default": "/" } },
    openGraph: { title: `FineText — ${t.title}`, description: t.description, locale: locale.replace("-", "_"), type: "website", url: `/${locale}`, siteName: "FineText" },
    twitter: { card: "summary_large_image", title: `FineText — ${t.title}`, description: t.description },
  };
}

function Landscape() {
  return <div className="landscape" aria-hidden="true">
    <Image src="/lakeside.webp" alt="" fill unoptimized preload />
    <div className="flock">
      {[0, 1, 2, 3, 4].map(i => <svg key={i} viewBox="0 0 40 20" fill="currentColor">
        <path d="M0 1Q12 1 19 9Q26 2 40 4Q27 5 20 15L18 14Q13 5 0 1Z" />
      </svg>)}
    </div>
  </div>;
}

export default async function Home({ params }: { params: Promise<{ locale: string }> }) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const t = messages[locale];
  const [lead, payoff] = headline(t.title);
  const tutorial = tutorialUI(locale);
  await connection();
  const release = await getLatestRelease();

  return <>
    <SiteHeader locale={locale} active="home" />
    <main id="main">
      <section className="hero">
        <Landscape />
        <div className="hero-copy wrap">
          <h1><span>{lead}</span>{" "}<em>{payoff}</em></h1>
          <p className="hero-description">{t.description}</p>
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
        </div>
      </section>

      <FeaturePreview text={t} />

      <section className="models">
        <div className="wrap">
          <p className="eyebrow">{t.modelLabel}</p>
          <h2>{t.modelTitle}</h2>
          <p className="model-body">{t.modelBody}</p>
          <ModelChips labels={t.modelChips} />
        </div>
      </section>

      <section className="guides wrap" id="tutorials">
        <div className="guide-intro">
          <p className="eyebrow">{tutorial.label}</p>
          <h2>{tutorial.section}</h2>
          <p>{tutorial.sectionBody}</p>
          <Link className="text-link" href={`/${locale}/tutorials`}>{tutorial.all}<Icon kind="arrow" /></Link>
        </div>
        <ol>
          {tutorialsFor(locale).map((guide, i) => <li key={guide.slug}>
            <Link href={`/${locale}/tutorials/${guide.slug}`}>
              <span className="guide-number">0{i + 1}</span>
              <span>{guide.title}</span><small>{guide.time}</small><Icon kind="arrow" />
            </Link>
          </li>)}
        </ol>
      </section>
    </main>
    <SiteFooter locale={locale} />
  </>;
}
