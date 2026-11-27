import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { DAY_MS, EXPIRY_MS } from "../convex/lib";
import { arrivedSession, manifest, save, setup, type T, user, wav } from "./helpers";

beforeEach(() => {
  vi.useFakeTimers();
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

const count = (t: T) =>
  t.run(async (ctx) => ({
    sessions: (await ctx.db.query("sessions").collect()).length,
    takes: (await ctx.db.query("takes").collect()).length,
    changes: (await ctx.db.query("changes").collect()).length,
    runs: (await ctx.db.query("runs").collect()).length,
    models: (await ctx.db.query("models").collect()).length,
    heard: (await ctx.db.query("heard").collect()).length,
    undo: (await ctx.db.query("undo").collect()).length,
  }));
const none = { sessions: 0, takes: 0, changes: 0, runs: 0, models: 0, heard: 0, undo: 0 };
const go = (t: T, token: string) => t.mutation(api.training.go, { token, bases: ["whisper-large-v3"] });
const list = async (t: T, token: string) =>
  (await t.query(api.web.takes, { token, filter: "all", sort: "date", order: "asc", paginationOpts: { numItems: 50, cursor: null } })).page;

test("Delete now stops writes at once, then deletes the audio, the trainer's copy and the records", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects);
  await go(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const takes = await list(t, a.token);
  await save(t, a.token, takes[1].id, "private words");
  expect((await count(t)).models).toBe(1);

  expect((await a.call("DELETE", "/session")).body).toEqual({ format: 1, state: "deleting" });
  expect((await a.call("GET", "/session")).body.state).toBe("deleting");
  expect((await a.call("POST", "/session/takes/take-1/upload")).body.error?.code).toBe("deleting");
  await expect(save(t, a.token, takes[1].id, "more")).rejects.toThrow(/deleting/);

  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect([...objects.keys()]).toEqual([]);
  expect([...trainer.deleted]).toEqual([sid]);
  expect(trainer.datasets.has(sid) || trainer.takes.has(sid)).toBe(false);
  expect(await count(t)).toEqual(none);
  expect((await a.call("GET", "/session")).status).toBe(404);
  // Spend outlives the session, without any text.
  expect(await t.run((ctx) => ctx.db.query("spend").collect())).toHaveLength(1);
  expect((await a.call("DELETE", "/session")).status).toBe(404);
});

test("deletion retries until the trainer confirms; records stay until then", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects);
  await go(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  trainer.knobs.down = true;
  await a.call("DELETE", "/session");
  vi.runOnlyPendingTimers();
  await t.finishInProgressScheduledFunctions();
  vi.runOnlyPendingTimers();
  await t.finishInProgressScheduledFunctions();
  const s = await t.run((ctx) => ctx.db.query("sessions").first());
  expect(s?.state).toBe("deleting");
  expect(s?.deleteAttempts).toBe(2);
  expect([...objects.keys()]).toEqual([]); // the audio went first
  trainer.knobs.down = false;
  trainer.knobs.slowDelete = true; // the trainer first answers 503 not_deleted_yet
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect([...trainer.deleted]).toEqual([sid]);
  expect(trainer.datasets.has(sid)).toBe(false);
  expect(await count(t)).toEqual(none);
});

test("a session idle for three days expires, collected or not; activity moves the deadline", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  const expires = Date.parse((await a.call("GET", "/session")).body.expires_at as string);
  expect(Math.abs(expires - Date.now() - EXPIRY_MS)).toBeLessThan(1000);

  vi.advanceTimersByTime(2 * DAY_MS);
  await t.mutation(internal.deletion.sweep, {});
  expect((await a.call("GET", "/session")).body.state).toBe("open");
  await a.call("POST", "/session/web-link"); // activity
  await t.mutation(internal.deletion.sweep, { asOf: Date.now() + DAY_MS + 1 });
  expect((await a.call("GET", "/session")).body.state).toBe("open");
  await t.mutation(internal.deletion.sweep, { asOf: Date.now() + EXPIRY_MS });
  expect((await a.call("GET", "/session")).body.state).toBe("deleting");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await count(t)).toEqual(none);
  expect(objects.size).toBe(0);
});

test("after Finish, deletion waits until the app confirmed every change and model", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  await go(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const takes = await list(t, a.token);
  await save(t, a.token, takes[2].id, "fix");

  expect((await a.call("POST", "/session/finish")).body.state).toBe("finished");
  await expect(go(t, a.token)).rejects.toThrow(/finished/);
  const change = ((await a.call("GET", "/session/changes")).body.changes as { id: string }[])[0];
  await a.call("POST", "/session/changes/confirm", { confirmed: [{ id: change.id, outcome: "applied" }] });
  expect((await a.call("GET", "/session")).body.state).toBe("finished");
  const model = ((await a.call("GET", "/session/models")).body.models as { id: string }[])[0];
  await a.call("POST", `/session/models/${model.id}/confirm`);
  expect((await a.call("GET", "/session")).body.state).toBe("deleting");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await count(t)).toEqual(none);
});

test("a manifest larger than one transaction is stored in chunks, and deleted whole", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  const w = await wav(1);
  const take = (id: string) => ({
    id,
    created_at: "2026-11-20T10:00:00Z",
    duration_seconds: 1,
    text: "x".repeat(19_000),
    text_version: "v",
    state: "approved",
    to_check: null,
    reviewed: false,
    transcriptions: Array.from({ length: 16 }, () => ({ model: "m", text: "y".repeat(19_000) })),
    audio: { bytes: w.bytes.byteLength, sha256: w.sha256 },
  });
  const r = await a.call("POST", "/session", { format: 1, language: "en", takes: Array.from({ length: 20 }, (_, i) => take(`t${i}`)) });
  expect(r.status).toBe(201); // several chunks, all stored
  expect((r.body.takes as { sent: number }).sent).toBe(20);
  await a.call("DELETE", "/session");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await count(t)).toEqual(none);
});

test("deletion outlasts every upload link issued for the session, then looks again: late audio is removed", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  const sid = (await a.call("POST", "/session", await manifest(2))).body.id as string;
  expect((await a.call("POST", "/session/takes/take-1/upload")).status).toBe(200); // valid 5 minutes
  await a.call("DELETE", "/session");
  vi.runOnlyPendingTimers();
  await t.finishInProgressScheduledFunctions();
  // Records are gone, the session's row waits for the link to expire.
  const s = await t.run((ctx) => ctx.db.query("sessions").first());
  expect(s).toMatchObject({ state: "deleting", deleted: { audio: true, trainer: true } });
  expect((await count(t)).takes).toBe(0);
  // A new session may open meanwhile (R5 counts open sessions).
  expect((await a.call("POST", "/session", await manifest(1))).status).toBe(201);
  // The old link still writes after the folder was found empty...
  const late = `${a.userId}/${sid}/take-1.wav`;
  objects.set(late, (await wav(2)).bytes);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  // ...and the last look, once the link expired, removes it.
  expect(objects.has(late)).toBe(false);
  expect(await t.run((ctx) => ctx.db.get(ctx.db.normalizeId("sessions", sid) ?? ("" as never)))).toBeNull();
  expect((await a.call("GET", "/session")).body.state).toBe("open");
});

test("the hourly sweep removes stored audio whose session no longer exists, and nothing else", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects, 2);
  objects.set(`${a.userId}/jd7000000000000000000000000000ab/take-0.wav`, new Uint8Array(4));
  objects.set(`${a.userId}/not-an-id/x.wav`, new Uint8Array(4));
  expect(await t.action(internal.deletion.orphans, {})).toBe(2);
  expect([...objects.keys()].sort()).toEqual([`${a.userId}/${sid}/take-0.wav`, `${a.userId}/${sid}/take-1.wav`]);
});

test("a withdrawn take's audio that lands late, or whose delete failed, is deleted once its upload links expired", async () => {
  const { t, objects, store } = setup();
  const a = await user(t, "a");
  const sid = (await a.call("POST", "/session", await manifest(3))).body.id as string;
  const key = `${a.userId}/${sid}/take-1.wav`;
  await a.call("POST", "/session/takes/take-1/upload"); // a link the app may still be using
  expect((await a.call("DELETE", "/session/takes/take-1")).status).toBe(200);
  objects.set(key, (await wav(2)).bytes); // the upload through that link lands after the withdrawal
  await t.mutation(internal.deletion.sweep, {});
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(objects.has(key)).toBe(true); // its link may still write: not yet
  vi.advanceTimersByTime(7 * 60_000); // past the link's 5 minutes, the minute recorded ahead and the margin
  store.down = true; // the first try fails
  await t.mutation(internal.deletion.sweep, {});
  await t.finishAllScheduledFunctions(vi.runAllTimers).catch(() => undefined);
  expect(objects.has(key)).toBe(true);
  store.down = false;
  vi.advanceTimersByTime(5 * 60_000);
  await t.mutation(internal.deletion.sweep, {});
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(objects.has(key)).toBe(false);
  expect(await t.run((ctx) => ctx.db.query("withdrawn").collect())).toEqual([]);
});
