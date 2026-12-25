"use client";

import { Button, Dialog, DialogActions, DialogContent, DialogTitle, List, ListItemButton, ListItemText, ThemeProvider } from "@mui/material";
import { localeNames, locales, type Locale } from "@/lib/locales";
import type { Messages } from "@/lib/messages";
import { theme } from "./providers";

export type LanguagePickerText = Pick<Messages, "chooseLanguage" | "remembered" | "language" | "close">;

export function LanguageDialog({
  open,
  locale,
  text,
  onClose,
  onChoose,
}: {
  open: boolean;
  locale: Locale;
  text: LanguagePickerText;
  onClose: () => void;
  onChoose: (value: Locale) => void;
}) {
  return (
    <ThemeProvider theme={theme}>
      <Dialog open={open} onClose={onClose} fullWidth maxWidth="xs" aria-labelledby="language-title">
        <DialogTitle id="language-title">{text.chooseLanguage}</DialogTitle>
        <DialogContent>
          <p className="dialog-description">{text.remembered}</p>
          <List component="div" role="group" aria-label={text.language}>
            {locales.map((value) => (
              <ListItemButton
                key={value}
                selected={value === locale}
                aria-current={value === locale ? "true" : undefined}
                onClick={() => onChoose(value)}
                lang={value}
                sx={{ borderRadius: 3, mb: 1 }}
              >
                <ListItemText primary={localeNames[value]} />
                {value === locale && <span aria-hidden="true">✓</span>}
              </ListItemButton>
            ))}
          </List>
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose}>{text.close}</Button>
        </DialogActions>
      </Dialog>
    </ThemeProvider>
  );
}
