"use client";
import { useEffect } from "react";
import { usePathname } from "next/navigation";

/**
 * Records Google Analytics page views. Firebase sends the initial page_view itself when Analytics starts,
 * so this only logs the App Router's client-side navigations that follow.
 */
// Module scope survives the layout remount that happens when the [locale] segment changes.
let lastTrackedPath: string | null = null;

export function PageViewTracker() {
  const pathname = usePathname();
  useEffect(() => {
    const isInitial = lastTrackedPath === null;
    if (lastTrackedPath === pathname) return;
    lastTrackedPath = pathname;
    let cancelled = false;

    const run = () => {
      import("@/lib/firebase")
        .then(({ getBrowserAnalytics }) => getBrowserAnalytics())
        .then((client) => {
          if (!client || cancelled || isInitial) return;
          client.logEvent(client.analytics, "page_view", {
            page_path: pathname,
            page_location: window.location.href,
            page_title: document.title,
          });
        })
        .catch(() => {});
    };

    if (isInitial) {
      if (typeof window.requestIdleCallback === "function") {
        const id = window.requestIdleCallback(run, { timeout: 2500 });
        return () => { cancelled = true; window.cancelIdleCallback(id); };
      }
      const timer = window.setTimeout(run, 1200);
      return () => { cancelled = true; window.clearTimeout(timer); };
    }

    run();
    return () => { cancelled = true; };
  }, [pathname]);
  return null;
}
