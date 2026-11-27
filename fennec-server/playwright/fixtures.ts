// What the page's tests share: the app's side of the API (scripts/seed.ts), opening the page through a
// one-time link, an accessibility check with axe on every screen, screenshots into
// planning/server/screens/, and a check that nothing secret or spoken reaches the browser's console.
import AxeBuilder from "@axe-core/playwright";
import { test as base, expect, type Page } from "@playwright/test";
import { readFileSync, writeFileSync } from "node:fs";
import { seed, webLink } from "../scripts/seed.ts";

export { expect };
export const API = process.env.FENNEC_URL ?? "http://127.0.0.1:3211";
const keyFile = () => process.env.FENNEC_KEY_FILE ?? "";
export const key = () => readFileSync(keyFile(), "utf8").trim();
export const setKey = (k: string) =>
  writeFileSync(keyFile(), k, { mode: 0o600 });

export async function call(
  method: string,
  path: string,
  body?: unknown,
): Promise<{ status: number; body: Record<string, unknown> }> {
  const r = await fetch(`${API}/api/v1${path}`, {
    method,
    headers: {
      Authorization: `Bearer ${key()}`,
      "Content-Type": "application/json",
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return {
    status: r.status,
    body: (await r.json()) as Record<string, unknown>,
  };
}

/** A new session of `takes` takes, the first `audio` with a recording. Its texts, for the console check. */
export async function newSession(takes: number, audio = takes) {
  const s = await seed({ url: API, key: key(), takes, audio });
  spoken.push(...s.takes.map((t) => t.text));
  return s;
}
const spoken: string[] = [];

/** Waits until the server has deleted every session of the user (one being deleted counts as there). */
export async function noSession(timeout = 120_000) {
  await expect
    .poll(async () => (await call("GET", "/session")).status, {
      timeout,
      intervals: [1000],
    })
    .toBe(404);
}

export const SCREENS = new URL(
  "../../planning/server/screens/",
  import.meta.url,
).pathname;

/** Every screen is checked with axe (WCAG 2.2 A and AA), light and dark. */
export async function axe(page: Page, label: string) {
  for (const colorScheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme });
    const r = await new AxeBuilder({ page })
      .withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "wcag22aa"])
      .analyze();
    expect(
      r.violations.map(
        (v) =>
          `${label} (${colorScheme}): ${v.id}: ${v.nodes
            .map((n) => n.target.join(" "))
            .slice(0, 3)
            .join(" | ")}`,
      ),
      label,
    ).toEqual([]);
  }
  await page.emulateMedia({ colorScheme: "light" });
}

/** The screen as it is now, light and dark, at 1440 × 900 as the wireframes. */
export async function shot(page: Page, name: string) {
  for (const colorScheme of ["light", "dark"] as const) {
    await page.emulateMedia({ colorScheme, reducedMotion: "reduce" });
    await page.waitForTimeout(150);
    await page.screenshot({
      path: `${SCREENS}${name}-${colorScheme}.png`,
      animations: "disabled",
      caret: "initial",
    });
  }
  await page.emulateMedia({
    colorScheme: "light",
    reducedMotion: "no-preference",
  });
}

type Fixtures = {
  open: (path?: string) => Promise<void>;
  consoleLog: string[];
};

export const test = base.extend<Fixtures>({
  consoleLog: [
    async ({ page }, use) => {
      const log: string[] = [];
      page.on("console", (m) => log.push(m.text()));
      page.on("pageerror", (e) => log.push(e.message));
      await use(log);
      const k = key();
      for (const line of log) {
        expect(line, "the console").not.toContain(k);
        expect(line, "the console").not.toMatch(
          /#link=|fl_[A-Za-z0-9_-]{20}|fw_[A-Za-z0-9_-]{20}|fk_[A-Za-z0-9_-]{20}|X-Amz-Signature/,
        );
        for (const text of spoken)
          expect(line, "the console").not.toContain(text.slice(0, 24));
      }
    },
    { auto: true },
  ],
  open: async ({ page }, use) => {
    await use(async (path = "/") => {
      const link = new URL(await webLink(API, key()));
      await page.goto(`${path}${link.hash}`);
      await expect(page.locator("header.top")).toBeVisible();
      await expect(page).not.toHaveURL(/#link=/);
    });
  },
});

export const grid = (page: Page) => page.getByRole("grid", { name: "Takes" });
/** The current row (the grid's active descendant), and the table's rows without its header. */
export const current = (page: Page) => page.locator("[role=row].cur");
export const rows = (page: Page) => page.locator("[role=row]:not(.th)");
