// Renders every screen and state of the real page, light and dark, into planning/server/screens/
// (1440 × 900, as the wireframes' renders). For Settings' token states it points the server at a fake
// deployer, so no token ever reaches Modal, and for the states without Modal it removes the
// development trainer from the server's settings for a moment; both are put back.
import { type Browser, type Page } from "@playwright/test";
import { ConvexHttpClient } from "convex/browser";
import { api } from "../convex/_generated/api.js";
import { execFileSync } from "node:child_process";
import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { webLink } from "../scripts/seed.ts";
import { API, call, current, expect, key, newSession, noSession, shot, test } from "./fixtures";

test.describe.configure({ mode: "serial" });
test.setTimeout(900_000);

const env: Record<string, string | undefined> = Object.fromEntries(
  readFileSync(new URL("../.env", import.meta.url), "utf8")
    .split("\n")
    .filter((l) => l.includes("="))
    .map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1)]),
);
const fake = (body: object) =>
  fetch("http://127.0.0.1:8787/v1/_control", { method: "POST", headers: { Authorization: `Bearer ${env.FENNEC_TRAINER_SECRET ?? ""}` }, body: JSON.stringify(body) });

/** Runs the Convex CLI against the running backend, as init.sh does. */
function convex(...args: string[]) {
  const admin = execFileSync("docker", ["compose", "exec", "-T", "backend", "./generate_admin_key.sh"], { encoding: "utf8" }).trim().split("\n").at(-1) ?? "";
  execFileSync("npx", ["convex", ...args], {
    env: { ...process.env, CI: "1", CONVEX_SELF_HOSTED_URL: "http://127.0.0.1:3210", CONVEX_SELF_HOSTED_ADMIN_KEY: admin },
    stdio: "ignore",
  });
}
/** Sets (or with null removes) one of the functions' settings. */
const convexEnv = (name: string, value: string | null) => (value === null ? convex("env", "remove", name) : convex("env", "set", name, value));

async function openIn(browser: Browser, path: string, options: Parameters<Browser["newContext"]>[0]): Promise<Page> {
  const context = await browser.newContext({ baseURL: process.env.WEB_URL ?? "http://127.0.0.1:8770", ...options });
  const page = await context.newPage();
  await page.goto(`${path}${new URL(await webLink(API, key())).hash}`);
  await expect(page.locator("header.top")).toBeVisible();
  return page;
}

test("Settings without Modal, deploying and connected; Train without Modal", async ({ page, open }) => {
  // A fake deployer: its jobs finish at once, as docker/deployer.py's would after a deploy.
  const jobs = new Map<string, string>();
  const server = createServer((req, res) => {
    let body = "";
    req.on("data", (c: Buffer) => (body += c.toString()));
    req.on("end", () => {
      res.setHeader("Content-Type", "application/json");
      if (req.url === "/version") return res.end(JSON.stringify({ version: "0.4.0+abc1234" }));
      if (req.method === "POST" && req.url === "/jobs") {
        const job = String(jobs.size + 1).padStart(32, "0");
        jobs.set(job, (JSON.parse(body) as { action: string }).action);
        res.statusCode = 202;
        return res.end(JSON.stringify({ job }));
      }
      const action = jobs.get(req.url?.split("/")[2] ?? "");
      res.end(JSON.stringify(action === "deploy" ? { state: "done", url: "https://fennec-fake-trainer.invalid", version: "0.4.0+abc1234" } : { state: "done" }));
    });
  });
  await new Promise<void>((r) => server.listen(8788, "127.0.0.1", r));
  try {
    // The token can only be removed once no session has takes on Modal: wait out earlier deletions,
    // with the development trainer still there to delete them.
    await call("DELETE", "/session");
    await noSession(600_000);
    convexEnv("TRAINER_URL", null);
    convexEnv("DEPLOYER_URL", "http://host.docker.internal:8788");
    await newSession(40);
    await open("/settings");
    if (await page.getByRole("button", { name: "Remove…" }).isVisible()) {
      await page.getByRole("button", { name: "Remove…" }).click(); // left by an earlier run
      await page.getByRole("alertdialog").getByRole("button", { name: "Remove", exact: true }).click();
      await expect(page.getByLabel("Token ID")).toBeVisible({ timeout: 60_000 });
    }
    await open("/train");
    await expect(page.getByRole("heading", { name: "Training runs on your Modal account" })).toBeVisible();
    await shot(page, "train-no-modal");
    await page.getByRole("button", { name: "Add a Modal token…" }).click();
    await expect(page.getByLabel("Token ID")).toBeVisible();
    await shot(page, "settings-no-token");
    await page.getByLabel("Token ID").fill("ak-0a1b2c3d4e5f6g7h");
    await page.getByLabel("Token secret").fill("as-9z8y7x6w5v4u3t2s");
    await page.getByLabel("Token secret").press("Enter");
    await expect(page.getByText("Deploying the training code…")).toBeVisible();
    await shot(page, "settings-deploying");
    await expect(page.getByText(/Connected · training code 0\.4\.0 deployed/)).toBeVisible({ timeout: 60_000 });
    // The budget card shows until Not now; bring it back if an earlier test dismissed it.
    const token = (await page.evaluate(() => sessionStorage.getItem("fennec-sign-in"))) ?? "";
    await new ConvexHttpClient("http://127.0.0.1:3210").mutation(api.settings.setPrefs, { token, budgetNoticeDismissed: false });
    await expect(page.getByText("Set a budget in Modal too")).toBeVisible();
    await shot(page, "settings-connected");
    await page.getByRole("button", { name: "Remove…" }).click();
    await shot(page, "settings-remove");
    await page.getByRole("alertdialog").getByRole("button", { name: "Remove", exact: true }).click();
    await expect(page.getByLabel("Token ID")).toBeVisible({ timeout: 60_000 });
  } finally {
    convexEnv("DEPLOYER_URL", "http://deployer:8000");
    convexEnv("TRAINER_URL", env.FENNEC_TRAINER_URL ?? null);
    server.close();
  }
});

test("Review: the pile, answers, a take's marks, editing, keys, filters, search, narrow and 200% zoom", async ({ page, open, browser }) => {
  await newSession(300);
  await open();
  await expect(current(page)).toBeVisible();
  await shot(page, "review-to-check");
  await page.keyboard.press("Meta+Enter");
  await page.keyboard.press("Meta+Enter");
  await page.keyboard.press("Meta+Backspace");
  await expect(page.locator(".gridfoot .last")).toContainText("Left out");
  await shot(page, "review-answered");

  await page.keyboard.press("End"); // the pile's last: a Second look take, its disputed words marked
  await expect(page.locator(".mirror .mark").first()).toBeVisible();
  await shot(page, "review-take");
  await page.keyboard.press("Enter"); // to the text
  await page.keyboard.press("Alt+ArrowDown"); // the first marked word, with what the models heard
  await expect(page.locator(".wordpop")).toBeVisible();
  await shot(page, "review-word");
  await page.keyboard.press("Escape");
  await page.keyboard.press("Alt+Digit1");
  await page.keyboard.press(" "); // ⌥Space would play; a plain space types
  await page.keyboard.press("Backspace");
  await shot(page, "review-edit");
  await page.keyboard.press("Escape"); // what was typed goes
  await page.keyboard.press("Escape"); // back to the table
  await page.keyboard.press("Shift+ArrowDown");
  await page.keyboard.press("Shift+ArrowDown");
  await page.keyboard.press("Shift+ArrowDown");
  await shot(page, "review-chosen");
  await page.keyboard.press("Escape");
  await page.keyboard.press("Shift+?");
  await shot(page, "review-keys");
  await page.keyboard.press("Escape");

  await page.getByRole("button", { name: /^Left out/ }).click();
  await page.getByRole("button", { name: /^Other language/ }).click();
  await page.getByRole("columnheader", { name: "Date" }).getByRole("button").click();
  await expect(current(page)).toContainText("Other language");
  await page.locator(".detail .flag").getByRole("button", { name: "About Other language" }).hover();
  await expect(page.locator(".popover")).toBeVisible();
  await shot(page, "review-filtered");
  await page.mouse.move(0, 0);
  await page.getByRole("button", { name: /^Other language/ }).click();
  await page.getByRole("button", { name: /^All/ }).click();
  await page.getByRole("button", { name: "Date and length" }).click();
  await page.getByLabel("Length from, in seconds").fill("6");
  await shot(page, "review-date-and-length");
  await page.getByRole("button", { name: "Clear" }).click();
  await page.keyboard.press("Escape");
  await page.getByRole("searchbox").fill("physio");
  await expect(page.locator("[role=row]:not(.th)").first()).toContainText("physio");
  await shot(page, "review-search");
  await page.getByRole("searchbox").fill("");
  await expect(page.getByText(/^Row \d+ of 300$/)).toBeVisible();

  await page.setViewportSize({ width: 1000, height: 760 });
  await shot(page, "review-narrow");
  await page.locator("[role=grid]").focus();
  await page.keyboard.press("Enter");
  await expect(page.locator(".detail")).toBeVisible();
  await shot(page, "review-narrow-take");
  await page.keyboard.press("Escape");
  await page.setViewportSize({ width: 1440, height: 900 });

  // 200% zoom on a 1440 × 900 window: 720 × 450 CSS pixels.
  const zoomed = await openIn(browser, "/", { viewport: { width: 720, height: 450 }, deviceScaleFactor: 2 });
  await expect(current(zoomed)).toBeVisible();
  await shot(zoomed, "review-zoom-200");
  await zoomed.goto("/settings");
  await expect(zoomed.getByRole("heading", { name: "Settings" })).toBeVisible();
  await shot(zoomed, "settings-zoom-200");
  await zoomed.context().close();
});

test("Review: arriving, and the end of the pile", async ({ page, open }) => {
  await newSession(200, 60);
  await open();
  await page.getByRole("button", { name: /^All/ }).click();
  await page.keyboard.press("End");
  await expect(page.getByText(/^Row 200 of 200$/)).toBeVisible();
  await page.keyboard.press("PageUp");
  await shot(page, "review-arriving");

  await newSession(25);
  await page.reload();
  await expect(current(page)).toBeVisible();
  const n = Number((await page.getByRole("button", { name: /^Left to look at/ }).textContent())?.replace(/\D/g, ""));
  for (let i = 0; i < n; i++) await page.keyboard.press(i % 4 === 3 ? "Meta+Backspace" : "Meta+Enter");
  await expect(page.getByRole("heading", { name: "Nothing left to look at" })).toBeVisible();
  await shot(page, "review-end");
});

test("Train: choose, over the limit, running, cancel, results and try again; Session: open, Finish, finished, Delete now, deleting", async ({ page, open }) => {
  await newSession(300);
  await open("/settings");
  await shot(page, "settings");
  await page.getByLabel("Monthly limit").fill("10");
  await page.getByLabel("Monthly limit").press("Enter");
  await page.getByRole("link", { name: "Train" }).click();
  await page.getByRole("checkbox", { name: "Voxtral Mini 3B" }).click();
  await expect(page.getByText("This would pass your monthly limit of $10.")).toBeVisible();
  await shot(page, "train-over-limit");
  await page.getByRole("button", { name: "Change the limit…" }).click();
  await page.getByLabel("Monthly limit").fill("100");
  await page.getByLabel("Monthly limit").press("Enter");
  await page.getByRole("link", { name: "Train" }).click();
  await page.getByRole("checkbox", { name: "Voxtral Mini 3B" }).click();
  await shot(page, "train-choose");

  await fake({ stepMs: 400, steps: 24, outcome: "succeeded" });
  await page.getByRole("checkbox", { name: "Whisper large-v3", exact: true }).click();
  await page.getByRole("button", { name: /^Go/ }).click();
  await expect(page.getByText(/^Step$/)).toBeVisible({ timeout: 60_000 });
  await expect(page.getByText(/^\d+ of 24/)).toBeVisible();
  await page.waitForTimeout(2500);
  await shot(page, "train-running");
  await page.getByRole("button", { name: "Cancel…" }).click();
  await shot(page, "train-cancel");
  await page.keyboard.press("Escape");
  // The first run succeeds, the second fails, the third succeeds.
  await expect(page.getByText(/^Done · /)).toBeVisible({ timeout: 120_000 });
  await fake({ outcome: "failed" });
  await expect(page.getByText(/^Failed · /)).toBeVisible({ timeout: 120_000 });
  await fake({ outcome: "succeeded" });
  await expect(page.getByText(/^Done · /)).toHaveCount(2, { timeout: 120_000 });
  const models = (await call("GET", "/session/models")).body.models as { id: string; base: string }[];
  const turbo = models.find((m) => m.base === "whisper-large-v3-turbo");
  if (turbo) await call("POST", `/session/models/${turbo.id}/confirm`);
  await expect(page.getByText("In Fennec", { exact: true })).toBeVisible();
  await shot(page, "train-results");
  await page.getByRole("button", { name: "Try again" }).click();
  await shot(page, "train-try-again");
  await page.keyboard.press("Escape");

  await page.getByRole("link", { name: /^Review/ }).click();
  await expect(current(page)).toBeVisible();
  await page.keyboard.press("Meta+Enter");
  await page.keyboard.press("Meta+Backspace");
  await page.getByRole("link", { name: "Session" }).click();
  await expect(page.getByText(/changes? made here/)).toBeVisible();
  await shot(page, "session-open");
  await page.getByRole("button", { name: "Finish…" }).click();
  await shot(page, "session-finish");
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Delete now…" }).click();
  await shot(page, "session-delete");
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Finish…" }).click();
  await page.getByRole("alertdialog").getByRole("button", { name: "Finish", exact: true }).click();
  await expect(page.getByText("Waiting for Fennec to collect")).toBeVisible();
  await shot(page, "session-finished");
  await page.getByRole("link", { name: /^Review/ }).click();
  await expect(page.getByText("Finished: waiting for Fennec to collect")).toBeVisible();
  await shot(page, "review-finished");

  // Delete now while Modal can't be reached: each part as it goes, and "trying again".
  await fake({ down: true });
  try {
    await page.getByRole("link", { name: "Session" }).click();
    await page.getByRole("button", { name: "Delete now…" }).click();
    await page.getByRole("alertdialog").getByRole("button", { name: "Delete", exact: true }).click();
    await expect(page.getByText("Everything on Modal · trying again")).toBeVisible({ timeout: 120_000 });
    await shot(page, "session-deleting");
  } finally {
    await fake({ down: false, stepMs: 250 });
  }
});

test("Session deleted, What deleting means, and a used link", async ({ page, open, browser }) => {
  await newSession(10, 0);
  await open("/session");
  await page.getByRole("button", { name: "Delete now…" }).click();
  await page.getByRole("alertdialog").getByRole("button", { name: "Delete", exact: true }).click();
  await expect(page.getByRole("heading", { name: "Session deleted" })).toBeVisible({ timeout: 120_000 });
  await shot(page, "session-deleted");
  await page.getByRole("link", { name: "What deleting means" }).click();
  await shot(page, "what-deleting-means");
  const context = await browser.newContext({ baseURL: process.env.WEB_URL ?? "http://127.0.0.1:8770", viewport: { width: 1440, height: 900 } });
  const other = await context.newPage();
  await other.goto("/#link=fl_this_link_was_used_or_is_too_old_0000");
  await expect(other.getByRole("heading", { name: "Open this page from Fennec again" })).toBeVisible();
  await shot(other, "link-expired");
  await context.close();
});

test("Update Fennec server", async ({ page, open }) => {
  // This development server, as if it were 0.0.9 with 0.1.0 out; then dev again, with no answer kept.
  try {
    convexEnv("SERVER_VERSION", "0.0.9");
    convex("run", "updates:save", JSON.stringify({ newest: "0.1.0" }));
    await open("/");
    await expect(page.getByRole("heading", { name: "Update Fennec server" })).toBeVisible();
    await shot(page, "update-needed");
  } finally {
    convexEnv("SERVER_VERSION", "dev");
    convex("run", "updates:save", JSON.stringify({ newest: null }));
  }
});
