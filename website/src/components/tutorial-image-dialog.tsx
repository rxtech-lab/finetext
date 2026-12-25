"use client";

import Image from "next/image";
import { Button, Dialog, DialogActions, DialogContent, DialogTitle, ThemeProvider } from "@mui/material";
import dimensions from "@/lib/tutorial-images.json";
import { theme } from "./providers";

export function TutorialImageDialog({
  open,
  image,
  alt,
  enlarge,
  close,
  onClose,
}: {
  open: boolean;
  image: keyof typeof dimensions;
  alt: string;
  enlarge: string;
  close: string;
  onClose: () => void;
}) {
  const size = dimensions[image];
  return (
    <ThemeProvider theme={theme}>
      <Dialog open={open} onClose={onClose} fullWidth maxWidth="lg" aria-labelledby="screenshot-title">
        <DialogTitle id="screenshot-title">{enlarge}</DialogTitle>
        <DialogContent>
          <Image src={`/tutorials/${image}.webp`} alt={alt} width={size.width} height={size.height} sizes="90vw" className="tutorial-zoom" />
        </DialogContent>
        <DialogActions>
          <Button onClick={onClose}>{close}</Button>
        </DialogActions>
      </Dialog>
    </ThemeProvider>
  );
}
