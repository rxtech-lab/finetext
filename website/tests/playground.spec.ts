import { expect, test } from "@playwright/test";

test("opens the playground as a page and keeps its route when switching language", async ({ page }) => {
  await page.goto("/en");
  const link = page.getByRole("main").getByRole("link", { name: "Try playground", exact: true });
  await expect(link).toHaveAttribute("href", "/en/playground");
  await link.click();
  await expect(page).toHaveURL("/en/playground");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("Playground");
  await expect(page.getByRole("dialog")).toHaveCount(0);

  const draft = "Private multilingual draft";
  await page.locator("#draft").fill(draft);
  await page.locator("#preset").selectOption("linkedin");
  await page.locator("#tone").selectOption("friendly");
  await page.getByRole("button", { name: "Choose your language" }).click();
  await expect(page.getByRole("button", { name: "English" })).toHaveAttribute("aria-current", "true");
  await page.getByRole("button", { name: "繁體中文（台灣）" }).click();
  await expect(page).toHaveURL("/zh-TW/playground");
  await expect(page.getByRole("heading", { level: 1 })).toHaveText("創作體驗");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(page.locator("#draft")).toHaveValue(draft);
  await expect(page.locator("#preset")).toHaveValue("linkedin");
  await expect(page.locator("#tone")).toHaveValue("friendly");
  await expect(page.locator("#prompt")).toContainText(draft);

  await page.reload();
  await expect(page.locator("#draft")).not.toHaveValue(draft);
  await expect(page.locator("#preset")).toHaveValue("x");
});

test("renders prompts in browsers without Intl.Segmenter", async ({ page }) => {
  await page.addInitScript(() => { Object.defineProperty(Intl, "Segmenter", { value: undefined }); });
  await page.goto("/en/playground");
  await page.locator("#draft").fill("A new draft 🌏");
  await expect(page.locator("#prompt")).toContainText("A new draft 🌏");
});

test("renders preset rules and tone changes without losing the draft", async ({ page }) => {
  await page.goto("/en/playground");
  const preset = page.locator("#preset");
  const tone = page.locator("#tone");
  const prompt = page.locator("#prompt");
  const draft = "A new version is coming on Friday.";
  await page.locator("#draft").fill(draft);
  await expect(preset).toHaveValue("x");
  await expect(tone).toHaveValue("witty");
  await expect(prompt).toContainText("280 characters");
  await expect(prompt).not.toContainText("{{ character_limit }}");
  await tone.selectOption("friendly");
  await expect(prompt).toContainText(/friendly/i);
  await preset.selectOption("linkedin");
  await expect(tone).toHaveValue("professional");
  await expect(prompt).toContainText("one-line hook");
  await expect(prompt).not.toContainText("280 characters");
  await preset.selectOption("grammar");
  await expect(tone).toBeDisabled();
  await expect(prompt).toContainText("Proofread");
  await preset.selectOption("cantonese");
  await expect(tone).toBeEnabled();
  await expect(prompt).toContainText("Hong Kong Cantonese");
  await preset.selectOption("emailSend");
  await expect(prompt).toContainText("<subject>");
  await expect(prompt).toContainText(draft);
});

test("cleans a draft, copies the visible prompt and confirms reset", async ({ page, context }) => {
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await page.goto("/en/playground");
  const draft = page.locator("#draft");
  const sample = await draft.inputValue();
  const copy = page.getByRole("button", { name: "Copy prompt" });
  await draft.fill("   ");
  await expect(copy).toBeDisabled();
  await draft.fill("  A  real  draft  !  ");
  await page.getByRole("button", { name: "Clean up" }).click();
  await expect(draft).toHaveValue("A real draft!");
  const prompt = page.locator("#prompt");
  await expect(prompt).toContainText("A real draft!");
  await copy.click();
  await expect(page.getByText("Prompt copied", { exact: true })).toBeVisible();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(await prompt.textContent());

  const reset = page.getByRole("button", { name: "Reset", exact: true });
  const dialog = page.getByRole("dialog");
  await reset.click();
  await expect(dialog).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(dialog).toBeHidden();
  await expect(draft).toHaveValue("A real draft!");
  await reset.click();
  await dialog.getByRole("button", { name: "Reset", exact: true }).click();
  await expect(dialog).toBeHidden();
  await expect(draft).toHaveValue(sample);
});

for (const viewport of [{ width: 1440, height: 900 }, { width: 375, height: 812 }]) {
  test(`renders all playground locales at ${viewport.width}px without overflow`, async ({ page }) => {
    const errors: string[] = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.setViewportSize(viewport);
    const titles = { en: "Playground", "zh-CN": "创作体验", "zh-TW": "創作體驗", "zh-HK": "創作體驗" };
    for (const [locale, title] of Object.entries(titles)) {
      await page.goto(`/${locale}/playground`);
      await expect(page.locator("html")).toHaveAttribute("lang", locale);
      await expect(page.getByRole("heading", { level: 1 })).toHaveText(title);
      await expect(page.locator("#draft")).toBeEditable();
      await expect(page.locator("#prompt")).toBeVisible();
      const longWord = "a".repeat(200);
      await page.locator("#draft").fill(longWord);
      await expect(page.locator("#prompt")).toContainText(longWord);
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    }
    expect(errors).toEqual([]);
  });
}

test("rejects unknown playground locales", async ({ page }) => {
  expect((await page.goto("/fr/playground"))?.status()).toBe(404);
});
