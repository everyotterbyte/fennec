// Train: the monthly limit, Go and a run to a finished model with the fake trainer, Cancel of a
// waiting and of a training run, Try again showing the cost first, and Finish naming a model it loses.
import { axe, call, expect, newSession, test } from "./fixtures";

async function limit(page: import("@playwright/test").Page, dollars: string) {
  await page.getByRole("link", { name: "Settings" }).click();
  const field = page.getByLabel("Monthly limit");
  await field.fill(dollars);
  await field.press("Enter");
  await expect(page.getByText(`of $${Number(dollars).toLocaleString("en-US")}`)).toBeVisible();
}

test("over the limit Go is off, with the way to change it", async ({ page, open }) => {
  await newSession(20);
  await open("/settings");
  await limit(page, "5");
  await page.getByRole("link", { name: "Train" }).click();
  await expect(page.getByText("This would pass your monthly limit of $5.")).toBeVisible();
  await expect(page.getByRole("button", { name: /^Go/ })).toBeDisabled();
  await axe(page, "train, over the limit");
  await page.getByRole("button", { name: "Change the limit…" }).click();
  await expect(page.getByRole("heading", { name: "Settings" })).toBeVisible();
  await limit(page, "10000");
});

test("Go, a run trains to a finished model with its scores; Finish names a model it would lose", async ({ page, open }) => {
  await newSession(30);
  await open("/train");
  await expect(page.getByRole("checkbox", { name: "Whisper large-v3-turbo" })).toBeChecked();
  await expect(page.getByText(/^At most \$8/)).toBeVisible();
  await expect(page.getByText(/takes? not looked at yet/)).toBeVisible();
  await axe(page, "train, choose");
  await page.keyboard.press("Meta+Enter");
  await expect(page.getByRole("table", { name: "Runs" })).toBeVisible();
  await expect(page.getByText("Training", { exact: true })).toBeVisible({ timeout: 60_000 });
  await expect(page.getByText(/^Step/)).toBeVisible();
  await axe(page, "train, running");
  await expect(page.getByText(/^Done · /)).toBeVisible({ timeout: 90_000 });
  await expect(page.getByText(/Takes fixed for this session on/)).toBeVisible();
  await expect(page.getByText(/^Words wrong on \d+ held-out takes/)).toBeVisible();
  await expect(page.getByText("Not in Fennec yet")).toBeVisible();
  await axe(page, "train, results");
  // The app lists the model.
  expect(((await call("GET", "/session/models")).body.models as unknown[]).length).toBe(1);

  // The Session page lists it as not in Fennec yet; Finish asks, Cancel has the focus, untick names the loss.
  await page.getByRole("link", { name: "Session" }).click();
  await expect(page.getByLabel("Not in Fennec yet")).toContainText("Whisper large-v3-turbo");
  await page.getByRole("button", { name: "Finish…" }).click();
  const dialog = page.getByRole("alertdialog", { name: "Finish this session?" });
  await expect(dialog.getByRole("button", { name: /^Cancel/ })).toBeFocused();
  await dialog.getByRole("checkbox", { name: /Whisper large-v3-turbo/ }).click();
  await expect(dialog).toContainText("Whisper large-v3-turbo will be deleted without going to Fennec.");
  await axe(page, "session, finish");
  await page.keyboard.press("Escape");
  await expect(dialog).toHaveCount(0);
  await expect(page.getByRole("button", { name: "Finish…" })).toBeFocused();
});

test("Cancel: a waiting run at once, a training one after asking; Try again shows the cost first", async ({ page, open }) => {
  await newSession(30);
  await open("/train");
  await page.getByRole("checkbox", { name: "Whisper large-v3", exact: true }).click();
  await expect(page.getByText(/^At most \$20/)).toBeVisible();
  await page.getByRole("button", { name: /^Go/ }).click();
  const runs = page.getByRole("table", { name: "Runs" });
  await expect(runs.getByText("Waiting")).toBeVisible();
  await runs.getByRole("button", { name: "Cancel", exact: true }).click();
  await expect(runs.getByText("Cancelled")).toBeVisible();

  await expect(runs.getByText("Training", { exact: true })).toBeVisible({ timeout: 60_000 });
  await runs.getByRole("button", { name: "Cancel…" }).click();
  const ask = page.getByRole("alertdialog", { name: "Stop training Whisper large-v3-turbo?" });
  await expect(ask.getByRole("button", { name: /^Keep training/ })).toBeFocused();
  await axe(page, "train, cancel");
  await ask.getByRole("button", { name: "Stop training" }).click();
  await expect(runs.getByText("Cancelled")).toHaveCount(2, { timeout: 60_000 });

  await runs.getByRole("button", { name: "Try again" }).first().click();
  const again = page.getByRole("alertdialog", { name: /^Train .* again\?$/ });
  await expect(again).toContainText(/At most \$\d+ · about \$/);
  await expect(again).toContainText("This month");
  await again.getByRole("button", { name: /^Cancel/ }).click();
});
