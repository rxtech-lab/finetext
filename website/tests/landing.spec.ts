import { test, expect } from "@playwright/test";
import { locales } from "../src/lib/locales";
import { messages } from "../src/lib/messages";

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
for (const viewport of [{ width: 1440, height: 900 }, { width: 375, height: 812 }]) {
  for (const locale of locales) {
    test(`switches ${locale} feature previews without overflow at ${viewport.width}px`, async ({ page }, testInfo) => {
      await page.setViewportSize(viewport);
      const t = messages[locale];
      await page.goto(`/${locale}`);
      await expect(page.locator("html")).toHaveAttribute("lang", locale);
      await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
      const preview = page.getByRole("figure", { name: t.previewNote });
      const [rewrite, translate, image] = t.features;
      const controls = page.locator("#features");
      await expect(controls.getByRole("button", { name: rewrite.title, pressed: true })).toBeVisible();
      await expect(preview.getByText(t.result)).toBeVisible();
      if (locale === "en" && viewport.width === 375) {
        await page.screenshot({ path: testInfo.outputPath("mobile.png"), fullPage: true });
      }

      for (const feature of [translate, image, rewrite]) {
        const button = controls.getByRole("button", { name: feature.title, exact: true });
        await button.click();
        await expect(button).toHaveAttribute("aria-pressed", "true");
        await expect(controls.getByRole("button", { pressed: true })).toHaveCount(1);
        await expect(controls.getByText(feature.body)).toBeVisible();
        await expect(preview.getByText(t.draft)).toBeVisible();
        if (feature === translate) {
          await expect(preview.locator('[lang="ja"]')).toContainText("湖");
        } else if (feature === image) {
          const sample = preview.getByRole("img", { name: t.imageAlt });
          await expect(sample).toBeVisible();
          await expect.poll(() => sample.evaluate((el: HTMLImageElement) => el.naturalWidth)).toBeGreaterThan(0);
        } else {
          await expect(preview.getByText(t.result)).toBeVisible();
        }
        expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
      }
    });
  }
}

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
