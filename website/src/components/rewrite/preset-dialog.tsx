"use client";
import { Button, Dialog, DialogActions, DialogContent, DialogTitle, ThemeProvider } from "@mui/material";
import type { PresetGroup } from "@/lib/rewrite/presets";
import { theme } from "../providers";
import type { RewriteMessages } from "./messages";
import styles from "./rewrite.module.css";

export function PresetDialog({ open, groups, selected, text, onClose, onChoose }: {
  open: boolean; groups: PresetGroup[]; selected: string; text: RewriteMessages; onClose: () => void; onChoose: (id: string) => void;
}) {
  return <ThemeProvider theme={theme}>
    <Dialog open={open} onClose={onClose} fullWidth maxWidth="sm" aria-labelledby="preset-title">
      <DialogTitle id="preset-title">{text.choosePreset}</DialogTitle>
      <DialogContent className={styles.presets}>
        {groups.map((group) => <section key={group.id} aria-label={group.title ?? undefined}>
          {group.title && <h3>{group.title}</h3>}
          <div>
            {group.options.map((option) => <button key={option.id} type="button" autoFocus={option.id === selected}
              aria-pressed={option.id === selected} onClick={() => onChoose(option.id)}>{option.label}</button>)}
          </div>
        </section>)}
      </DialogContent>
      <DialogActions><Button onClick={onClose}>{text.close}</Button></DialogActions>
    </Dialog>
  </ThemeProvider>;
}
