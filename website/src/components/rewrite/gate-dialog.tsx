"use client";
import { useEffect, useRef } from "react";
import { Button, Dialog, DialogActions, DialogContent, DialogContentText, DialogTitle, ThemeProvider } from "@mui/material";
import { FLOWCY_BILLING_URL } from "@/lib/rewrite/contracts";
import { theme } from "../providers";
import type { RewriteMessages } from "./messages";

export type Gate = keyof RewriteMessages["gates"];
type Turnstile = {
  render(element: HTMLElement, options: { sitekey: string; callback: (token: string) => void }): string;
  remove(id: string): void;
};

let turnstile: Promise<Turnstile> | undefined;
const loadTurnstile = () => turnstile ??= new Promise((resolve, reject) => {
  const script = document.createElement("script");
  script.src = "https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit";
  script.onload = () => resolve((window as unknown as { turnstile: Turnstile }).turnstile);
  script.onerror = () => { turnstile = undefined; script.remove(); reject(new Error("Turnstile is unavailable.")); };
  document.head.append(script);
});

function Challenge({ siteKey, onPass, onError }: { siteKey: string; onPass: (token: string) => void; onError: () => void }) {
  const holder = useRef<HTMLDivElement>(null);
  const callbacks = useRef({ onPass, onError });
  useEffect(() => { callbacks.current = { onPass, onError }; });
  useEffect(() => {
    let remove: (() => void) | undefined, cancelled = false;
    loadTurnstile().then((api) => {
      if (cancelled || !holder.current) return;
      const id = api.render(holder.current, { sitekey: siteKey, callback: (token) => callbacks.current.onPass(token) });
      remove = () => api.remove(id);
    }).catch(() => { if (!cancelled) callbacks.current.onError(); });
    return () => { cancelled = true; remove?.(); };
  }, [siteKey]);
  return <div ref={holder} style={{ minHeight: 65, marginTop: 20 }} />;
}

export function GateDialog({ gate, siteKey, text, onClose, onSignIn, onPass, onRetry, onError }: {
  gate: Gate | null; siteKey?: string; text: RewriteMessages;
  onClose: () => void; onSignIn: () => void; onPass: (token: string) => void; onRetry: () => void; onError: () => void;
}) {
  if (!gate) return null;
  const { title, body, action } = text.gates[gate];
  const billing = gate === "plan" || gate === "limit";
  return <ThemeProvider theme={theme}>
    <Dialog open onClose={onClose} fullWidth maxWidth="xs" aria-labelledby="gate-title" aria-describedby="gate-body">
      <DialogTitle id="gate-title">{title}</DialogTitle>
      <DialogContent>
        <DialogContentText id="gate-body">{body}</DialogContentText>
        {gate === "challenge" && siteKey && <Challenge siteKey={siteKey} onPass={onPass} onError={onError} />}
      </DialogContent>
      <DialogActions>
        <Button onClick={onClose}>{text.close}</Button>
        {billing && <Button onClick={onRetry}>{text.retry}</Button>}
        {billing && <Button variant="contained" href={FLOWCY_BILLING_URL} target="_blank" rel="noopener">{action}</Button>}
        {(gate === "signin" || gate === "busy") && <Button variant="contained" onClick={onSignIn}>{action}</Button>}
      </DialogActions>
    </Dialog>
  </ThemeProvider>;
}
