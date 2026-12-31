"use client";
import { useState } from "react";
import { Button, Dialog, DialogActions, DialogContent, DialogContentText, DialogTitle, Drawer, ThemeProvider } from "@mui/material";
import { FREE_REWRITES, MAX_CHARACTERS, type RewriteAccount } from "@/lib/rewrite/contracts";
import type { PresetGroup } from "@/lib/rewrite/presets";
import { theme } from "../providers";
import { fill } from "./messages";
import { HistorySidebar, type HistoryProps } from "./history-sidebar";
import styles from "./rewrite.module.css";

export type Tool = "newRewrite" | "history" | "account";

export function RewriteTools({ tool, historyProps, presetId, account, onStart, onAccount, onClose }: {
  tool: Tool; historyProps: HistoryProps; presetId: string; account: RewriteAccount | null;
  onStart: (draft: string, preset: string) => void;
  onAccount: () => void; onClose: () => void;
}) {
  const { groups, locale, text } = historyProps;
  const [draft, setDraft] = useState("");
  const [preset, setPreset] = useState(presetId);
  const length = draft.trim().length;
  const valid = length > 0 && length <= MAX_CHARACTERS;
  if (tool === "history") return <ThemeProvider theme={theme}>
    <Drawer open onClose={onClose} slotProps={{ paper: { "aria-label": text.history } }}>
      <HistorySidebar {...historyProps} onClose={onClose} />
    </Drawer>
  </ThemeProvider>;

  const options = (group: PresetGroup) => group.options.map(({ id, label }) => <option key={id} value={id}>{label}</option>);
  return <ThemeProvider theme={theme}>
    <Dialog open onClose={onClose} fullWidth maxWidth={tool === "account" ? "xs" : "sm"} aria-labelledby="tool-title">
      <DialogTitle id="tool-title">{text[tool]}</DialogTitle>
      {tool === "newRewrite" && <form onSubmit={(event) => {
        event.preventDefault();
        if (valid) onStart(draft.trim(), preset);
      }}>
        <DialogContent className={styles.editor}>
          <textarea autoFocus dir="auto" rows={6} value={draft} placeholder={text.placeholder} aria-label={text.field}
            onChange={(event) => setDraft(event.target.value)} aria-invalid={length > MAX_CHARACTERS}
            onKeyDown={(event) => {
              if (event.key !== "Enter" || event.shiftKey || event.nativeEvent.isComposing || event.keyCode === 229) return;
              event.preventDefault();
              event.currentTarget.form?.requestSubmit();
            }} />
          <label>{text.preset}
            <select value={preset} onChange={(event) => setPreset(event.target.value)}>
              {groups.map((group) => group.title
                ? <optgroup key={group.id} label={group.title}>{options(group)}</optgroup> : options(group))}
            </select>
          </label>
          <small role="status">{length > MAX_CHARACTERS
            ? fill(text.tooLong, { n: length.toLocaleString(locale), max: MAX_CHARACTERS.toLocaleString(locale) }) : text.privacy}</small>
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose}>{text.cancel}</Button>
          <Button variant="contained" type="submit" disabled={!valid}>{text.send}</Button>
        </DialogActions>
      </form>}
      {tool === "account" && <>
        <DialogContent>
          <DialogContentText>{account?.name ? fill(text.signedIn, { name: account.name }) : text.anonymous}</DialogContentText>
          {account && <p className={styles.quota}>{account.freeLeft !== null
            ? fill(text.freeLeft, { n: account.freeLeft, total: FREE_REWRITES }) : text.onPlan}</p>}
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose}>{text.close}</Button>
          <Button variant="contained" onClick={onAccount}>{account?.name ? text.signOut : text.signIn}</Button>
        </DialogActions>
      </>}
    </Dialog>
  </ThemeProvider>;
}
