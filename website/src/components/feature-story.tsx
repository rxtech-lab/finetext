"use client";

import Image from "next/image";
import { useEffect, useRef, useState } from "react";
import type { Messages } from "@/lib/messages";
import { chapterKinds, type ChapterKind } from "@/lib/motion/scenes";
import { MotionStage } from "./motion-stage";

const reducedMotion = "(prefers-reduced-motion: reduce)";

type FeatureStoryText = Pick<
  Messages,
  "featuresLink" | "sectionTitle" | "sectionBody" | "previewNote" | "pauseMotion" | "playMotion" | "chapters" | "motion"
>;

export function FeatureStory({ text: t }: { text: FeatureStoryText }) {
  const chapters = useRef<HTMLOListElement>(null);
  const [active, setActive] = useState<ChapterKind>("write");
  const [playing, setPlaying] = useState(true);
  const [ready, setReady] = useState(false);

  useEffect(() => {
    const preference = matchMedia(reducedMotion);
    const update = () => setPlaying(!preference.matches);
    update();
    preference.addEventListener("change", update);
    return () => preference.removeEventListener("change", update);
  }, []);

  // The chapter crossing a line below the middle of the screen owns the stage.
  useEffect(() => {
    const observer = new IntersectionObserver(entries => {
      const entry = entries.find(entry => entry.isIntersecting);
      if (entry) setActive((entry.target as HTMLElement).dataset.chapter as ChapterKind);
    }, { rootMargin: "-60% 0px -39%" });
    for (const chapter of chapters.current!.children) observer.observe(chapter);
    return () => observer.disconnect();
  }, []);

  const current = t.chapters[chapterKinds.indexOf(active)];
  return <section className="story" id="features">
    <div className="story-intro wrap">
      <p className="eyebrow">{t.featuresLink}</p>
      <h2>{t.sectionTitle}</h2>
      <p>{t.sectionBody}</p>
    </div>
    <div className="story-track wrap">
      <div className="story-stage">
        <figure aria-label={`${t.previewNote}: ${current.title}`}>
          <Image className="stage-backdrop" src="/alpine.webp" alt="" width={1983} height={793} unoptimized />
          <MotionStage kind={active} copy={t.motion} playing={playing} onReady={setReady} />
          {ready && <button type="button" className="stage-toggle" onClick={() => setPlaying(!playing)}
            aria-label={playing ? t.pauseMotion : t.playMotion}>
            <svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor" aria-hidden="true">
              {playing ? <path d="M7 5h3.5v14H7zM13.5 5H17v14h-3.5z" /> : <path d="M8 5v14l11-7z" />}
            </svg>
          </button>}
        </figure>
      </div>
      <ol className="chapters" ref={chapters}>
        {t.chapters.map(({ title, body }, i) => <li key={chapterKinds[i]} data-chapter={chapterKinds[i]}>
          <div>
            <h3>{title}</h3>
            <p>{body}</p>
          </div>
        </li>)}
      </ol>
    </div>
  </section>;
}
