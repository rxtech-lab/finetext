import Link from "next/link";
import type { Locale } from "@/lib/locales";
import { tutorialsFor, tutorialUI } from "@/lib/tutorials";
import { Icon } from "./icon";

export function TutorialCards({ locale }: { locale: Locale }) {
  const ui = tutorialUI(locale);
  return <div className="tutorial-grid">{tutorialsFor(locale).map((guide, index) => <Link key={guide.slug} href={`/${locale}/tutorials/${guide.slug}`} className={`tutorial-card tutorial-card-${index}`}>
    <div className="tutorial-card-top"><span className="tutorial-index">0{index + 1}</span><span>{guide.time}</span></div>
    <h3>{guide.title}</h3><p>{guide.description}</p>
    <span className="text-link">{ui.open}<Icon kind="arrow" /></span>
  </Link>)}</div>;
}
