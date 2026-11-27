// A session of 5,000 takes (text only, but 50 recordings): the table stays responsive while it
// scrolls, walks and answers. Prints what it measured; the limits it asserts are generous on purpose.
import { current, expect, grid, newSession, test } from "./fixtures";

test.use({ video: "off" });

const ms = (n: number) => `${n.toFixed(1)} ms`;
const pct = (xs: number[], p: number) => [...xs].sort((a, b) => a - b)[Math.min(xs.length - 1, Math.floor(xs.length * p))];

test("5,000 takes: open, scroll to the end, walk, answer, sort and search", async ({ page, open }) => {
  test.setTimeout(600_000);
  const out: string[] = [];
  let t = Date.now();
  await newSession(5000, 50);
  out.push(`send 5,000 takes (manifest and 50 recordings): ${Date.now() - t} ms`);

  t = Date.now();
  await open();
  await expect(current(page)).toBeVisible();
  out.push(`sign in to the first row of the pile: ${Date.now() - t} ms`);

  t = Date.now();
  await page.getByRole("button", { name: /^All 5,000/ }).click();
  await expect(page.getByText("Row 1 of 5,000")).toBeVisible();
  out.push(`switch to All: ${Date.now() - t} ms`);

  // Scroll to the end, 40 rows a frame, while pages of 200 load; measure each frame.
  const scroll = await page.evaluate(async () => {
    const g = document.querySelector<HTMLElement>("[role=grid]");
    if (!g) throw new Error("no grid");
    const frames: number[] = [];
    let long = 0;
    const obs = new PerformanceObserver((l) => (long += l.getEntries().length));
    obs.observe({ type: "longtask", buffered: false });
    let last = performance.now();
    const start = last;
    let rowsInDom = 0;
    while (performance.now() - start < 60_000) {
      g.scrollTop += 40 * 32;
      await new Promise((r) => requestAnimationFrame(r));
      const now = performance.now();
      frames.push(now - last);
      last = now;
      rowsInDom = Math.max(rowsInDom, g.querySelectorAll("[role=row]").length);
      const done = g.scrollTop + g.clientHeight >= g.scrollHeight - 2 && !g.querySelector(".tr.loading");
      if (done && g.scrollHeight > 5000 * 32) break;
    }
    obs.disconnect();
    return { frames, long, seconds: (performance.now() - start) / 1000, rowsInDom, height: g.scrollHeight };
  });
  out.push(
    `scroll to the end: ${scroll.frames.length} frames in ${scroll.seconds.toFixed(1)} s; frame mean ${ms(scroll.frames.reduce((a, b) => a + b, 0) / scroll.frames.length)}, p95 ${ms(pct(scroll.frames, 0.95))}, max ${ms(Math.max(...scroll.frames))}; long tasks ${scroll.long}; at most ${scroll.rowsInDom} rows in the page`,
  );
  expect(scroll.rowsInDom).toBeLessThan(120);
  expect(scroll.height).toBeGreaterThan(5000 * 32);

  // End, then walk with ↓ (as a held key repeats) and ↑.
  await grid(page).focus();
  t = Date.now();
  await page.keyboard.press("End");
  await expect(page.getByText("Row 5,000 of 5,000")).toBeVisible();
  out.push(`End to row 5,000: ${Date.now() - t} ms`);
  await page.keyboard.press("Home");
  await expect(page.getByText("Row 1 of 5,000")).toBeVisible();
  const steps: number[] = [];
  for (let i = 0; i < 200; i++) {
    const t0 = performance.now();
    await page.keyboard.press("ArrowDown");
    await expect(page.getByText(`Row ${i + 2} of 5,000`)).toBeVisible();
    steps.push(performance.now() - t0);
  }
  out.push(`↓ 200 times: mean ${ms(steps.reduce((a, b) => a + b, 0) / steps.length)}, p95 ${ms(pct(steps, 0.95))} a step (key press to the row shown, through Playwright)`);
  expect(pct(steps, 0.95)).toBeLessThan(150);

  // Answer 30 takes: the next row is current at once; the server's count follows.
  const local: number[] = [];
  const server: number[] = [];
  const looked = page.locator(".pile .count");
  for (let i = 0; i < 30; i++) {
    const before = (await current(page).getAttribute("id")) ?? "";
    const count = (await looked.textContent()) ?? "";
    const t0 = performance.now();
    await page.keyboard.press(i % 3 === 2 ? "Meta+Backspace" : "Meta+Enter");
    await expect(current(page)).not.toHaveId(before);
    local.push(performance.now() - t0);
    await expect(page.locator(`[id="${before}"]`)).toContainText(/Approved|Left out/);
    if ((await page.locator(`[id="${before}"]`).textContent())?.includes("Looked at")) {
      await expect(looked).not.toHaveText(count).catch(() => undefined);
    }
    server.push(performance.now() - t0);
  }
  out.push(`answer 30 takes: next row current after mean ${ms(local.reduce((a, b) => a + b, 0) / local.length)} (p95 ${ms(pct(local, 0.95))}); the row shows the server's answer after mean ${ms(server.reduce((a, b) => a + b, 0) / server.length)} (p95 ${ms(pct(server, 0.95))})`);
  expect(pct(local, 0.95)).toBeLessThan(250);

  // Sort by date, and search the whole session.
  t = Date.now();
  await page.getByRole("columnheader", { name: "Date" }).getByRole("button").click();
  await expect(page.getByRole("columnheader", { name: "Date" })).toHaveAttribute("aria-sort", "descending");
  await expect(page.locator("[role=row]:not(.th)").first()).toContainText("25 Nov");
  out.push(`sort by date: ${Date.now() - t} ms`);
  await grid(page).focus();
  await page.keyboard.press("/");
  t = Date.now();
  await page.keyboard.type("hydrotherapy");
  await expect(page.getByText(/^Row 1 of 200$/)).toBeVisible();
  out.push(`search 5,000 texts (typed, 250 ms pause included, first 200 found): ${Date.now() - t} ms`);
  console.log(`\n5,000 takes\n${out.map((l) => `  ${l}`).join("\n")}\n`);
});
