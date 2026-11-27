// Session: Finish makes the page read-only, Reopen cancels it, Delete now asks and shows the deletion
// part by part, then the page for a deleted session; and the page for a used or missing sign-in link.
import { axe, expect, newSession, test } from "./fixtures";
import { webLink } from "../scripts/seed.ts";
import { API, key } from "./fixtures";

test("Finish: read-only, waiting for Fennec; Reopen undoes it", async ({ page, open }) => {
  await newSession(20);
  await open();
  await expect(page.locator("[role=row].cur")).toBeVisible();
  await page.keyboard.press("Meta+Enter");
  await expect(page.locator(".gridfoot .last")).toContainText("Approved");
  await page.getByRole("link", { name: "Session" }).click();
  await expect(page.getByLabel("Not in Fennec yet")).toContainText("1 change made here");
  await axe(page, "session");
  await page.getByRole("button", { name: "Finish…" }).click();
  await page.getByRole("alertdialog").getByRole("button", { name: "Finish", exact: true }).click();
  await expect(page.getByText("Waiting for Fennec to collect")).toBeVisible();
  await expect(page.getByText(/^Finished \d/)).toBeVisible();
  await axe(page, "session, finished");

  // Review is read-only: no answers, and the keys say why.
  await page.getByRole("link", { name: /^Review/ }).click();
  await expect(page.getByText("Finished: waiting for Fennec to collect")).toBeVisible();
  await expect(page.getByRole("button", { name: /^(Approve|Yes, it’s right|It’s right)$/ })).toHaveCount(0);
  await page.keyboard.press("Meta+Enter");
  await expect(page.locator(".gridfoot [role=alert]")).toContainText("This session is finished");
  await axe(page, "review, finished");
  await page.getByRole("button", { name: "Reopen" }).click();
  await expect(page.getByText("Finished: waiting for Fennec to collect")).toHaveCount(0);
  await expect(page.getByRole("button", { name: /^Leave out|^Leave it out/ })).toBeVisible();
});

test("Delete now asks with Cancel as the default, then shows the deletion and the deleted session", async ({ page, open }) => {
  await newSession(10, 0); // no recordings sent, so no upload link holds the session's last row
  await open("/session");
  await page.getByRole("button", { name: "Delete now…" }).click();
  const ask = page.getByRole("alertdialog", { name: "Delete this session now?" });
  await expect(ask.getByRole("button", { name: /^Cancel/ })).toBeFocused();
  await axe(page, "session, delete");
  await ask.getByRole("button", { name: "Delete", exact: true }).click();
  await expect(page.getByRole("heading", { name: /^Deleting this session|^Session deleted/ })).toBeVisible();
  await expect(page.getByRole("heading", { name: "Session deleted" })).toBeVisible({ timeout: 120_000 });
  await expect(page.getByRole("img", { name: "Deleted" })).toHaveCount(3);
  await expect(page.getByText("To train again, send your dictations from Fennec.")).toBeVisible();
  await axe(page, "session deleted");
  await page.getByRole("link", { name: "What deleting means" }).click();
  await expect(page.getByRole("heading", { name: "What deleting means" })).toBeVisible();
  await axe(page, "what deleting means");
});

test("a used or missing sign-in link: open the page from Fennec again", async ({ page, browser }) => {
  await newSession(5, 0);
  const link = new URL(await webLink(API, key()));
  await page.goto(`/${link.hash}`);
  await expect(page.getByRole("link", { name: /^Review/ })).toBeVisible();
  const context = await browser.newContext();
  const other = await context.newPage();
  await other.goto(`/${link.hash}`); // the same link again
  await expect(other.getByRole("heading", { name: "Open this page from Fennec again" })).toBeVisible();
  await expect(other.getByText("This link was used or is too old.")).toBeVisible();
  await axe(other, "link used");
  await other.goto("/"); // no link at all
  await expect(other.getByRole("heading", { name: "Open this page from Fennec again" })).toBeVisible();
  await context.close();
});
