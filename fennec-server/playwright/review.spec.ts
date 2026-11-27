// Review by keyboard only (README, Keys for review, as REVIEW.md amends them), filters and search, the
// narrow layout, takes still arriving, the end of the pile, and axe on each state.
import { ConvexHttpClient } from "convex/browser";
import { api } from "../convex/_generated/api.js";
import { axe, call, current, expect, grid, newSession, rows as bodyRows, test } from "./fixtures";

const left = async () => ((await call("GET", "/session")).body.takes as { left_to_look_at: number }).left_to_look_at;
const status = (page: import("@playwright/test").Page) => page.locator(".gridfoot .last");

test("a pile reviewed by keyboard only: walk, approve, leave out, undo, edit and save, save and approve", async ({ page, open }) => {
  await newSession(60);
  await open();
  await expect(page.getByRole("link", { name: /^Review/ })).toHaveAttribute("aria-current", "page");
  await expect(page.getByRole("button", { name: /^Left to look at/ })).toHaveAttribute("aria-pressed", "true");
  const firstId = (await current(page).getAttribute("id")) ?? "";
  const first = page.locator(`[id="${firstId}"]`);
  await expect(first).toContainText("To check");
  await axe(page, "review");

  // Walk.
  await page.keyboard.press("ArrowDown");
  await expect(current(page)).not.toHaveId(firstId);
  await page.keyboard.press("k");
  await expect(current(page)).toHaveId(firstId);

  // Approve ("Yes, it's right" on To check): the row stays, looked at; the next not looked at gets the focus.
  const before = await left();
  await expect(page.getByRole("button", { name: /Yes, it’s right/ })).toBeVisible();
  await page.keyboard.press("Meta+Enter");
  await expect(status(page)).toContainText("Approved: “");
  await expect(first).toContainText("Looked at");
  await expect(first).toContainText("Approved");
  await expect.poll(left).toBe(before - 1);
  await expect(current(page)).not.toHaveId(firstId);

  // Leave out, then undo it: one step back; the focus returns to that row.
  const secondId = (await current(page).getAttribute("id")) ?? "";
  await page.keyboard.press("Meta+Backspace");
  await expect(status(page)).toContainText("Left out: “");
  await expect(page.locator(`[id="${secondId}"]`)).toContainText("Left out");
  await page.keyboard.press("Meta+z");
  await expect(status(page)).toHaveText(/Undone/);
  await expect(current(page)).toHaveId(secondId);
  await expect(page.locator(`[id="${secondId}"]`)).not.toContainText("Looked at");
  await expect.poll(left).toBe(before - 1);

  // Keys that change data ignore key repeat: holding ⌘↩ answers once.
  await page.keyboard.down("Meta");
  await page.keyboard.down("Enter");
  await page.keyboard.down("Enter"); // a repeat
  await page.keyboard.down("Enter");
  await page.keyboard.up("Enter");
  await page.keyboard.up("Meta");
  await expect.poll(left).toBe(before - 2);
  await page.keyboard.press("Meta+z");
  await expect.poll(left).toBe(before - 1);
  await expect(current(page)).toHaveId(secondId);

  // The text is the editor: Return goes to it; typing goes into it and shows as not saved; ⌘S saves and
  // the focus stays in the text.
  await page.keyboard.press("Enter");
  const editor = page.locator("textarea[data-editor]");
  await expect(editor).toBeFocused();
  await axe(page, "review, editing");
  await page.keyboard.press("End");
  await page.keyboard.type(" Again");
  await expect(page.locator(`[id="${secondId}"]`).getByRole("img", { name: "Not saved" })).toBeVisible();
  await page.keyboard.press("Meta+s");
  await expect(status(page)).toContainText("Saved: “");
  await expect(editor).toBeFocused();
  await expect(current(page)).toHaveId(secondId);
  await expect(page.locator(`[id="${secondId}"]`).getByRole("img", { name: "Edited here" })).toBeVisible();
  await expect(page.locator(`[id="${secondId}"]`)).toContainText("Again");

  // A text typed and not saved stays with its take while another is looked at.
  await page.keyboard.type(" Later");
  await grid(page).focus();
  await page.keyboard.press("ArrowDown");
  await expect(editor).not.toHaveValue(/ Later$/);
  await page.keyboard.press("ArrowUp");
  await expect(editor).toHaveValue(/ Later$/);
  await expect(page.locator(`[id="${secondId}"]`).getByRole("img", { name: "Not saved" })).toBeVisible();

  // Esc reverts what was typed; Esc again goes back to the table.
  await page.keyboard.press("Enter");
  await page.keyboard.press("Escape");
  await expect(editor).not.toHaveValue(/ Later$/);
  await expect(page.locator(`[id="${secondId}"]`).getByRole("img", { name: "Edited here" })).toBeVisible();
  await expect(editor).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(grid(page)).toBeFocused();

  // ⌥2 starts from what the second model heard, without typing into the field; ⌘Z in the field takes it back.
  await page.keyboard.press("Enter");
  const mine = await editor.inputValue();
  await page.keyboard.press("Alt+Digit2");
  const heard = await editor.inputValue();
  expect(heard).not.toBe(mine);
  expect(heard).not.toContain("™");
  await page.keyboard.press("Meta+z");
  await expect(editor).toHaveValue(mine);
  await page.keyboard.press("Alt+Digit2");
  await expect(editor).toHaveValue(heard);
  // An empty text can't be saved.
  await page.keyboard.press("Meta+a");
  await page.keyboard.press("Backspace");
  await expect(page.getByRole("button", { name: /^Save and approve/ })).toBeDisabled();
  await page.keyboard.press("Meta+z");
  await expect(editor).toHaveValue(heard);
  // Save and approve moves on; the focus stays in the text, now the next take's.
  await page.keyboard.press("Meta+Enter");
  await expect(status(page)).toContainText("Saved and approved");
  await expect(page.locator(`[id="${secondId}"]`)).toContainText("Approved");
  await expect(current(page)).not.toHaveId(secondId);
  await expect(editor).toBeFocused();
  await expect.poll(left).toBe(before - 2);
  await grid(page).focus();

  // Many at once: ⇧↓ chooses; the buttons name their scope; one undo step brings all back.
  await page.keyboard.press("Shift+ArrowDown");
  await page.keyboard.press("Shift+ArrowDown");
  await expect(page.getByRole("heading", { name: "3 takes chosen" })).toBeVisible();
  await expect(page.getByRole("button", { name: /^Leave out 3/ })).toBeVisible();
  await expect(page.locator(".tr.sel")).toHaveCount(3);
  await page.keyboard.press("Meta+Backspace");
  await expect(status(page)).toContainText("Left out 3 takes");
  await expect.poll(left).toBe(before - 5);
  await page.keyboard.press("Meta+z");
  await expect.poll(left).toBe(before - 2);

  // Space plays and pauses; S switches to 0.75×, remembered.
  await page.keyboard.press(" ");
  const take = page.locator(".detail");
  await expect(take.getByRole("button", { name: "Pause", exact: true })).toBeVisible();
  await page.keyboard.press(" ");
  await expect(take.getByRole("button", { name: "Play", exact: true })).toBeVisible();
  await page.keyboard.press("s");
  await expect(page.locator("[aria-live=polite]").filter({ hasText: "0.75" })).toHaveCount(1);
  await page.keyboard.press("s");

  // ? shows the keys; Esc closes them and the focus comes back.
  await grid(page).focus();
  await page.keyboard.press("Shift+?");
  await expect(page.getByRole("dialog", { name: "Keys" })).toBeVisible();
  await axe(page, "review, keys");
  await page.keyboard.press("Escape");
  await expect(page.getByRole("dialog")).toHaveCount(0);
  await expect(grid(page)).toBeFocused();
});

test("a disputed word: a click or ⌥↓ shows what the models heard there, and picking one puts it in place", async ({ page, open }) => {
  await newSession(30);
  await open();
  await page.getByRole("button", { name: /^All/ }).click();
  const row = page.getByRole("row").filter({ hasText: "Please book the physio for Thursday at ten." }).first();
  await row.click();
  const mark = page.locator(".mirror .mark").filter({ hasText: "Thursday" });
  await expect(mark).toBeVisible();
  const box = await mark.boundingBox();
  if (!box) throw new Error("no mark");
  await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
  const editor = page.locator("textarea[data-editor]");
  await expect(editor).toBeFocused(); // opened by a click, the focus stays in the text
  await axe(page, "review, a marked word");
  await page.getByRole("button", { name: "Use Tuesday · 4 models" }).click();
  await expect(editor).toHaveValue("Please book the physio for Tuesday at ten.");
  expect(await editor.evaluate((e: HTMLTextAreaElement) => e.value.slice(e.selectionStart, e.selectionEnd))).toBe("Tuesday");
  await page.keyboard.press("Meta+z");
  await expect(editor).toHaveValue("Please book the physio for Thursday at ten.");
  // ⌥↓ goes to a marked word and gives its choices the focus; Esc goes back to the word, selected.
  await page.keyboard.press("Home");
  await page.keyboard.press("Alt+ArrowDown");
  await expect(page.locator(".wordpop button").first()).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(editor).toBeFocused();
  expect(await editor.evaluate((e: HTMLTextAreaElement) => e.value.slice(e.selectionStart, e.selectionEnd))).not.toBe(""); // the first marked word

  // ⌥↓ again, from the choices, goes on to the next marked word ("the" then "garden" in this take).
  await page.getByRole("row").filter({ hasText: "Can you send me the photos from the garden party?" }).first().click();
  await editor.focus();
  await page.keyboard.press("Home");
  const selected = () => editor.evaluate((e: HTMLTextAreaElement) => e.value.slice(e.selectionStart, e.selectionEnd));
  await page.keyboard.press("Alt+ArrowDown");
  await expect(page.locator(".wordpop button").first()).toBeFocused();
  const firstWord = await selected();
  await page.keyboard.press("Alt+ArrowDown");
  await expect.poll(selected).not.toBe(firstWord);
  await expect(page.locator(".wordpop button").first()).toBeFocused();
  await page.keyboard.press("Escape");
  // Each model's reading, behind a disclosure that is remembered, with its words wrong as a count of words.
  await page.getByRole("button", { name: "What each model heard" }).click();
  await expect(page.locator(".heard .w").first()).toHaveText(/^\d+ words?$/);
  await row.click();
  await expect(page.locator(".heard")).toBeVisible();
});

test("filters, sorting and search run on the server; counts are the whole session's", async ({ page, open }) => {
  await newSession(80, 10);
  await open();
  await expect(current(page)).toBeVisible();
  await page.getByRole("button", { name: /^All 80/ }).click();
  await expect(page.getByText(/Row 1 of 80/)).toBeVisible();

  await page.getByRole("button", { name: /^Left out/ }).click();
  const rows = bodyRows(page);
  await expect(rows.first()).toContainText("Left out");
  for (const t of await rows.allTextContents()) expect(t).toContain("Left out");

  await page.getByRole("button", { name: /^All/ }).click();
  await page.getByRole("button", { name: /^Other language/ }).click();
  await expect(page.getByRole("button", { name: /^Other language/ })).toHaveAttribute("aria-pressed", "true");
  for (const t of await rows.allTextContents()) expect(t).toContain("Other language");
  await page.getByRole("button", { name: /^Other language/ }).click();

  await page.getByRole("button", { name: /^Second look/ }).click();
  await expect(rows.first()).toBeVisible();
  for (const t of await rows.allTextContents()) expect(t).toMatch(/Second look|To check/);
  await page.getByRole("button", { name: /^Second look/ }).click();

  // Sort by length, shortest first.
  await page.getByRole("columnheader", { name: "Length" }).getByRole("button").click();
  await expect(page.getByRole("columnheader", { name: "Length" })).toHaveAttribute("aria-sort", "ascending");
  const lengths = (await rows.locator("[role=gridcell].r").allTextContents()).filter((x) => /^\d+:\d\d$/.test(x));
  expect(lengths).toEqual([...lengths].sort());

  // Date and length.
  await page.getByRole("button", { name: "Date and length" }).click();
  await page.getByLabel("Length from, in seconds").fill("6");
  await page.keyboard.press("Escape");
  await expect(page.getByRole("button", { name: "Date and length, filtered" })).toBeVisible();
  for (const l of (await rows.locator("[role=gridcell].r").allTextContents()).filter((x) => /^\d+:\d\d$/.test(x))) expect(Number(l.split(":")[1])).toBeGreaterThanOrEqual(6);
  await axe(page, "review, filtered");
  await page.getByRole("button", { name: "Date and length, filtered" }).click();
  await page.getByRole("button", { name: "Clear" }).click();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("button", { name: "Date and length" })).toBeFocused(); // the popover gives the focus back

  // Search with /; Esc clears it and goes back to the table.
  await grid(page).focus();
  await page.keyboard.press("/");
  await expect(page.getByRole("searchbox", { name: "Search text" })).toBeFocused();
  await page.keyboard.type("physio");
  await expect(page.getByRole("searchbox")).toHaveValue("physio");
  await expect.poll(async () => (await rows.count()) > 0 && (await rows.allTextContents()).every((t) => t.includes("physio"))).toBe(true);
  await page.keyboard.press("ArrowDown"); // no key acts in the field but its own: ↓ goes to the table
  await expect(grid(page)).toBeFocused();
  await page.keyboard.press("/");
  await page.keyboard.press("Escape");
  await expect(page.getByRole("searchbox")).toHaveValue("");
});

test("takes still arriving: review starts at once; a take without its recording says so", async ({ page, open }) => {
  await newSession(40, 5);
  await open();
  await expect(page.getByText("Arriving from Fennec")).toBeVisible();
  await expect(page.getByText("5 of 40")).toBeVisible();
  await page.getByRole("button", { name: /^All/ }).click();
  await page.keyboard.press("End");
  await expect((current(page)).getByRole("img", { name: "Not here yet" })).toBeVisible();
  await expect(page.locator(".detail").getByText("Not here yet")).toBeVisible();
  await grid(page).focus();
  await page.keyboard.press(" ");
  await expect(page.locator(".gridfoot [role=alert]")).toContainText("isn’t here yet");
  await axe(page, "review, arriving");
});

test("the end of the pile offers Undo and a way back to All", async ({ page, open }) => {
  await newSession(12);
  await open();
  await expect(current(page)).toBeVisible();
  const n = Number((await page.getByRole("button", { name: /^Left to look at/ }).textContent())?.replace(/\D/g, ""));
  expect(n).toBeGreaterThan(0);
  for (let i = 0; i < n; i++) {
    await page.keyboard.press("Meta+Enter");
    await expect(bodyRows(page).filter({ hasText: "Looked at" })).toHaveCount(i + 1);
  }
  await expect(page.getByRole("heading", { name: "Nothing left to look at" })).toBeVisible();
  await expect(page.getByRole("link", { name: /^Review/ })).toContainText("0");
  // Every answered row stays where it was.
  await expect(bodyRows(page)).toHaveCount(n);
  await page.getByRole("button", { name: "Show all" }).click();
  await expect(page.getByRole("button", { name: /^All/ })).toHaveAttribute("aria-pressed", "true");
});

test("a narrow window: the take opens over the table and Esc returns to the same row", async ({ page, open }) => {
  await page.setViewportSize({ width: 960, height: 760 });
  await newSession(40);
  await open();
  await expect(page.locator(".detail")).toBeHidden();
  await page.keyboard.press("ArrowDown");
  await page.keyboard.press("ArrowDown");
  const id = (await current(page).getAttribute("id")) ?? "";
  await page.keyboard.press("Enter");
  await expect(page.locator(".detail")).toBeVisible();
  await expect(page.getByRole("button", { name: /^Back to the list/ })).toBeVisible();
  await axe(page, "review, narrow, take");
  await page.keyboard.press("Escape");
  await expect(page.locator(".detail")).toBeHidden();
  await expect(current(page)).toHaveId(id);
  await expect(grid(page)).toBeFocused();
  await axe(page, "review, narrow");
});

test("a refused answer is put back whole; a save from an editor opened before the text changed keeps the draft", async ({ page, open }) => {
  // While `refuse` is set, the server's answer to web:answer is a refusal (as for a dataset being fixed).
  let refuse = false;
  await page.routeWebSocket(/\/sync$/, (ws) => {
    const server = ws.connectToServer();
    ws.onMessage((m) => {
      const msg = typeof m === "string" ? (JSON.parse(m) as { type?: string; udfPath?: string; requestId?: number }) : {};
      if (refuse && msg.type === "Mutation" && msg.udfPath === "web:answer") {
        const errorData = { status: 409, code: "freezing", message: "the takes for training are being fixed; try again in a moment" };
        ws.send(JSON.stringify({ type: "MutationResponse", requestId: msg.requestId, success: false, result: "refused", logLines: [], errorData }));
        return;
      }
      server.send(m);
    });
  });
  await newSession(12);
  await open();
  await expect(current(page)).toBeVisible();
  const id = (await current(page).getAttribute("id")) ?? "";
  const row = page.locator(`[id="${id}"]`);
  const before = (await row.textContent()) ?? "";
  refuse = true;
  await page.keyboard.press("Meta+Enter");
  await expect(page.locator(".gridfoot [role=alert]")).toContainText("being fixed");
  await expect(current(page)).toHaveId(id);
  await expect(row).toHaveText(before);
  await expect(status(page)).toHaveText("");
  refuse = false;

  // The editor opens; meanwhile another tab saves the take: Save is refused, the draft stays, the newer text shows.
  await page.keyboard.press("Enter");
  const editor = page.locator("textarea[data-editor]");
  await expect(editor).toBeFocused();
  const draft = await editor.inputValue();
  await page.keyboard.press("End");
  await page.keyboard.type(" Mine");
  const token = (await page.evaluate(() => sessionStorage.getItem("fennec-sign-in"))) ?? "";
  const convex = new ConvexHttpClient("http://127.0.0.1:3210");
  const takeId = id.replace(/^row-/, "");
  await convex.mutation(api.web.saveText, { token, takeId, text: "Saved in another tab.", from: draft, approve: false });
  await page.keyboard.press("Meta+s");
  await expect(page.locator(".gridfoot [role=alert]")).toContainText("changed while you were editing");
  await expect(editor).toHaveValue(`${draft} Mine`);
  await expect(page.getByRole("group", { name: "Changed while you were editing" })).toContainText("Saved in another tab.");
  await axe(page, "review, changed while editing");
  // Saving again, having seen it, replaces it.
  await editor.focus();
  await page.keyboard.press("Meta+s");
  await expect(status(page)).toContainText("Saved: “");
  await expect(row).toContainText("Mine");
});
