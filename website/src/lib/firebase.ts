import type { Analytics } from "firebase/analytics";

// Firebase web config is a public identifier, not a secret.
const firebaseConfig = {
  apiKey: "AIzaSyBPzv_ZqC07o1SkzSEDvq8lDiTD7CuGsF0",
  authDomain: "finetext-55423.firebaseapp.com",
  projectId: "finetext-55423",
  storageBucket: "finetext-55423.firebasestorage.app",
  messagingSenderId: "327491769766",
  appId: "1:327491769766:web:bb0d5f0eda52335f7e2b67",
  measurementId: "G-MK1KYD2TPB",
};

type AnalyticsClient = {
  analytics: Analytics;
  logEvent: (analyticsInstance: Analytics, eventName: string, eventParams?: Record<string, unknown>) => void;
};

let client: Promise<AnalyticsClient | null> | undefined;

/** Lazily loads and initializes Google Analytics in the browser so Firebase stays out of the initial JS bundle. */
export function getBrowserAnalytics(): Promise<AnalyticsClient | null> {
  if (typeof window === "undefined") return Promise.resolve(null);
  client ??= Promise.all([import("firebase/app"), import("firebase/analytics")])
    .then(async ([{ getApps, initializeApp }, { getAnalytics, isSupported, logEvent }]) => {
      if (!(await isSupported())) return null;
      const app = getApps()[0] ?? initializeApp(firebaseConfig);
      // Sends the initial page_view automatically; PageViewTracker logs later client-side navigations.
      return { analytics: getAnalytics(app), logEvent };
    })
    .catch(() => null);
  return client;
}
