import type { FunctionArgs } from "convex/server";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "../convex/_generated/api";
import { arrivedSession, manifest, save, setup, type T, user, wav } from "./helpers";

beforeEach(() => {
  vi.useFakeTimers();
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

type Take = Record<string, unknown>;
/** A manifest take: approved unless `to_check` is given, heard by the models as `heard` says. */
async function take(i: number, text: string, heard: string[], over: Take = {}) {
  const a = await wav(i + 1);
  return {
    id: `t${i}`,
    created_at: new Date(Date.UTC(2026, 10, 1 + i, 10)).toISOString().replace(".000", ""),
    duration_seconds: 1 + i,
    text,
    text_version: `v${i}`,
    state: over.to_check ? "to_review" : "approved",
    to_check: null,
    reviewed: false,
    transcriptions: heard.map((h, k) => ({ model: `model-${k}`, text: h })),
    audio: { bytes: a.bytes.byteLength, sha256: a.sha256 },
    ...over,
  };
}

/** A session of six takes, each a case the page handles. */
async function sample(t: T) {
  const a = await user(t, "a");
  const takes = [
    await take(0, "Please book the physio for Thursday at ten.", ["Please book the physio for Tuesday at ten.", "Please book the fizzy oh for Tuesday at ten."]), // second look: 2+ words
    await take(1, "Thanks, that works for me.", ["Thanks, that works for me.", "thanks that works for me"]), // nothing
    await take(2, "Утре ще се обадя на лекаря.", ["Utre shte se obadya", "Утре ще се обадя на лекаря"]), // other language
    await take(3, "Book a taxi for Friday", ["Book a taxi for fry day"], { to_check: "rewrote" }), // To check
    await take(4, "Order the thickened water", ["Order the thick and water", "Order the thickened daughter"], { reviewed: true }), // reviewed before: no flag
    await take(5, "Sorry, that was the television", ["Sorry that was the television"]),
  ];
  const r = await a.call("POST", "/session", { format: 1, language: "en", takes });
  expect(r.status).toBe(201);
  const all = (await t.query(api.web.takes, { token: a.token, filter: "all", sort: "date", order: "asc", paginationOpts: { numItems: 50, cursor: null } })).page;
  const id = (appId: string) => all.find((x) => x.appId === appId)?.id ?? "";
  const list = async (f: Omit<Partial<FunctionArgs<typeof api.web.takes>>, "token" | "paginationOpts"> = {}) =>
    (await t.query(api.web.takes, { token: a.token, paginationOpts: { numItems: 50, cursor: null }, ...f })).page.map((x) => x.appId);
  const session = async () => {
    const s = await t.query(api.web.session, { token: a.token });
    if (!s) throw new Error("no session");
    return s;
  };
  return { a, id, list, session, all };
}

test("flags at arrival: second look, other language (left out), To check; none for a take reviewed before", async () => {
  const { t } = setup();
  const { all, session } = await sample(t);
  const by = Object.fromEntries(all.map((x) => [x.appId, x]));
  expect(by.t0).toMatchObject({ secondLook: true, otherLanguage: false, state: "approved", inPile: true });
  expect(by.t1).toMatchObject({ secondLook: false, otherLanguage: false, inPile: false });
  expect(by.t2).toMatchObject({ secondLook: false, otherLanguage: true, state: "left_out", inPile: false });
  expect(by.t3).toMatchObject({ toCheck: "rewrote", state: "to_review", inPile: true });
  expect(by.t4).toMatchObject({ secondLook: false, reviewedBefore: true, inPile: false });
  const s = await session();
  expect(s.counts).toEqual({ all: 6, left: 2, toReview: 1, approved: 4, leftOut: 1, secondLook: 1, otherLanguage: 1 });
  expect(s.lookedAt).toEqual({ done: 0, of: 2 });
});

test("a language take left out by the server is not sent to the app until the user answers it", async () => {
  const { t } = setup();
  const { a, id } = await sample(t);
  expect(((await a.call("GET", "/session/changes")).body.changes as unknown[]).length).toBe(0);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t2")], answer: "leave_out" });
  const changes = (await a.call("GET", "/session/changes")).body.changes as { take_id: string; kind: string; use?: string }[];
  expect(changes.map((c) => [c.take_id, c.kind, c.use])).toEqual([["t2", "use", "left_out"]]);
});

test("the default view is the pile, To check first then Second look; filters by state, flag, date and length", async () => {
  const { t } = setup();
  const { list } = await sample(t);
  expect(await list()).toEqual(["t3", "t0"]);
  expect(await list({ filter: "all" })).toEqual(["t3", "t0", "t5", "t4", "t2", "t1"]); // the rest newest first
  expect(await list({ filter: "approved", sort: "date", order: "asc" })).toEqual(["t0", "t1", "t4", "t5"]);
  expect(await list({ filter: "left_out" })).toEqual(["t2"]);
  expect(await list({ filter: "all", otherLanguage: true })).toEqual(["t2"]);
  expect(await list({ filter: "all", secondLook: true })).toEqual(["t0"]);
  const day = (d: number) => Date.UTC(2026, 10, d, 0);
  expect(await list({ filter: "all", sort: "date", order: "asc", from: day(2), to: day(4) })).toEqual(["t1", "t2"]);
  expect(await list({ filter: "all", from: day(2), to: day(4) })).toEqual(["t2", "t1"]);
  expect(await list({ filter: "all", sort: "length", minSeconds: 3, maxSeconds: 5 })).toEqual(["t2", "t3", "t4"]);
  expect(await list({ filter: "all", sort: "length", order: "desc", maxSeconds: 2 })).toEqual(["t1", "t0"]);
  expect(await list({ filter: "all", sort: "state", order: "asc" })).toEqual(["t0", "t1", "t4", "t5", "t2", "t3"]);
});

test("search finds text, case folded, within the filters", async () => {
  const { t } = setup();
  const { a } = await sample(t);
  const found = async (text: string, f = {}) => {
    const { ids } = await t.action(api.web.search, { token: a.token, text, filter: "all", ...f });
    return (await t.query(api.web.rows, { token: a.token, ids })).map((x) => x.appId);
  };
  expect(await found("THAT")).toEqual(["t5", "t1"]);
  expect(await found("that", { filter: "left_out" })).toEqual([]);
  expect(await found("лекаря")).toEqual(["t2"]);
  expect(await found("   ")).toEqual([]);
});

test("search reads a large session a page at a time and stops at 200", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  // Just over one page of 1,000, with more than 200 takes that hold "text 1".
  await a.call("POST", "/session", await manifest(1100));
  const r = await t.action(api.web.search, { token: a.token, text: "TEXT 1", filter: "all" });
  expect(r.ids).toHaveLength(200);
  expect(r.more).toBe(true);
  // The first take and the last are on different pages: both are found.
  for (const i of [0, 1099]) {
    const few = await t.action(api.web.search, { token: a.token, text: `text ${i}`, filter: "all" });
    expect(few).toMatchObject({ more: false });
    expect((await t.query(api.web.rows, { token: a.token, ids: few.ids })).map((x) => x.appId)).toEqual([`take-${i}`]);
  }
}, 30_000); // half a second at a desk, several times that on a busy CI runner

test("one take: what each model heard with words wrong, and the disputed words to mark", async () => {
  const { t } = setup();
  const { a, id } = await sample(t);
  const d = await t.query(api.web.take, { token: a.token, takeId: id("t0") });
  expect(d.models.map((m) => [m.model, m.wordsWrong])).toEqual([
    ["model-0", 1],
    ["model-1", 3],
  ]);
  const text = "Please book the physio for Thursday at ten.";
  expect(d.disputed.map((x) => [text.slice(x.start, x.end), x.heard])).toEqual([
    ["physio", [{ text: "fizzy oh", models: 1 }]],
    ["Thursday", [{ text: "Tuesday", models: 2 }]],
  ]);
  const bg = await t.query(api.web.take, { token: a.token, takeId: id("t2") });
  expect(bg.disputed).toEqual([]); // marks would cover every word
  expect(bg.models.every((m) => m.wordsWrong === null)).toBe(true);
});

test("answers: one or many, each one undo step; looked at moves the pile and the bar", async () => {
  const { t } = setup();
  const { a, id, list, session } = await sample(t);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t0")], answer: "approve" }); // "It's right" on an approved take
  expect((await session()).lookedAt).toEqual({ done: 1, of: 2 });
  expect(await list()).toEqual(["t3"]);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t3"), id("t1"), id("t5")], answer: "leave_out" });
  expect((await session()).counts).toMatchObject({ left: 0, approved: 2, leftOut: 4, toReview: 0 });
  // Undo goes back one step at a time; the three-row answer is one step.
  expect((await t.mutation(api.web.undo, { token: a.token }))?.length).toBe(3);
  expect((await session()).counts).toMatchObject({ left: 1, approved: 4, leftOut: 1, toReview: 1 });
  expect(await t.mutation(api.web.undo, { token: a.token })).toEqual([id("t0")]);
  expect((await session()).lookedAt).toEqual({ done: 0, of: 2 });
  expect(await t.mutation(api.web.undo, { token: a.token })).toBeNull();
  // Nothing is left for the app: every change was undone.
  expect(((await a.call("GET", "/session/changes")).body.changes as unknown[]).length).toBe(0);
  await expect(t.mutation(api.web.answer, { token: a.token, takeIds: [], answer: "approve" })).rejects.toThrow(/1 to 500/);
});

test("Save and Save and approve; edited here; back to to review un-looks", async () => {
  const { t } = setup();
  const { a, id, session } = await sample(t);
  await save(t, a.token, id("t3"), "Book a taxi for Friday at two");
  let d = await t.query(api.web.take, { token: a.token, takeId: id("t3") });
  expect(d).toMatchObject({ editedHere: true, lookedAt: true, state: "to_review" });
  await save(t, a.token, id("t3"), "Book a taxi for Friday at 2", true);
  d = await t.query(api.web.take, { token: a.token, takeId: id("t3") });
  expect(d).toMatchObject({ state: "approved", lookedAt: true, text: "Book a taxi for Friday at 2" });
  const kinds = ((await a.call("GET", "/session/changes")).body.changes as { kind: string }[]).map((c) => c.kind).sort();
  expect(kinds).toEqual(["reviewed", "text", "use"]);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t3")], answer: "to_review" });
  expect((await session()).counts.left).toBe(2);
  await t.mutation(api.web.undo, { token: a.token });
  expect((await t.query(api.web.take, { token: a.token, takeId: id("t3") })).state).toBe("approved");
});

test("the page's place is kept with the session", async () => {
  const { t } = setup();
  const { a, id, session } = await sample(t);
  await t.mutation(api.web.setView, { token: a.token, view: { takeId: id("t1"), sort: "date", filter: "all", secondLook: false } });
  expect((await session()).view).toEqual({ takeId: id("t1"), sort: "date", filter: "all", secondLook: false });
});

test("after Finish the page is read-only; Reopen undoes it; Session lists what is not in Fennec yet", async () => {
  const { t } = setup();
  const { a, id, session } = await sample(t);
  await save(t, a.token, id("t1"), "Thanks, that works.");
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t3")], answer: "approve" });
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t5")], answer: "leave_out" });
  const c = await t.query(api.web.collect, { token: a.token });
  expect(c?.changes).toMatchObject({ takes: 3, text: 1, leftOut: 1, approved: 1, inFennec: 0 });
  await t.mutation(api.web.finish, { token: a.token, dropModels: [] });
  expect((await session()).state).toBe("finished");
  await expect(t.mutation(api.web.answer, { token: a.token, takeIds: [id("t0")], answer: "approve" })).rejects.toThrow(/finished/);
  await expect(t.mutation(api.web.undo, { token: a.token })).rejects.toThrow(/finished/);
  await t.mutation(api.web.reopen, { token: a.token });
  expect((await session()).state).toBe("open");
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("t0")], answer: "approve" });
});

test("a session of 3,000 takes pages in table order without reading every take", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  const m = await manifest(3000, { transcriptions: [{ model: "m", text: "a different thing was heard" }] });
  expect((await a.call("POST", "/session", m)).status).toBe(201);
  let cursor: string | null = null;
  const seen: string[] = [];
  const started = performance.now();
  for (let i = 0; i < 3; i++) {
    const page: { page: { appId: string }[]; continueCursor: string } = await t.query(api.web.takes, { token: a.token, filter: "all", paginationOpts: { numItems: 100, cursor } });
    seen.push(...page.page.map((x) => x.appId));
    cursor = page.continueCursor;
  }
  expect(seen).toHaveLength(300);
  expect(new Set(seen).size).toBe(300);
  expect(performance.now() - started).toBeLessThan(5000);
  expect((await t.query(api.web.session, { token: a.token }))?.counts.secondLook).toBe(3000); // every take differs by 5 words
}, 30_000); // 3,000 takes take a few seconds on a slow runner

test("Go waits until every take has arrived; the overview says how many and how many are not looked at", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  await a.call("POST", "/session", await manifest(3));
  let o = await t.query(api.training.overview, { token: a.token });
  expect(o).toMatchObject({ notArrived: 3, blocked: { code: "not_arrived" } });
  await a.call("DELETE", "/session");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  await arrivedSession(t, a, objects, 3);
  o = await t.query(api.training.overview, { token: a.token });
  expect(o).toMatchObject({ notArrived: 0, notLookedAt: 1, blocked: null });
});
