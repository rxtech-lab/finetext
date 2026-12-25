import Image from "next/image";
import Link from "next/link";
import type { Locale } from "@/lib/locales";
import { messages } from "@/lib/messages";
import { repository } from "@/lib/release-data";
import { tutorialUI } from "@/lib/tutorials";
import { LanguagePicker } from "./language-picker";

function Brand({ locale }: { locale: Locale }) {
  return <Link href={`/${locale}`} className="brand" aria-label="FineText">
    <Image src="/icon.svg" alt="" width={36} height={36} />
    <span>FineText</span>
  </Link>;
}

type Page = "home" | "playground" | "tutorials";

export function SiteHeader({ locale, active }: { locale: Locale; active: Page }) {
  const t = messages[locale];
  return <>
    <a href="#main" className="skip-link">{t.skip}</a>
    <header className={`header wrap ${active === "home" ? "home-header" : ""}`}>
      <Brand locale={locale} />
      <nav aria-label="FineText">
        <Link className="nav-feature" href={active === "home" ? "#features" : `/${locale}#features`}>{t.featuresLink}</Link>
        <Link href={`/${locale}/playground`} aria-current={active === "playground" ? "page" : undefined}>{t.playground}</Link>
        <Link href={`/${locale}/tutorials`} aria-current={active === "tutorials" ? "page" : undefined}>{tutorialUI(locale).nav}</Link>
      </nav>
      <LanguagePicker
        locale={locale}
        text={{
          chooseLanguage: t.chooseLanguage,
          remembered: t.remembered,
          language: t.language,
          close: t.close,
        }}
      />
    </header>
  </>;
}

export function SiteFooter({ locale }: { locale: Locale }) {
  const t = messages[locale];
  return <footer className="footer wrap">
    <Brand locale={locale} />
    <p>{t.footer}</p>
    <div className="footer-links">
      <a href={repository}>{t.source} ↗</a>
      <span>© {new Date().getFullYear()} RxLab</span>
    </div>
  </footer>;
}
