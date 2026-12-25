import type { Metadata } from "next";
import { notFound } from "next/navigation";
import { SiteFooter, SiteHeader } from "@/components/site-chrome";
import { Providers } from "@/components/providers";
import { isLocale, locales, type Locale } from "@/lib/locales";
import { buildPresetCatalog, type PresetNode } from "@/lib/presets";
import { PromptEditor, type PresetOption } from "./prompt-editor";
import { playgroundMessages } from "./messages";
import styles from "./playground.module.css";

type Props = { params: Promise<{ locale: string }> };

// Freeze the same published presets as /api/presets into each localized page.
export function generateStaticParams() {
  return locales.map(locale => ({ locale }));
}

export async function generateMetadata({ params }: Props): Promise<Metadata> {
  const { locale } = await params;
  if (!isLocale(locale)) return {};
  const text = playgroundMessages(locale);
  return {
    title: `${text.title} — FineText`,
    description: text.intro,
    metadataBase: new URL("https://finetext.app"),
    alternates: {
      canonical: `/${locale}/playground`,
      languages: Object.fromEntries(locales.map(lang => [lang, `/${lang}/playground`])),
    },
    icons: { icon: "/icon.svg" },
  };
}

function presetOptions(nodes: PresetNode[], locale: Locale, prefix = ""): PresetOption[] {
  return nodes.flatMap(node => {
    const label = prefix + (node.title[locale] ?? node.title.en);
    return node.type === "menu"
      ? presetOptions(node.children, locale, `${label} · `)
      : [{ ...node, label }];
  });
}

export default async function Playground({ params }: Props) {
  const { locale } = await params;
  if (!isLocale(locale)) notFound();
  const text = playgroundMessages(locale);
  const presets = presetOptions(buildPresetCatalog().items, locale);

  return <>
    <SiteHeader locale={locale} active="playground" />
    <main id="main" className={`wrap ${styles.playground}`}>
      <div className={styles.intro}>
        <h1>{text.title}</h1>
        <p>{text.intro}</p>
      </div>
      <Providers><PromptEditor locale={locale} presets={presets} text={text} /></Providers>
      <p className={styles.privacy}>
        <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" strokeWidth="1.7" aria-hidden="true">
          <rect x="5" y="10" width="14" height="11" rx="3" />
          <path d="M8 10V7a4 4 0 0 1 8 0v3M12 14v3" />
        </svg>
        {text.privacy}
      </p>
    </main>
    <SiteFooter locale={locale} />
  </>;
}
