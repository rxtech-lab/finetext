"use client";
import { useState } from "react";
import { useRouter } from "next/navigation";
import { Button, Dialog, DialogActions, DialogContent, DialogTitle, List, ListItemButton, ListItemText } from "@mui/material";
import { localeCookie, localeNames, locales, type Locale } from "@/lib/locales";
import type { Messages } from "@/lib/messages";
export function LanguagePicker({ locale, text }: { locale: Locale; text: Messages }) {
  const [open, setOpen] = useState(false);
  const router = useRouter();
  function choose(value: Locale) {
    document.cookie = `${localeCookie}=${value}; Path=/; Max-Age=31536000; SameSite=Lax${location.protocol === "https:" ? "; Secure" : ""}`;
    setOpen(false);
    const path = location.pathname.split("/").slice(2).join("/");
    router.push(`/${value}${path ? `/${path}` : ""}${location.search}${location.hash}`);
  }
  return <>
    <Button color="inherit" onClick={() => setOpen(true)} aria-label={text.chooseLanguage} aria-haspopup="dialog" className="language-button">
      <svg width="18" height="18" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true">
        <circle cx="12" cy="12" r="10"/><ellipse cx="12" cy="12" rx="4.5" ry="10"/><path d="M2 12h20"/>
      </svg>
      <span>{localeNames[locale]}</span>
      <svg width="14" height="14" viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.6" aria-hidden="true"><path d="m3 6 5 5 5-5"/></svg>
    </Button>
    <Dialog open={open} onClose={() => setOpen(false)} fullWidth maxWidth="xs" aria-labelledby="language-title">
      <DialogTitle id="language-title">{text.chooseLanguage}</DialogTitle>
      <DialogContent><p className="dialog-description">{text.remembered}</p><List component="div" role="group" aria-label={text.language}>
        {locales.map(value => <ListItemButton key={value} selected={value === locale} aria-current={value === locale ? "true" : undefined}
          onClick={() => choose(value)} lang={value} sx={{ borderRadius: 3, mb: 1 }}>
          <ListItemText primary={localeNames[value]} />{value === locale && <span aria-hidden="true">✓</span>}
        </ListItemButton>)}
      </List></DialogContent>
      <DialogActions><Button onClick={() => setOpen(false)}>{text.close}</Button></DialogActions>
    </Dialog>
  </>;
}
