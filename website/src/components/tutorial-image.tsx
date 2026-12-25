"use client";
import dynamic from "next/dynamic";
import Image from "next/image";
import { useState } from "react";
import dimensions from "@/lib/tutorial-images.json";

const loadTutorialImageDialog = () => import("./tutorial-image-dialog").then((mod) => mod.TutorialImageDialog);
const TutorialImageDialog = dynamic(loadTutorialImageDialog, { ssr: false });

export function TutorialImage({ image, alt, caption, enlarge, close }: { image: keyof typeof dimensions; alt: string; caption: string; enlarge: string; close: string }) {
  const [open, setOpen] = useState(false);
  const [mounted, setMounted] = useState(false);
  const size = dimensions[image];
  return <>
    <figure className="tutorial-figure">
      <button
        type="button"
        className="tutorial-image-button"
        onClick={() => { setMounted(true); setOpen(true); }}
        onPointerEnter={() => { void loadTutorialImageDialog(); }}
        onFocus={() => { void loadTutorialImageDialog(); }}
        aria-label={enlarge}
      >
        <Image src={`/tutorials/${image}.webp`} alt={alt} width={size.width} height={size.height} sizes="(max-width: 900px) 90vw, 650px" />
        <span className="tutorial-image-hint">{enlarge} ↗</span>
      </button><figcaption>{caption}</figcaption>
    </figure>
    {mounted && (
      <TutorialImageDialog
        open={open}
        image={image}
        alt={alt}
        enlarge={enlarge}
        close={close}
        onClose={() => setOpen(false)}
      />
    )}
  </>;
}
