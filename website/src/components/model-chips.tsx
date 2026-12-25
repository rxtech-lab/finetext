import type { CSSProperties } from "react";

const dotColors = ["#3f7d6e", "#6b739b", "#b4854c", "#6c8fa2"];

export function ModelChips({ labels }: { labels: string[] }) {
  return <div className="model-options">{labels.map((label, i) =>
    <span key={label} className="model-chip" style={{ "--order": i } as CSSProperties}>
      <span className="chip-dot" style={{ background: dotColors[i] }} aria-hidden="true" />
      <span>{label}</span>
    </span>,
  )}</div>;
}
