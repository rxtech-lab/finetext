import { expect, test, type Page } from "@playwright/test";
import { rewriteMessages } from "../src/components/rewrite/messages";
import { locales } from "../src/lib/locales";
import type { RewriteEvent } from "../src/lib/rewrite/contracts";

const source = "I very like this lake.";
const events: RewriteEvent[] = [
  { type: "stage", stage: "rewrite", round: 0 },
  { type: "delta", text: "I really like " }, { type: "delta", text: "this lake." },
  { type: "stage", stage: "score", round: 0 },
  { type: "original", score: 80 }, { type: "draft", round: 0, score: 45, best: true },
  { type: "stage", stage: "translate", round: 1, language: "Japanese" },
  { type: "stage", stage: "return", round: 1, language: "English" },
  { type: "delta", text: "I like this lake a lot." },
  { type: "stage", stage: "score", round: 1 }, { type: "draft", round: 1, score: 12, best: true },
  { type: "done", text: "I like this lake a lot.", score: 12, round: 1 },
];
const lines = (list: object[]) => list.map((event) => JSON.stringify(event) + "\n").join("");

/** Answers each request in turn and records what the page sent. The last answer repeats. */
async function serve(page: Page, ...answers: { status?: number; body: string }[]) {
  const requests: Record<string, unknown>[] = [];
  await page.route("**/api/rewrite", async (route) => {
    requests.push(route.request().postDataJSON());
    const { status = 200, body } = answers.length > 1 ? answers.shift()! : answers[0];
    await route.fulfill({ status, contentType: "application/x-ndjson", body });
  });
  return requests;
}
const paste = (page: Page, count: number) => page.locator("#rewrite-text").evaluate((field, count) => {
  const pixel = Uint8Array.from(atob("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="), (c) => c.charCodeAt(0));
  const data = new DataTransfer();
  for (let i = 0; i < count; i++) data.items.add(new File([pixel], `${i}.png`, { type: "image/png" }));
  field.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
}, count);

test("Enter sends, Shift+Enter adds a line, and the field stops growing at ten rows", async ({ page }) => {
  const requests = await serve(page, { body: lines(events) });
  await page.goto("/en");
  const field = page.locator("#rewrite-text");
  await page.getByRole("button", { name: "Try it online" }).click();
  await expect(field).toBeFocused();
  await field.press("Enter");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  const height = async () => (await field.boundingBox())!.height;
  const single = await height();
  await field.pressSequentially("one");
  await field.press("Shift+Enter");
  await field.pressSequentially("two");
  await expect(field).toHaveValue("one\ntwo");
  expect(await height()).toBeGreaterThan(single);
  await field.fill(Array(10).fill("row").join("\n"));
  const ten = await height();
  await field.fill(Array(30).fill("row").join("\n"));
  expect(await height()).toBeCloseTo(ten, 0);
  expect(ten).toBeCloseTo(single + 9 * 24, 0);

  // Enter that confirms an input method's candidate must not send.
  await field.dispatchEvent("keydown", { key: "Enter", isComposing: true, bubbles: true });
  expect(requests).toHaveLength(0);
  await field.fill("x".repeat(2001));
  await expect(page.getByText("2,001 / 2,000 characters")).toBeVisible();
  await expect(page.getByRole("button", { name: "Rewrite", exact: true })).toBeDisabled();
  await field.fill(source);
  await field.press("Enter");
  await expect(page.getByRole("dialog", { name: "Talk like a native" })).toBeVisible();
  expect(requests).toEqual([{ text: source, preset: "native", locale: "en" }]);
});

test("plays the rewrite, then shows the original, the new text or both", async ({ page, context }) => {
  await context.grantPermissions(["clipboard-read", "clipboard-write"]);
  await serve(page, { body: lines(events) });
  await page.goto("/en");
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  const dialog = page.getByRole("dialog");
  const text = dialog.locator("[data-view]");
  const copy = dialog.getByRole("button", { name: "Copy" });
  await expect(copy).toBeEnabled();
  await expect(dialog.getByRole("status")).toHaveText("Done");
  await expect(text.locator("del")).toHaveText(["very"]);
  await expect(text.locator("ins")).toHaveText(["a ", "lot"]);
  await expect(dialog.getByRole("list", { name: "AI score" })).toContainText(/Your text80Rewrite45Round 112kept/);
  await copy.click();
  expect(await page.evaluate(() => navigator.clipboard.readText())).toBe("I like this lake a lot.");
  await dialog.getByRole("radio", { name: "Original" }).check();
  await expect(text).toHaveText(source);
  await dialog.getByRole("radio", { name: "New" }).check();
  await expect(text).toHaveText("I like this lake a lot.");

  await page.goBack();
  await expect(dialog).toHaveCount(0);
  await expect(page).toHaveURL("/en");
  await expect(page.locator("#rewrite-text")).toHaveValue(source);
});

test("offers every preset in a dialog and sends the chosen one", async ({ page }) => {
  const requests = await serve(page, { body: lines(events) });
  await page.goto("/en");
  await page.getByRole("button", { name: "Preset: Talk like a native" }).click();
  const dialog = page.getByRole("dialog", { name: "Choose a preset" });
  await expect(dialog.getByRole("button", { name: "Talk like a native" })).toHaveAttribute("aria-pressed", "true");
  await dialog.getByRole("region", { name: "LinkedIn" }).getByRole("button", { name: "Post" }).click();
  await expect(dialog).toBeHidden();
  await expect(page.getByRole("button", { name: "Preset: LinkedIn · Post" })).toBeVisible();
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  await expect.poll(() => requests[0]?.preset).toBe("linkedin");
});

test("shows pasted images as thumbnails without sending them", async ({ page }) => {
  const requests = await serve(page, { body: lines(events) });
  await page.goto("/en");
  await paste(page, 2);
  await expect(page.getByRole("img", { name: /Pasted image/ })).toHaveCount(2);
  await page.getByRole("button", { name: "Remove image 1" }).click();
  await expect(page.getByRole("img", { name: /Pasted image/ })).toHaveCount(1);
  await paste(page, 5);
  await expect(page.getByRole("img", { name: /Pasted image/ })).toHaveCount(4);
  await expect(page.getByText("You can attach up to 4 images.")).toBeVisible();
  await expect(page.getByRole("button", { name: "Rewrite", exact: true })).toBeDisabled();
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  await expect(page.getByRole("dialog").getByRole("img")).toHaveCount(4);
  expect(Object.keys(requests[0]).sort()).toEqual(["locale", "preset", "text"]);
});

test("asks for sign-in after the free rewrites and restores the draft on return", async ({ page }) => {
  await serve(page, { status: 401, body: JSON.stringify({ code: "signin" }) });
  await page.route("**/api/auth/login**", (route) => route.fulfill({ status: 302, headers: { location: "/en?signin=failed" } }));
  await page.goto("/en");
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  const gate = page.getByRole("dialog", { name: "You’ve used your 10 free rewrites" });
  await expect(gate).toContainText("Flowcy plan");
  await gate.getByRole("button", { name: "Sign in" }).click();
  await expect(page.getByText("Sign-in didn’t finish. Try again.")).toBeVisible();
  await expect(page).toHaveURL("/en");
  await expect(page.locator("#rewrite-text")).toHaveValue(source);
});

test("links to Flowcy when the plan can't cover a rewrite, then retries", async ({ page }) => {
  await serve(page, { status: 402, body: JSON.stringify({ code: "plan" }) }, { body: lines([{ type: "error", code: "limit" }]) }, { body: lines(events) });
  await page.goto("/en");
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  const plan = page.getByRole("dialog", { name: "Subscribe to Flowcy to keep going" });
  await expect(plan.getByRole("link", { name: "See plans" })).toHaveAttribute("href", "https://flowcy.dev/dashboard/settings/billing");
  await plan.getByRole("button", { name: "Try again" }).click();
  await page.getByRole("dialog", { name: "You’ve reached your Flowcy AI limit" }).getByRole("button", { name: "Try again" }).click();
  await expect(page.getByRole("button", { name: "Copy" })).toBeEnabled();
});

test("passes a Turnstile check and continues the same rewrite", async ({ page }) => {
  await page.route("https://challenges.cloudflare.com/**", (route) => route.fulfill({
    contentType: "text/javascript",
    body: "window.turnstile = { render: (_, options) => { setTimeout(() => options.callback('token-' + options.sitekey), 50); return '1'; }, remove() {} };",
  }));
  const requests = await serve(page, { status: 403, body: JSON.stringify({ code: "challenge", siteKey: "site" }) }, { body: lines(events) });
  await page.goto("/en");
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  await expect(page.getByRole("button", { name: "Copy" })).toBeEnabled();
  expect(requests.map(({ turnstile }) => turnstile)).toEqual([undefined, "token-site"]);
});

test("recovers from an interrupted stream", async ({ page }) => {
  await serve(page, { body: lines(events.slice(0, 2)) }, { body: lines(events) });
  await page.goto("/en");
  await page.locator("#rewrite-text").fill(source);
  await page.locator("#rewrite-text").press("Enter");
  await expect(page.getByRole("status")).toContainText("The rewrite didn’t finish.");
  await page.getByRole("button", { name: "Try again" }).click();
  await expect(page.getByRole("button", { name: "Copy" })).toBeEnabled();
});

for (const viewport of [{ width: 1440, height: 900 }, { width: 375, height: 812 }]) {
  test(`stays at the bottom in every locale at ${viewport.width}px without overflow`, async ({ page }) => {
    const errors: string[] = [];
    page.on("pageerror", (error) => errors.push(error.message));
    await page.setViewportSize(viewport);
    await serve(page, { body: lines(events) });
    for (const locale of locales) {
      const text = rewriteMessages[locale];
      await page.goto(`/${locale}`);
      const field = page.getByRole("textbox", { name: text.field });
      for (const position of [0, .5, 1]) {
        await page.evaluate((ratio) => scrollTo({ top: document.documentElement.scrollHeight * ratio, behavior: "instant" }), position);
        await expect(field).toBeInViewport({ ratio: 1 });
      }
      const [footer, dock] = await Promise.all([page.locator("body > footer").boundingBox(), field.boundingBox()]);
      expect(footer!.y + footer!.height).toBeLessThanOrEqual(dock!.y);
      await field.fill("好".repeat(300) + "a".repeat(200));
      await field.press("Enter");
      await expect(page.getByRole("button", { name: text.copy })).toBeEnabled({ timeout: 15_000 });
      expect(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth)).toBe(true);
    }
    expect(errors).toEqual([]);
  });
}

test("sends old playground links to the landing page", async ({ page }) => {
  await page.goto("/zh-TW/playground");
  await expect(page).toHaveURL("/zh-TW");
  await expect(page.getByRole("link", { name: /playground/i })).toHaveCount(0);
});

for (const width of [375, 1280]) {
  test(`starts a separate draft and reopens history without a request at ${width}px`, async ({ page }) => {
    await page.setViewportSize({ width, height: 812 });
    const requests = await serve(page, { body: lines(events) }, { body: lines([
      { type: "stage", stage: "rewrite", round: 0 }, { type: "delta", text: "The sun is out." },
      { type: "done", round: 0, text: "The sun is out.", score: null },
    ]) });
    await page.goto("/en");
    const field = page.locator("#rewrite-text");
    await field.fill(source);
    await field.press("Enter");
    const tool = (name: string) => page.getByRole("button", { name, exact: true });
    await expect(tool("Copy")).toBeEnabled();
    await tool("New rewrite").click();
    const dialog = page.getByRole("dialog", { name: "New rewrite" });
    await expect(dialog.getByRole("textbox")).toHaveValue("");
    await expect(dialog.getByRole("button", { name: "Rewrite" })).toBeDisabled();
    await dialog.getByRole("textbox").fill("The sun are out.");
    await dialog.getByRole("combobox").selectOption("grammar");
    await dialog.getByRole("button", { name: "Rewrite" }).click();
    await expect(tool("Copy")).toBeEnabled();
    await expect(page.getByRole("dialog").locator("[data-view]")).toContainText("sun");
    expect(requests[1]).toMatchObject({ text: "The sun are out.", preset: "grammar" });
    const history = page.getByRole("complementary", { name: "History" });
    if (width === 1280) {
      await expect(history).toBeVisible();
      await tool("Hide history").click();
      await expect(history).toBeHidden();
      await expect(tool("History")).toBeFocused();
    } else {
      await expect(history).toBeHidden();
    }
    await tool("History").click();
    await expect(history.getByRole("listitem")).toHaveCount(2);
    await expect(history.locator("[aria-current=true]")).toContainText("The sun are out.");
    await history.getByRole("button", { name: /very like/ }).click();
    if (width === 375) await expect(history).toBeHidden();
    else await expect(history.locator("[aria-current=true]")).toContainText(source);
    await expect(page.getByRole("list", { name: "AI score" })).toContainText("12");
    await page.getByRole("radio", { name: "New", exact: true }).check();
    await expect(page.locator("[data-view]")).toHaveText("I like this lake a lot.");
    await tool("Account").click();
    const account = page.getByRole("dialog", { name: "Account" });
    await expect(account.getByRole("button", { name: "Sign in" })).toBeVisible();
    await account.getByRole("button", { name: "Close" }).click();
    if (width === 375) await tool("History").click();
    page.once("dialog", (confirmation) => confirmation.accept());
    await history.getByRole("button", { name: "Clear history" }).click();
    await expect(history.getByText("No completed rewrites yet.")).toBeVisible();
    expect(requests).toHaveLength(2);
  });
}
