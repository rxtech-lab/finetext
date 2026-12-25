"use client";
import dynamic from "next/dynamic";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { localeCookie, localeNames, type Locale } from "@/lib/locales";
import type { LanguagePickerText } from "./language-dialog";

const loadLanguageDialog = () => import("./language-dialog").then((mod) => mod.LanguageDialog);
const LanguageDialog = dynamic(loadLanguageDialog, { ssr: false });

export function LanguagePicker({ locale, text }: { locale: Locale; text: LanguagePickerText }) {
  const [open, setOpen] = useState(false);
  const [mounted, setMounted] = useState(false);
  const router = useRouter();

  function openDialog() {
    setMounted(true);
    setOpen(true);
  }

  function choose(value: Locale) {
    document.cookie = `${localeCookie}=${value}; Path=/; Max-Age=31536000; SameSite=Lax${location.protocol === "https:" ? "; Secure" : ""}`;
    setOpen(false);
    const path = location.pathname.split("/").slice(2).join("/");
    router.push(`/${value}${path ? `/${path}` : ""}${location.search}${location.hash}`);
  }

  return <>
    <button
      type="button"
      onClick={openDialog}
      onPointerEnter={() => { void loadLanguageDialog(); }}
      onFocus={() => { void loadLanguageDialog(); }}
      aria-label={text.chooseLanguage}
      aria-haspopup="dialog"
      className="language-button"
    >
      <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true">
        <circle cx="12" cy="12" r="10"/><ellipse cx="12" cy="12" rx="4.5" ry="10"/><path d="M2 12h20"/>
      </svg>
      <span>{localeNames[locale]}</span>
      <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true"><path d="m3 6 5 5 5-5"/></svg>
    </button>
    {mounted && (
      <LanguageDialog
        open={open}
        locale={locale}
        text={text}
        onClose={() => setOpen(false)}
        onChoose={choose}
      />
    )}
  </>;
}
