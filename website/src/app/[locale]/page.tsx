import type { Metadata } from "next";
import Image from "next/image";
import { notFound } from "next/navigation";
import Link from "next/link";
import { isLocale, locales } from "@/lib/locales";
import { headline, messages } from "@/lib/messages";
import { getBuildRelease } from "@/lib/releases";
import { SiteHeader, SiteFooter } from "@/components/site-chrome";
import { Icon } from "@/components/icon";
import { HeroDownload } from "@/components/hero-download";
import { ModelChips } from "@/components/model-chips";
import { FeatureStory } from "@/components/feature-story";
import { Rewriter } from "@/components/rewrite/rewriter";
import { rewriteMessages } from "@/components/rewrite/messages";
import { DEFAULT_PRESET, presetGroups } from "@/lib/rewrite/presets";
import { tutorialsFor, tutorialUI } from "@/lib/tutorials";
import "./home.css";

export const dynamic = "force-static";
export const dynamicParams = false;

export function generateStaticParams() {
  return locales.map(locale => ({ locale }));
}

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
  const release = await getBuildRelease();

  return <>
    <SiteHeader locale={locale} active="home" />
    <main id="main">
      <section className="hero">
        <Landscape />
        <div className="hero-copy wrap">
          <h1><span>{lead}</span>{" "}<em>{payoff}</em></h1>
          <p className="hero-description">{t.description}</p>
          <HeroDownload
            initialRelease={release}
            text={{
              download: t.download,
              github: t.github,
              tryOnline: t.tryOnline,
              requirements: t.requirements,
              releaseNotes: t.releaseNotes,
              unavailable: t.unavailable,
            }}
          />
        </div>
      </section>

      <FeatureStory
        text={{
          featuresLink: t.featuresLink,
          sectionTitle: t.sectionTitle,
          sectionBody: t.sectionBody,
          previewNote: t.previewNote,
          pauseMotion: t.pauseMotion,
          playMotion: t.playMotion,
          chapters: t.chapters,
          motion: t.motion,
        }}
      />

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
    <Rewriter locale={locale} groups={presetGroups(locale)} initialPreset={DEFAULT_PRESET} text={rewriteMessages[locale]} />
  </>;
}
