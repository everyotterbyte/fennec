// Settings: the limit, text size and slow playback (kept per user), the budget card, and Replace the
// key, which shows the new key once and ends this sign-in. It runs last of the tests that use the key.
import { axe, call, expect, newSession, setKey, test } from "./fixtures";

test("reading preferences change the review; the budget card goes with Not now", async ({ page, open }) => {
  await newSession(10);
  await open("/settings");
  await axe(page, "settings");
  await page.getByRole("radio", { name: "XL" }).click();
  await expect(page.getByRole("radio", { name: "XL" })).toHaveAttribute("aria-checked", "true");
  await page.getByRole("radio", { name: "0.75×" }).click();
  await page.getByRole("link", { name: /^Review/ }).click();
  await expect(page.locator(".said")).toHaveCSS("font-size", "32px");
  await page.getByRole("link", { name: "Settings" }).click();
  await page.getByRole("radio", { name: "M", exact: true }).click();
  await page.getByRole("radio", { name: "1×" }).click();
  const card = page.getByText("Worth doing next");
  if (await card.isVisible()) {
    await page.getByRole("button", { name: "Not now" }).click();
    await expect(card).toHaveCount(0);
  }
});

test("Replace the key: shown once; the old key and this sign-in stop working", async ({ page, open }) => {
  await newSession(5, 0);
  await open("/settings");
  await page.getByRole("button", { name: "Replace…" }).last().click();
  const ask = page.getByRole("alertdialog", { name: "Replace the key?" });
  await expect(ask.getByRole("button", { name: /^Cancel/ })).toBeFocused();
  await ask.getByRole("button", { name: "Replace", exact: true }).click();
  const shown = page.getByRole("dialog", { name: "Your new key" });
  const k = ((await shown.locator("[data-secret]").textContent()) ?? "").trim();
  expect(k).toMatch(/^fk_[A-Za-z0-9_-]{40,}$/);
  expect((await call("GET", "/session")).status).toBe(401); // the old key
  setKey(k);
  expect((await call("GET", "/session")).status).toBe(200);
  await axe(page, "new key");
  await shown.getByRole("button", { name: "Done" }).click();
  await expect(page.getByRole("heading", { name: "Open this page from Fennec again" })).toBeVisible();
});
