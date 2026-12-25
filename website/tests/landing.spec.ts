import { test, expect, type Locator, type Page } from "@playwright/test";
import { locales } from "../src/lib/locales";
import { messages } from "../src/lib/messages";
import { chapterKinds, scenes } from "../src/lib/motion/scenes";

test("negotiates browser language and preserves explicit paths", async ({ browser }) => {
  const context = await browser.newContext({ locale: "zh-HK" });
  const page = await context.newPage();
  await page.goto("/");
  await expect(page).toHaveURL(/\/zh-HK$/);
  await expect(page.locator("html")).toHaveAttribute("lang", "zh-HK");
  await page.goto("/en");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("A little polish. A lot more you.");
  await context.close();
});
test("dialog remembers explicit locale on future visits", async ({ page, context }) => {
  await page.goto("/en");
  await page.getByRole("button", { name: "Choose your language" }).click();
  await expect(page.getByRole("dialog")).toBeVisible();
  await page.getByRole("button", { name: "繁體中文（台灣）" }).click();
  await expect(page).toHaveURL(/\/zh-TW$/);
  await expect(page.getByRole("dialog")).not.toBeVisible();
  expect((await context.cookies()).find(cookie => cookie.name === "finetext-locale")?.value).toBe("zh-TW");
  await page.setExtraHTTPHeaders({ "Accept-Language": "en-US" });
  await page.goto("/");
  await expect(page).toHaveURL(/\/zh-TW$/);
});
async function scrollToChapter(page: Page, kind: string) {
  await page.locator(`[data-chapter="${kind}"]`).evaluate(chapter => {
    const { top, height } = chapter.getBoundingClientRect();
    scrollTo({ top: scrollY + top + height / 2 - innerHeight * (innerWidth <= 900 ? .72 : .5), behavior: "instant" });
  });
}
/** Counts opaque pixels, so a blank canvas can't pass for a rendered scene. */
const painted = (canvas: Locator) => canvas.evaluate((element: HTMLCanvasElement) => {
  const { data } = element.getContext("2d")!.getImageData(0, 0, element.width, element.height);
  let count = 0;
  for (let i = 3; i < data.length; i += 4) if (data[i] > 250) count++;
  return count / (data.length / 4);
});

for (const viewport of [{ width: 1440, height: 900 }, { width: 375, height: 812 }]) {
  for (const locale of locales) {
    test(`plays every ${locale} chapter without overflow at ${viewport.width}px`, async ({ page }, testInfo) => {
      const errors: string[] = [];
      page.on("pageerror", error => errors.push(error.message));
      page.on("console", message => { if (message.text().includes("MotionSwift")) errors.push(message.text()); });
      await page.setViewportSize(viewport);
      const t = messages[locale];
      await page.goto(`/${locale}`);
      await expect(page.locator("html")).toHaveAttribute("lang", locale);
      await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
      const canvas = page.locator(".stage-canvas");
      for (const [i, kind] of chapterKinds.entries()) {
        await scrollToChapter(page, kind);
        await expect(canvas).toHaveAttribute("data-scene", kind);
        await expect(canvas).toHaveAttribute("data-ready", "true");
        await expect(page.getByRole("figure", { name: t.chapters[i].title })).toBeInViewport({ ratio: .9 });
        await expect(page.getByRole("heading", { level: 3, name: t.chapters[i].title })).toBeInViewport();
        await expect.poll(() => painted(canvas)).toBeGreaterThan(.12);
        expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
      }
      if (locale === "en") await page.screenshot({ path: testInfo.outputPath("insights.png") });
      expect(errors).toEqual([]);
    });
  }
}

test("pauses the stage on a finished scene and resumes", async ({ page }) => {
  await page.goto("/en");
  await scrollToChapter(page, "video");
  const canvas = page.locator(".stage-canvas");
  await expect(canvas).toHaveAttribute("data-scene", "video");
  await page.getByRole("button", { name: "Pause animation" }).click();
  const still = String(Math.round(scenes.video.still * 60));
  await expect(canvas).toHaveAttribute("data-frame", still);
  await page.waitForTimeout(400);
  await expect(canvas).toHaveAttribute("data-frame", still);
  await page.getByRole("button", { name: "Play animation" }).click();
  await expect(canvas).not.toHaveAttribute("data-frame", still);
});
test("scrolling drives the panorama and progress rail", async ({ page }) => {
  await page.goto("/en");
  const matrix = (selector: string, pseudo?: string) => page.locator(selector).evaluate((element, pseudo) => {
    const { e: x, d: scaleY } = new DOMMatrix(getComputedStyle(element, pseudo).transform);
    return { x, scaleY };
  }, pseudo);
  await expect.poll(async () => (await matrix(".stage-backdrop")).x).toBeCloseTo(0);
  await scrollToChapter(page, "flow");
  await expect.poll(async () => (await matrix(".stage-backdrop")).x).toBeLessThan(-100);
  await expect.poll(async () => (await matrix(".chapters", "::after")).scaleY).toBeGreaterThan(.2);
  const halfway = await matrix(".stage-backdrop");
  await scrollToChapter(page, "insights");
  await expect.poll(async () => (await matrix(".stage-backdrop")).x).toBeLessThan(halfway.x - 100);
  await expect.poll(async () => (await matrix(".chapters", "::after")).scaleY).toBeGreaterThan(.95);
});
test("reduced motion shows still scenes and settled text", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.goto("/en");
  await scrollToChapter(page, "flow");
  const canvas = page.locator(".stage-canvas");
  await expect(canvas).toHaveAttribute("data-scene", "flow");
  await expect(canvas).toHaveAttribute("data-frame", String(Math.round(scenes.flow.still * 60)));
  await expect(page.locator('[data-chapter="flow"] > div')).toHaveCSS("opacity", "1");
  await expect(page.locator(".stage-backdrop")).toHaveCSS("animation-name", "none");
});
test("keeps the story readable when the renderer can't load", async ({ page }) => {
  await page.route("**/renderer.wasm", route => route.abort());
  await page.goto("/en");
  await scrollToChapter(page, "check");
  await expect(page.getByRole("heading", { name: "Check before you post" })).toBeVisible();
  await expect(page.locator(".stage-backdrop")).toBeVisible();
  await expect(page.locator(".stage-toggle")).toHaveCount(0);
});

test("animates the landscape and respects reduced motion", async ({ page }) => {
  await page.emulateMedia({ reducedMotion: "no-preference" });
  await page.goto("/en");
  const bird = page.locator(".flock svg").first();
  await expect(bird).toBeVisible();
  await expect(bird).not.toHaveCSS("animation-name", "none");
  await page.emulateMedia({ reducedMotion: "reduce" });
  await expect(bird).toHaveCSS("animation-name", "none");
  await expect(page.locator("html")).toHaveCSS("scroll-behavior", "auto");
});
test("offers a direct asset download or an honest release fallback", async ({ page }, testInfo) => {
  const errors: string[] = [];
  page.on("pageerror", error => errors.push(error.message));
  await page.goto("/en");
  const download = page.getByRole("link", { name: "Download for Mac" });
  if (await download.count()) {
    await expect(download).toHaveAttribute("href", /^https:\/\/github.com\/rxtech-lab\/finetext\/releases\/download\/[^/]+\/FineText.dmg$/);
  } else {
    await expect(page.getByText("Download details are temporarily unavailable.")).toBeVisible();
    await expect(page.getByRole("link", { name: "View on GitHub" })).toHaveAttribute("href", "https://github.com/rxtech-lab/finetext/releases");
  }
  await page.screenshot({ path: testInfo.outputPath("desktop.png"), fullPage: true });
  expect(errors).toEqual([]);
});
test("unknown routes return 404", async ({ page }) => {
  const response = await page.goto("/fr");
  expect(response?.status()).toBe(404);
});
