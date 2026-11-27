// The web half of the Mac app's Train scenario (fennec-mac/Scenarios/TrainScenario.swift, run by
// fennec-mac/Scenarios/run.sh train): Playwright opens the session's page with the one-time link the app's hand-off
// made, reviews the synthetic dictations (`Fennec --seed-dictations`), trains, and later checks what the app sent
// back. The two halves take turns through files in the sync folder, which a UI test can read but not write:
// `page-link` (written by the app), then `web-1` and `web-2`; that the app collected everything it sees on the
// server. Screenshots go into the run folder with the time each was taken, in `web-steps.json`, so run.sh can put the
// whole journey in one order. A video of the page goes there too, as `web-video.webm`.
//
//   FENNEC_KEY=fk_… node scripts/scenario-web.ts <sync folder> <run folder>     WEB_URL, FENNEC_URL, FENNEC_TRAINER=real
//
// It prints counts and step names only, never a take's text, a key or a link.
import { chromium, type Page } from "@playwright/test";
import { existsSync, readFileSync, renameSync, statSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const [sync, run] = process.argv.slice(2);
if (!sync || !run) throw new Error("usage: node scripts/scenario-web.ts <sync folder> <run folder>");
const WEB = process.env.WEB_URL ?? "http://127.0.0.1:8770";
const API = process.env.FENNEC_URL ?? "http://127.0.0.1:3211";
const KEY = process.env.FENNEC_KEY ?? "";
const REAL = process.env.FENNEC_TRAINER === "real";
const steps: { name: string; screenshot: string; time: number }[] = [];
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
async function waitFor(file: string, seconds: number, newerThan = 0) {
  for (let end = Date.now() + seconds * 1000; Date.now() < end; await sleep(500)) {
    if (existsSync(join(sync, file)) && statSync(join(sync, file)).mtimeMs > newerThan) return readFileSync(join(sync, file), "utf8").trim();
  }
  throw new Error(`timed out waiting for ${file}`);
}
async function step(page: Page, name: string) {
  const screenshot = `web-${name}.png`;
  const time = Date.now() / 1000;
  await page.screenshot({ path: join(run, screenshot), animations: "disabled", caret: "initial" });
  steps.push({ name: `web-${name}`, screenshot, time });
  writeFileSync(join(run, "web-steps.json"), JSON.stringify(steps, null, 2));
  console.log(`web: ${name}`);
}

// 1. The hand-off: the app's one-time link opens the page signed in. The browser opens only then, so a headed one
// (FENNEC_HEADED=1, to watch the page while the run goes) never covers the app before it.
const link = new URL(await waitFor("page-link", 600));
const browser = await chromium.launch({ headless: process.env.FENNEC_HEADED !== "1" });
const size = { width: 1440, height: 900 };
const context = await browser.newContext({ viewport: size, baseURL: WEB, recordVideo: { dir: run, size } });
const page = await context.newPage();
const detail = page.locator("section.detail[aria-label=Take]");
const button = (name: RegExp) => detail.getByRole("button", { name });
const status = page.locator(".gridfoot .last");
try {
  await page.goto(`/${link.hash}`);
  await page.locator("header.top").waitFor();
  await page.locator("[role=row].cur").waitFor();
  const session = ((await (await fetch(`${API}/api/v1/session`, { headers: { Authorization: `Bearer ${KEY}` } })).json()) as { id: string }).id;
  await step(page, "review");

  /** The take whose text has `words`, among all takes, as the current row. */
  async function take(words: string) {
    await page.getByRole("button", { name: /^All/ }).click();
    const search = page.getByRole("searchbox", { name: "Search text" });
    await search.fill(words);
    const row = page.locator("[role=row]:not(.th)").filter({ hasText: words }).first();
    await row.click();
    await detail.waitFor();
  }
  /** Edit the text: from what the first model heard, or typed; then Save and approve (or only Save). */
  async function fix(words: string, text: string | null, approve = true) {
    await take(words);
    const editor = page.locator("textarea[data-editor]");
    const before = await editor.inputValue();
    if (text === null) {
      const heard = detail.getByRole("button", { name: "What each model heard", exact: true });
      if ((await heard.getAttribute("aria-expanded")) === "false") await heard.click();
      await detail.getByRole("button", { name: /^Start from what/ }).first().click();
    } else await editor.fill(text);
    if ((await editor.inputValue()) === before) throw new Error(`an edit changed nothing`);
    await (approve ? button(/^Save and approve/) : detail.getByRole("button", { name: "Save", exact: true })).click();
    await status.filter({ hasText: /Saved/ }).waitFor();
  }
  async function answer(words: string, name: RegExp) {
    await take(words);
    await button(name).click();
    await status.filter({ hasText: /Approved|Left out/ }).waitFor();
  }

  // 2. Review. To check: a rewrite is right as Fennec has it, one gets what the models heard, one is left out;
  // a recovered recording gets its text typed, the other is left out.
  await answer("renew my passport", /^Yes, it’s right/);
  await fix("photos from the wedding", null);
  await answer("gym membership", /^Leave it out/);
  // The recovered recordings have no text to search for: with the rewrites answered they lead the pile.
  await page.getByRole("searchbox", { name: "Search text" }).fill("");
  await page.getByRole("button", { name: /^Left to look at/ }).click();
  await page.locator("[role=row].cur").click();
  await page.locator("textarea[data-editor]").fill("The battery on my phone is almost empty.");
  await step(page, "typing-a-recovered-recording");
  await button(/^Save and approve/).click();
  await status.filter({ hasText: /Saved/ }).waitFor();
  await button(/^Leave it out/).click();
  await status.filter({ hasText: /Left out/ }).waitFor();
  // Wrong finals the models got right: fixed from what they heard, two of them changed in Fennec meanwhile.
  await fix("description from the pharmacy", null);
  await fix("glue drawer", null);
  await fix("twenty chairs", null, false);
  // Second look: the names are right as written. One take Fennec has is left out here.
  await take("Zorvex");
  await step(page, "second-look");
  await button(/^Approve|^It’s right/).click();
  await answer("Thoravin", /^Approve|^It’s right/);
  await answer("cat refuses", /^Leave out/);
  await page.getByRole("searchbox", { name: "Search text" }).fill("");
  await step(page, "reviewed");

  // 3. Train: Go on Whisper large-v3-turbo, to a finished model.
  await page.getByRole("link", { name: "Train" }).click();
  await page.getByRole("checkbox", { name: "Whisper large-v3-turbo" }).waitFor();
  await step(page, "train");
  await page.getByRole("button", { name: /^Go/ }).click();
  await page.getByText("Training", { exact: true }).waitFor({ timeout: REAL ? 600_000 : 60_000 });
  await step(page, "training");
  await page.getByText(/^Done · /).waitFor({ timeout: REAL ? 1_800_000 : 120_000 });
  await step(page, "trained");
  await page.getByRole("link", { name: "Session" }).click();
  await page.getByLabel("Not in Fennec yet").waitFor();
  await step(page, "session");
  writeFileSync(join(sync, "web-1"), "");

  // 4. Once the app collected everything: the text Fennec kept is the page's now, and nothing is left to collect.
  for (let end = Date.now() + (REAL ? 3_000_000 : 600_000); ; await sleep(1000)) {
    const r = await fetch(`${API}/api/v1/session`, { headers: { Authorization: `Bearer ${KEY}` } });
    const s = (await r.json()) as { id?: string; changes_unconfirmed?: number; models_unconfirmed?: number };
    if (r.ok && s.id === session && s.changes_unconfirmed === 0 && s.models_unconfirmed === 0) break;
    if (Date.now() > end) throw new Error("timed out waiting for the app to collect");
  }
  await page.reload();
  await page.getByRole("link", { name: /^Review/ }).click();
  // Fennec kept its own text for one of the two (⌘1) and took the web's for the other: the page has Fennec's.
  const kept = ["The keys are in the blue drawer, top left.", "We need twelve chairs and two tables for the dinner."];
  await page.getByRole("button", { name: /^All/ }).click();
  await page.getByRole("searchbox", { name: "Search text" }).fill("top left");
  await sleep(1500);
  const which = (await page.locator("[role=row]:not(.th)").filter({ hasText: "top left" }).count()) > 0 ? 0 : 1;
  await take(which === 0 ? "top left" : "two tables");
  await page.locator("[role=row].cur").filter({ hasText: kept[which] }).waitFor();
  await step(page, "fennecs-text-kept");
  await page.getByRole("link", { name: "Session" }).click();
  await step(page, "collected");
  writeFileSync(join(sync, "web-2"), "");

  // 5. Finish in the app: the page shows the deletion, then the session deleted.
  await page.getByRole("heading", { name: /^Deleting this session|^Session deleted/ }).waitFor({ timeout: 300_000 });
  await step(page, "deleting");
} catch (error) {
  await step(page, "failed").catch(() => undefined);
  throw error;
} finally {
  // The video is whole once the context has closed.
  const video = await page.video()?.path();
  await context.close();
  if (video && existsSync(video)) renameSync(video, join(run, "web-video.webm"));
  await browser.close();
}
