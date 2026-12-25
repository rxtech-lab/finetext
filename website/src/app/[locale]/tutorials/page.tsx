import type { Metadata } from "next";
import Link from "next/link";
import { notFound } from "next/navigation";
import { isLocale, locales } from "@/lib/locales";
import { tutorialUI } from "@/lib/tutorials";
import { TutorialCards } from "@/components/tutorials";
import { SiteHeader, SiteFooter } from "@/components/site-chrome";
export function generateStaticParams() {
  return locales.map(locale => ({ locale }));
}
export async function generateMetadata({ params }: { params: Promise<{ locale: string }> }): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const ui = tutorialUI(locale);
  return { title: `${ui.nav} — FineText`, description: ui.intro, alternates: { canonical: `https://finetext.app/${locale}/tutorials` } };
}
export default async function Tutorials({ params }: { params: Promise<{ locale: string }> }) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const ui = tutorialUI(locale);
  return <><SiteHeader locale={locale} active="tutorials" />
    <main id="main" className="wrap tutorial-hub">
      <Link href={`/${locale}`} className="text-link">← {ui.home}</Link>
      <div className="tutorial-intro"><p className="eyebrow">{ui.label}</p><h1>{ui.title}</h1><p>{ui.intro}</p></div>
      <TutorialCards locale={locale} />
    </main><SiteFooter locale={locale} />
  </>;
}
