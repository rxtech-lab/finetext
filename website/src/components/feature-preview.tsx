"use client";

import Image from "next/image";
import { useState } from "react";
import type { Messages } from "@/lib/messages";
import { Icon } from "./icon";

const icons = ["rewrite", "translate", "image"] as const;

export function FeaturePreview({ text: t }: { text: Messages }) {
  const [selected, setSelected] = useState(0);
  const mode = icons[selected];

  return <section className="features wrap" id="features">
    <div className="feature-copy">
      <p className="eyebrow">{t.featuresLink}</p>
      <h2>{t.sectionTitle}</h2>
      <div className="feature-controls">
        {t.features.map(({ title }, i) => <button
          type="button" key={title} aria-pressed={i === selected}
          aria-controls="feature-example" onClick={() => setSelected(i)}
        >
          <Icon kind={icons[i]} />{title}
        </button>)}
      </div>
      <p className="feature-body" key={mode} aria-live="polite">{t.features[selected].body}</p>
    </div>
    <figure className="feature-stage" id="feature-example" aria-label={t.previewNote}>
      <Image className="stage-backdrop" src="/alpine.webp" alt="" fill unoptimized />
      <div className="app-window">
        <div className="window-title">
          <span className="traffic-lights" aria-hidden="true" />
          <Image src="/icon.svg" width={20} height={20} alt="" />FineText
        </div>
        <div className="window-content">
          <strong>{t.original}</strong>
          <p>{t.draft}</p>
          <div key={mode} className="sample-result">
            <strong><Icon kind={mode} />
              {mode === "rewrite" ? t.platform : mode === "translate" ? "日本語" : t.features[selected].title}
            </strong>
            {mode === "rewrite" && <p>{t.result}</p>}
            {mode === "translate" && <p lang="ja">朝5時に起きた甲斐があった。最初のヨットが姿を見せるまで、湖は私たちだけのものだった。</p>}
            {mode === "image" && <Image src="/lakeside.webp" width={360} height={130} unoptimized alt={t.imageAlt} />}
          </div>
        </div>
      </div>
    </figure>
  </section>;
}
