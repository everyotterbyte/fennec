import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { BASE_INFO, costCents, monthOf, RUN_GRACE_MS } from "../convex/lib";
import { parseRun, trainer as askTrainer } from "../convex/trainer";
import { sliceOf } from "../convex/training";
import type { Id } from "../convex/_generated/dataModel";
import { arrivedSession, manifest, save, setup, type T, user, wav } from "./helpers";

beforeEach(() => {
  vi.useFakeTimers();
});
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

const TURBO = "whisper-large-v3-turbo";
const CAP = costCents(BASE_INFO[TURBO].maxSeconds);
const go = (t: T, token: string, bases = [TURBO]) => t.mutation(api.training.go, { token, bases });
const spend = (t: T) => t.run((ctx) => ctx.db.query("spend").collect());
const runs = (t: T) => t.run((ctx) => ctx.db.query("runs").collect());
const session = (t: T) =>
  t.run(async (ctx) => {
    const s = await ctx.db.query("sessions").first();
    if (!s) throw new Error("no session");
    return s;
  });
/** Runs the scheduled functions due now, once (a poll chain would otherwise go on forever). */
const step = async (t: T) => {
  vi.runOnlyPendingTimers();
  await t.finishInProgressScheduledFunctions();
};
/** Lets every chain run to its end, the fake trainer's run included. */
const settle = (t: T) => t.finishAllScheduledFunctions(vi.runAllTimers, 1000);

test("Go freezes the approved takes, pushes each once, starts the run and records the model and its real cost", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects, 5); // take-0 to review, take-1..4 approved
  const takes = (await t.query(api.web.takes, { token: a.token, filter: "all", sort: "date", order: "asc", paginationOpts: { numItems: 10, cursor: null } })).page;
  const id = (appId: string) => takes.find((x) => x.appId === appId)?.id ?? "";
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("take-4")], answer: "leave_out" });
  await save(t, a.token, id("take-1"), "corrected on the web");
  const [runId] = await go(t, a.token);
  await settle(t);

  expect([...(trainer.takes.get(sid)?.keys() ?? [])].sort()).toEqual(["take-1", "take-2", "take-3"]);
  expect(trainer.datasets.has(sid)).toBe(true);
  const [run] = await runs(t);
  expect(run).toMatchObject({ runId, state: "succeeded", name: "v1", sessionId: sid });
  expect(await spend(t)).toMatchObject([{ reservedCents: CAP, actualCents: costCents(run.gpuSeconds) }]);
  const s = await session(t);
  expect(s).toMatchObject({ dataset: "frozen", split: { train: 1, dev: 1, heldout: 1 } });
  const { heldout } = trainer.datasets.get(sid)?.result as { heldout: string[] };
  expect(s.heldoutTakes).toEqual([...heldout].sort());

  const models = (await a.call("GET", "/session/models")).body.models as { id: string; heldout_wer: unknown; package: { manifest: { name: string } } }[];
  expect(models).toHaveLength(1);
  expect(models[0]).toMatchObject({ heldout_wer: { base: 0.6, adapter: 0.25 }, heldout_takes: [...heldout].sort(), package: { manifest: { name: `${TURBO} v1` } } });
  // The trainer had gone idle: Modal answers 503 twice while it wakes it, and the app still gets its links.
  trainer.knobs.asleep = 2;
  const answered = { yet: false };
  const asked = a.call("POST", `/session/models/${models[0].id}/download`).finally(() => (answered.yet = true));
  while (!answered.yet) await vi.advanceTimersByTimeAsync(1000);
  const dl = (await asked).body as { files: { url: string }[] };
  expect(trainer.knobs.asleep).toBe(0);
  expect(dl.files[0].url).toMatch(new RegExp(`^http://trainer\\.test/v1/files/${runId}/ggml-model\\.bin\\?expires=\\d+&signature=[0-9a-f]{64}$`));
  expect((await a.call("GET", "/session")).body.models_unconfirmed).toBe(1);
  await a.call("POST", `/session/models/${models[0].id}/confirm`);
  await a.call("POST", `/session/models/${models[0].id}/confirm`);
  expect((await a.call("GET", "/session")).body.models_unconfirmed).toBe(0);

  // A second run uses the same frozen dataset: nothing is pushed again, and it gets the next name.
  const before = calls.filter((c) => c.includes("/takes/")).length;
  await go(t, a.token);
  await settle(t);
  expect(calls.filter((c) => c.includes("/takes/")).length).toBe(before);
  expect((await runs(t)).map((r) => [r.name, r.state])).toEqual([
    ["v1", "succeeded"],
    ["v2", "succeeded"],
  ]);
});

test("a run's steps: the takes sent of all, then the trainer's phase and epoch, each with when it began", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects, 5); // take-1..4 approved
  trainer.knobs.steps = 8; // 4 epochs of 2 steps; each other phase 3 s, a step 1 s, an evaluation 2 s
  const [runId] = await go(t, a.token);
  const run = async () => (await t.query(api.training.overview, { token: a.token }))?.runs[0];
  expect(await run()).toMatchObject({ state: "starting", phase: "sending", sent: 0, sendOf: 0 });
  await step(t); // pushed, frozen, submitted: the trainer has it queued
  const queued = await run();
  expect(queued).toMatchObject({ state: "queued", phase: null, sent: 4, sendOf: 4, epoch: 0 });
  expect(queued?.startedAt).not.toBeNull();
  vi.advanceTimersByTime(4500); // half way through a first download of the base model
  await t.action(internal.training.poll, { runId });
  const base = await run();
  expect(base).toMatchObject({ phase: "base", total: 1_617_000_000 });
  expect(base?.done).toBeGreaterThan(0);
  expect(base?.done).toBeLessThan(base?.total ?? 0);
  vi.advanceTimersByTime(3000); // preparing: cutting the long takes
  await t.action(internal.training.poll, { runId });
  expect(await run()).toMatchObject({ phase: "preparing", part: "cutting", total: 1 });
  vi.advanceTimersByTime(2500);
  const polled = Date.now();
  await t.action(internal.training.poll, { runId });
  const scoring = await run();
  expect(scoring).toMatchObject({ state: "running", phase: "scoring", epochs: 4, total: 2 }); // its dev and held-out takes
  expect(scoring?.phaseAt).toBeGreaterThanOrEqual(polled);
  vi.advanceTimersByTime(500);
  await t.action(internal.training.poll, { runId });
  expect((await run())?.phaseAt).toBe(scoring?.phaseAt); // the same step keeps its start
  vi.advanceTimersByTime(4000); // 14.5 s: epoch 1's evaluation
  await t.action(internal.training.poll, { runId });
  expect(await run()).toMatchObject({ phase: "evaluating", split: "dev", total: 1, epoch: 1, epochs: 4, step: 2 });
  vi.advanceTimersByTime(1000); // the best epoch yet: its held-out takes, as many as dev
  await t.action(internal.training.poll, { runId });
  expect(await run()).toMatchObject({ phase: "evaluating", split: "heldout", total: 1, epoch: 1 });
  await settle(t);
  expect(await run()).toMatchObject({ state: "succeeded", phase: null });
});

test("a trainer without phases still answers a run; a phase that isn't a plain name is dropped", () => {
  const old = { format: 1, id: "run_1", state: "running", step: 3, steps: 8, loss: 0.5, gpu_seconds: 9, error: null, result: null };
  expect(parseRun(old, "run_1")).toMatchObject({ state: "running", phase: null, epoch: 0, epochs: 0, step: 3 });
  expect(parseRun(old, "run_1")).toMatchObject({ done: 0, total: 0, split: null, part: null, long_left_out: 0 });
  expect(parseRun({ ...old, part: "cutting", long_left_out: 19 }, "run_1")).toMatchObject({ part: "cutting", long_left_out: 19 });
  expect(parseRun({ ...old, part: "brintaloo" }, "run_1")?.part).toBeNull(); // not a documented part: maybe a word of text
  expect(parseRun({ ...old, split: "heldout" }, "run_1")?.split).toBe("heldout");
  expect(parseRun({ ...old, split: "train" }, "run_1")?.split).toBeNull();
  expect(parseRun({ ...old, phase: "base", epoch: 1, epochs: 8, done: 1.2e9, total: 3.1e9 }, "run_1")).toMatchObject({ phase: "base", epoch: 1, epochs: 8, done: 1.2e9, total: 3.1e9 });
  expect(parseRun({ ...old, phase: "Brintaloo called", epoch: -1 }, "run_1")).toMatchObject({ phase: null, epoch: 0 });
});

test("the trainer's download links serve the file whole and in byte ranges, and refuse a bad or late link", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  await go(t, a.token);
  await settle(t);
  const [model] = (await a.call("GET", "/session/models")).body.models as { id: string }[];
  const [f] = ((await a.call("POST", `/session/models/${model.id}/download`)).body as { files: { url: string; bytes: number; sha256: string }[] }).files;
  const get = async (url: string, range?: string) => {
    const r = await trainer.handle(new Request(url, { headers: range ? { range } : {} }));
    if (r === "drop") throw new Error("dropped");
    return r;
  };
  const whole = await get(f.url);
  expect(whole.status).toBe(200);
  expect((await whole.arrayBuffer()).byteLength).toBe(f.bytes);
  const tail = await get(f.url, "bytes=-10");
  expect([tail.status, tail.headers.get("content-range")]).toEqual([206, `bytes ${f.bytes - 10}-${f.bytes - 1}/${f.bytes}`]);
  const resumed = await get(f.url, `bytes=${f.bytes - 100}-`);
  expect((await resumed.arrayBuffer()).byteLength).toBe(100);
  expect((await get(f.url, "bytes=5-2")).status).toBe(416);
  expect((await get(f.url, "bytes=0-1,4-5")).status).toBe(416);
  expect(((await (await get(f.url.replace(/signature=[0-9a-f]+/, `signature=${"0".repeat(64)}`))).json()) as { error: { code: string } }).error.code).toBe("bad_signature");
  vi.advanceTimersByTime(16 * 60_000);
  expect(((await (await get(f.url)).json()) as { error: { code: string } }).error.code).toBe("link_expired");
});

test("takes go to the trainer in parallel, at most 20 at once", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects, 45);
  await go(t, a.token);
  await settle(t);
  expect(trainer.takes.get(sid)?.size).toBe(44);
  expect(trainer.stats.take_puts).toBe(44);
  expect(trainer.stats.max_parallel_takes).toBeGreaterThan(1);
  expect(trainer.stats.max_parallel_takes).toBeLessThanOrEqual(20);
  expect((await runs(t))[0].state).toBe("succeeded");
  // 36 training takes, 9 of them long, one with no safe cut: said once the run ended.
  expect((await t.query(api.training.overview, { token: a.token }))?.runs[0]).toMatchObject({ longLeftOut: 1, part: null });
  // Voxtral cuts nothing: it leaves no long take out.
  await go(t, a.token, ["voxtral-mini-3b"]);
  await settle(t);
  expect((await t.query(api.training.overview, { token: a.token }))?.runs[1]).toMatchObject({ state: "succeeded", longLeftOut: 0 });
});

test("a lost reply or an unreachable trainer is retried with the same run ID; one run starts", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.down = true;
  const [runId] = await go(t, a.token);
  await step(t);
  expect((await runs(t))[0].state).toBe("starting");
  trainer.knobs.down = false;
  trainer.knobs.dropNextRunReply = true;
  await settle(t);
  expect((await runs(t))[0].state).toBe("succeeded");
  expect(trainer.stats.runs_started).toBe(1);
  expect(calls.filter((c) => c === `PUT /v1/runs/${runId}`).length).toBeGreaterThanOrEqual(2);
});

test("one run at a time; the monthly limit counts reservations and real costs", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a", 10_000);
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 1000;
  await go(t, a.token);
  await step(t);
  await expect(go(t, a.token)).rejects.toThrow(/one run at a time/);

  const b = await user(t, "b", 1000);
  await arrivedSession(t, b, objects);
  await t.run((ctx) => ctx.db.insert("spend", { userId: b.userId, month: monthOf(Date.now()), runId: "earlier", reservedCents: 800, actualCents: 300 }));
  await expect(go(t, b.token)).rejects.toThrow(/spending limit/);
  const c = await user(t, "c", CAP - 1);
  await arrivedSession(t, c, objects);
  await expect(go(t, c.token)).rejects.toThrow(/spending limit/);
  expect((await spend(t)).filter((s) => s.userId === c.userId)).toEqual([]);
});

test("Go with several bases reserves them all and runs them one after another", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a", 10_000);
  await arrivedSession(t, a, objects);
  const ids = await go(t, a.token, [TURBO, "voxtral-mini-3b"]);
  expect((await runs(t)).map((r) => r.state)).toEqual(["starting", "waiting"]);
  expect((await spend(t)).map((s) => s.reservedCents)).toEqual([CAP, costCents(BASE_INFO["voxtral-mini-3b"].maxSeconds)]);
  await settle(t);
  expect((await runs(t)).map((r) => [r.runId, r.state])).toEqual(ids.map((id) => [id, "succeeded"]));
});

test("a failed or no-better run records why and costs what it used", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.outcome = "failed";
  await go(t, a.token);
  await settle(t);
  const [run] = await runs(t);
  expect(run).toMatchObject({ state: "failed", error: { code: "training_failed" } });
  expect((await spend(t))[0].actualCents).toBe(costCents(run.gpuSeconds));
  trainer.knobs.outcome = "no_improvement";
  await go(t, a.token); // Try again: a new name, so the trainer takes it
  await settle(t);
  expect((await runs(t)).map((r) => [r.name, r.state])).toEqual([
    ["v1", "failed"],
    ["v2", "no_improvement"],
  ]);
  expect((await a.call("GET", "/session/models")).body.models).toEqual([]);
});

test("a dataset the trainer refuses fails the run, frees its reservation and reopens the session", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects);
  trainer.knobs.minTakes = 10;
  await go(t, a.token);
  await settle(t);
  expect((await runs(t))[0]).toMatchObject({ state: "failed", error: { code: "too_few_takes" } });
  expect((await spend(t))[0].actualCents).toBe(0);
  expect(calls.filter((c) => c.startsWith("PUT /v1/runs"))).toEqual([]);
  expect((await session(t)).dataset).toBe("open");
  expect(trainer.datasets.has(sid)).toBe(false);
  // Open again: the next Go marks the takes anew, and the trainer accepts.
  const takes = (await t.query(api.web.takes, { token: a.token, filter: "all", paginationOpts: { numItems: 10, cursor: null } })).page;
  await t.mutation(api.web.answer, { token: a.token, takeIds: takes.map((x) => x.id), answer: "approve" });
  trainer.knobs.minTakes = 4;
  await go(t, a.token);
  await settle(t);
  expect((await runs(t)).map((r) => r.state)).toEqual(["failed", "succeeded"]);
  expect((await session(t)).split).toEqual({ train: 2, dev: 1, heldout: 1 });
});

test("cancelled before it was submitted: nothing reaches the trainer's runs, nothing is spent, the dataset reopens", async () => {
  const { t, objects, calls } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  const [runId] = await go(t, a.token);
  await t.mutation(api.training.cancelRun, { token: a.token, runId });
  await settle(t);
  expect((await runs(t))[0].state).toBe("cancelled");
  expect((await spend(t))[0].actualCents).toBe(0);
  expect(calls.filter((c) => c.startsWith("PUT /v1/runs"))).toEqual([]);
  expect((await session(t)).dataset).toBe("open");
});

test("cancelled once submitted: the trainer is asked, and the lock and reservation hold until it reports the end", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 1000;
  const [runId] = await go(t, a.token);
  await step(t); // start: pushed, frozen, submitted, started
  const [run] = await runs(t);
  expect(run).toMatchObject({ submitted: true, state: "queued" });
  trainer.knobs.down = true; // the cancel cannot reach the trainer yet
  await t.mutation(api.training.cancelRun, { token: a.token, runId });
  await step(t);
  expect((await runs(t))[0]).toMatchObject({ state: "queued", cancelRequested: true });
  expect((await spend(t))[0].actualCents).toBeNull();
  await expect(go(t, a.token)).rejects.toThrow(/one run at a time/);
  trainer.knobs.down = false;
  vi.advanceTimersByTime(5000);
  await step(t);
  expect((await runs(t))[0].state).toBe("cancelled");
  expect(calls).toContain(`POST /v1/runs/${runId}/cancel`);
  expect(trainer.runs.get(runId)?.end?.state).toBe("cancelled");
  expect((await spend(t))[0].actualCents).toBe(costCents((await runs(t))[0].gpuSeconds));
});

test("a cancel while the run request is in flight still reaches the trainer", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 1000;
  trainer.knobs.dropNextRunReply = true; // the run starts, its reply is lost
  const [runId] = await go(t, a.token);
  await step(t);
  expect((await runs(t))[0]).toMatchObject({ state: "starting", submitted: true });
  expect(trainer.stats.runs_started).toBe(1);
  await t.mutation(api.training.cancelRun, { token: a.token, runId });
  await settle(t);
  expect((await runs(t))[0].state).toBe("cancelled");
  expect(trainer.runs.get(runId)?.end?.state).toBe("cancelled");
});

test("past its hard time limit a run is stopped and keeps its whole reservation", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 100_000;
  const [runId] = await go(t, a.token);
  await step(t);
  vi.advanceTimersByTime(BASE_INFO[TURBO].maxSeconds * 1000 + RUN_GRACE_MS + 1000);
  await t.action(internal.training.poll, { runId });
  expect((await runs(t))[0]).toMatchObject({ state: "failed", error: { code: "time_limit" } });
  expect(calls).toContain(`POST /v1/runs/${runId}/cancel`);
  expect((await spend(t))[0].actualCents).toBe(CAP);
});

test("the trainer's own time limit ends the run as failed, time_limit, at max_seconds", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 100_000;
  const [runId] = await go(t, a.token);
  await step(t);
  vi.advanceTimersByTime(BASE_INFO[TURBO].maxSeconds * 1000 + 1000);
  await t.action(internal.training.poll, { runId });
  expect((await runs(t))[0]).toMatchObject({ state: "failed", error: { code: "time_limit" }, gpuSeconds: BASE_INFO[TURBO].maxSeconds });
});

test("a run the trainer no longer knows fails and keeps its reservation", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 1000;
  const [runId] = await go(t, a.token);
  await step(t);
  trainer.runs.delete(runId);
  await t.action(internal.training.poll, { runId });
  expect((await runs(t))[0]).toMatchObject({ state: "failed", error: { code: "run_lost" } });
  expect((await spend(t))[0].actualCents).toBe(CAP);
});

test("a take the trainer refuses for a deleted session fails the run; dataset_frozen counts as stored", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects);
  trainer.deleted.add(sid);
  await go(t, a.token);
  await settle(t);
  expect((await runs(t))[0]).toMatchObject({ state: "failed", error: { code: "session_deleted" } });
  expect((await session(t)).dataset).toBe("open");

  const b = await user(t, "b");
  const sb = await arrivedSession(t, b, objects);
  // The trainer froze this dataset already (a reply was lost): pushes answer 409 dataset_frozen.
  trainer.datasets.set(sb, { digest: "other", result: {} });
  await go(t, b.token);
  await settle(t);
  // The dataset request then finds a different dataset frozen, and refuses it: nothing is assumed.
  expect((await runs(t)).find((r) => r.userId === b.userId)).toMatchObject({ state: "failed", error: { code: "dataset_frozen" } });
});

test("Go is refused without a trainer, before every take arrived, for another language, without approved takes, for a bad base", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  await a.call("POST", "/session", await manifest(2));
  await expect(go(t, a.token)).rejects.toThrow(/2 takes have not arrived yet/);
  await a.call("DELETE", "/session");
  await t.finishAllScheduledFunctions(vi.runAllTimers);

  const b = await user(t, "b");
  const r = await b.call("POST", "/session", { ...(await manifest(2)), language: "bg" });
  expect(r.status).toBe(201);
  for (let i = 0; i < 2; i++) {
    const w = await wav(i + 1);
    objects.set(`${b.userId}/${r.body.id as string}/take-${i}.wav`, w.bytes);
    await b.call("POST", `/session/takes/take-${i}/uploaded`, { sha256: w.sha256, bytes: w.bytes.byteLength });
  }
  await expect(go(t, b.token)).rejects.toThrow(/English sessions only/);
  expect((await t.query(api.training.overview, { token: b.token }))?.blocked?.code).toBe("unsupported_language");

  const c = await user(t, "c");
  await arrivedSession(t, c, objects, 1); // one take, to review
  await expect(go(t, c.token)).rejects.toThrow(/approve some takes/);
  await expect(t.mutation(api.training.go, { token: c.token, bases: ["gpt"] })).rejects.toThrow(/base models/);
  vi.stubEnv("TRAINER_URL", "");
  await expect(go(t, c.token)).rejects.toThrow(/Modal token/);
});

test("the Train page's overview: estimate from the caps, the month, and what blocks Go", async () => {
  const { t, objects } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  const o = await t.query(api.training.overview, { token: a.token });
  expect(o?.approved.takes).toBe(3);
  expect(o?.blocked).toBeNull();
  expect(o?.bases.map((b) => [b.base, b.atMostCents])).toEqual([
    [TURBO, 800],
    ["whisper-large-v3", 1200],
    ["voxtral-mini-3b", 1600],
  ]);
  for (const b of o?.bases ?? []) expect(b.aboutCents).toBeLessThanOrEqual(b.atMostCents);
  expect(o?.month).toEqual({ spentCents: 0, limitCents: 2000 });
});

const pendingStarts = (t: T) =>
  t.run(async (ctx) =>
    (await ctx.db.system.query("_scheduled_functions").collect()).filter((j) => j.state.kind === "pending" && j.name.includes("start")).map((j) => j.args[0] as { chain?: number }),
  );

const heldoutOf = (r: { body: unknown }) => (r.body as { models: { heldout_takes: string[] | null }[] }).models[0].heldout_takes;

test("kick reads the held-out takes of a session frozen without them, read only, checks them, and keeps none only on a refusal", async () => {
  const { t, objects, trainer, calls } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects, 5);
  await go(t, a.token);
  await settle(t);
  const { heldout } = trainer.datasets.get(sid)?.result as { heldout: string[] };
  const frozen = trainer.datasets.get(sid);
  const forget = (more: Record<string, unknown> = {}) =>
    t.run(async (ctx) => {
      const s = await ctx.db.query("sessions").first();
      if (s) await ctx.db.patch(s._id, { heldoutTakes: undefined, heldoutAskedAt: undefined, ...more });
    });
  const ask = async () => {
    await t.mutation(internal.training.kick, {});
    await settle(t);
  };
  // Frozen before the IDs were kept: unknown, not none.
  await forget();
  expect(heldoutOf(await a.call("GET", "/session/models"))).toBeNull();
  const puts = calls.filter((c) => c === `PUT /v1/sessions/${sid}/dataset`).length;

  // The trainer can't answer: nothing is kept, and it is asked again only after 10 minutes.
  trainer.knobs.asleep = 1;
  await ask();
  expect((await session(t)).heldoutTakes).toBeUndefined();
  const asked = calls.filter((c) => c.endsWith("/dataset")).length;
  await ask();
  expect(calls.filter((c) => c.endsWith("/dataset")).length).toBe(asked);
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  expect((await session(t)).heldoutTakes).toEqual([...heldout].sort());
  expect(heldoutOf(await a.call("GET", "/session/models"))).toEqual([...heldout].sort());
  // Only ever read: no dataset request was sent again, and the trainer's freeze is untouched.
  expect(calls.filter((c) => c === `PUT /v1/sessions/${sid}/dataset`).length).toBe(puts);
  expect(trainer.datasets.get(sid)).toBe(frozen);

  // An answer that doesn't fit the session's dataset is never kept, and asked again.
  await forget();
  const result = frozen?.result as { train: string[] };
  trainer.datasets.set(sid, { digest: "x", result: { ...result, heldout: [result.train[0]] } });
  await ask();
  trainer.datasets.set(sid, { digest: "x", result: { ...result, heldout: ["not-in-it"] } });
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  trainer.datasets.set(sid, { digest: "x", result: { ...result, session_id: "other" } });
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  expect((await session(t)).heldoutTakes).toBeUndefined();

  // Another error is asked again; a trainer with no frozen dataset for it leaves the session with none.
  trainer.knobs.down = true;
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  expect((await session(t)).heldoutTakes).toBeUndefined();
  trainer.knobs.down = false;
  trainer.datasets.delete(sid);
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  expect((await session(t)).heldoutTakes).toEqual([]);
  expect(heldoutOf(await a.call("GET", "/session/models"))).toEqual([]);
  const last = calls.length;
  vi.advanceTimersByTime(11 * 60_000);
  await ask();
  expect(calls.slice(last).filter((c) => c.endsWith("/dataset"))).toEqual([]); // none is final

  // Known IDs replace none, never the other way.
  const s = await session(t);
  await t.mutation(internal.training.heldoutKnown, { sessionId: s._id, heldout: ["take-1"] });
  await t.mutation(internal.training.heldoutKnown, { sessionId: s._id, heldout: [] });
  await t.mutation(internal.training.datasetAccepted, { sessionId: s._id, split: { train: 1, dev: 1, heldout: 1 }, heldout: null });
  expect((await session(t)).heldoutTakes).toEqual(["take-1"]);
});

test("the held-out IDs kept are checked against the dataset and capped, sorted", () => {
  const sid = "s1" as Id<"sessions">;
  const ids = new Set(Array.from({ length: 9_000 }, (_, i) => `t${String(i).padStart(4, "0")}`));
  const all = [...ids];
  const answer = { format: 1, session_id: sid, train: all.slice(0, 2), dev: all.slice(2, 4), heldout: all.slice(4).reverse() };
  const { split, heldout } = sliceOf(answer, sid, ids);
  expect(split).toEqual({ train: 2, dev: 2, heldout: 8_996 });
  expect(heldout).toEqual(all.slice(4, 4_004));
  // Held-out IDs that are also trained on, or not in the dataset: counts, but no IDs.
  expect(sliceOf({ ...answer, heldout: [...answer.heldout, "t0000"] }, sid, ids)).toMatchObject({ split: { train: 2 }, heldout: null });
  expect(sliceOf({ ...answer, heldout: ["elsewhere"] }, sid, ids).heldout).toBeNull();
  // Anything malformed gives neither, and never throws.
  const none = { split: null, heldout: null };
  for (const bad of [null, undefined, "x", [], { ...answer, format: 2 }, { ...answer, session_id: "s2" }, { ...answer, heldout: undefined }, { ...answer, train: [{ id: "t0004" }] }, { ...answer, dev: null }]) {
    expect(sliceOf(bad, sid, ids)).toEqual(none);
  }
});

test("a dataset answer the server can't read freezes the session without counts or IDs, and the run still starts", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  const sid = await arrivedSession(t, a, objects, 5);
  // The trainer froze these takes already, and its answer is malformed.
  await go(t, a.token);
  await settle(t);
  const digest = trainer.datasets.get(sid)?.digest ?? "";
  await t.run(async (ctx) => {
    const s = await ctx.db.query("sessions").first();
    if (s) await ctx.db.patch(s._id, { dataset: "pushing", split: undefined, heldoutTakes: undefined, heldoutAskedAt: Date.now() });
  });
  trainer.datasets.set(sid, { digest, result: null });
  await go(t, a.token);
  await settle(t);
  const s = await session(t);
  expect([s.dataset, s.split, s.heldoutTakes]).toEqual(["frozen", undefined, undefined]);
  expect((await runs(t)).map((r) => r.state)).toEqual(["succeeded", "succeeded"]);
});

test("kick leaves a start chain alone while it may still be waiting on the trainer, and only then takes over", async () => {
  const { t, objects, calls } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  const [runId] = await go(t, a.token);
  // The start chain is inside a long request (the dataset, reading every take back): nothing is
  // scheduled, and its last touch was when the request went out.
  await t.run(async (ctx) => {
    for (const j of await ctx.db.system.query("_scheduled_functions").collect()) if (j.state.kind === "pending") await ctx.scheduler.cancel(j._id);
  });
  vi.advanceTimersByTime(3 * 60_000);
  await t.mutation(internal.training.kick, {});
  expect(await pendingStarts(t)).toEqual([]);
  vi.advanceTimersByTime(9 * 60_000); // longer than an action can live: that step is gone
  await t.mutation(internal.training.kick, {});
  expect(await pendingStarts(t)).toEqual([{ runId, chain: 1 }]);
  // A step of the old chain that still comes along asks the trainer nothing and changes nothing.
  const before = calls.length;
  await t.action(internal.training.start, { runId, chain: 0 });
  expect(calls.length).toBe(before);
  expect((await runs(t))[0]).toMatchObject({ state: "starting", chain: 1 });
  await settle(t);
  expect((await runs(t))[0].state).toBe("succeeded");
});

test("a refused run request for a run the trainer has is recorded and polled, not failed; the next base waits", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.dropNextRunReply = true; // the run starts; its reply is lost
  trainer.knobs.steps = 1000;
  const [runId] = await go(t, a.token, [TURBO, "whisper-large-v3"]);
  await step(t);
  expect((await runs(t))[0]).toMatchObject({ runId, state: "starting", submitted: true });
  // Asked again, a trainer racing itself once answered 409 name_taken for its own run.
  const handle = trainer.handle;
  trainer.handle = async (req) => (req.method === "PUT" && new URL(req.url).pathname === `/v1/runs/${runId}` ? Response.json({ error: { code: "name_taken", message: "" } }, { status: 409 }) : handle(req));
  vi.advanceTimersByTime(30_000);
  await step(t);
  const [first, second] = await runs(t);
  expect(first.state).not.toBe("failed");
  expect(["queued", "running"]).toContain(first.state);
  expect(second.state).toBe("waiting");
  expect((await spend(t))[0].actualCents).toBeNull();
  trainer.handle = handle;
  trainer.knobs.steps = 1;
  await settle(t);
  expect((await runs(t)).map((r) => r.state)).toEqual(["succeeded", "succeeded"]);
  expect(trainer.stats.runs_started).toBe(2);
});

test("after a refused run request, only the trainer's not_found makes the run absent; another answer is asked again", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.dropNextRunReply = true;
  trainer.knobs.steps = 1000;
  const [runId] = await go(t, a.token, [TURBO, "whisper-large-v3"]);
  await step(t);
  const handle = trainer.handle;
  let unauthorized = true;
  trainer.handle = async (req) => {
    const path = new URL(req.url).pathname;
    if (req.method === "PUT" && path === `/v1/runs/${runId}`) return Response.json({ error: { code: "name_taken", message: "" } }, { status: 409 });
    if (req.method === "GET" && path === `/v1/runs/${runId}` && unauthorized) return Response.json({ error: { code: "unauthorized", message: "" } }, { status: 401 });
    return handle(req);
  };
  vi.advanceTimersByTime(30_000);
  await step(t);
  expect((await runs(t)).map((r) => r.state)).toEqual(["starting", "waiting"]);
  expect((await spend(t)).map((x) => x.actualCents)).toEqual([null, null]);
  unauthorized = false;
  vi.advanceTimersByTime(30_000);
  await step(t);
  const [first, second] = await runs(t);
  expect(["queued", "running"]).toContain(first.state); // recorded from the trainer, and polled
  expect(second.state).toBe("waiting");
  trainer.handle = handle;
});

test("past its deadline a run holds its place until the trainer says it stopped; the next base waits", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 100_000;
  const [runId] = await go(t, a.token, [TURBO, "whisper-large-v3"]);
  await step(t);
  vi.advanceTimersByTime(BASE_INFO[TURBO].maxSeconds * 1000 + RUN_GRACE_MS + 1000);
  trainer.knobs.down = true; // the cancel doesn't get through
  await t.action(internal.training.poll, { runId });
  const [first, second] = await runs(t);
  expect(first.state).not.toBe("failed");
  expect(second.state).toBe("waiting");
  expect((await spend(t))[0].actualCents).toBeNull();
  trainer.knobs.down = false;
  await t.action(internal.training.poll, { runId });
  expect((await runs(t)).map((r) => [r.state, r.error?.code ?? null])).toEqual([
    ["failed", "time_limit"],
    ["starting", null],
  ]);
  expect((await spend(t))[0].actualCents).toBe(CAP);
});

test("kick restarts a poll chain that a restart cut", async () => {
  const { t, objects, trainer } = setup();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  trainer.knobs.steps = 1000;
  await go(t, a.token);
  await step(t); // the start ran; its poll is scheduled
  await t.run(async (ctx) => {
    for (const j of await ctx.db.system.query("_scheduled_functions").collect()) if (j.state.kind === "pending") await ctx.scheduler.cancel(j._id);
  });
  trainer.knobs.steps = 1;
  vi.advanceTimersByTime(3 * 60_000);
  await t.mutation(internal.training.kick, {});
  await settle(t);
  expect((await runs(t))[0].state).toBe("succeeded");
});

test("a trainer's 2xx answer that isn't JSON counts as accepted with nothing to read; a refusal without JSON is asked again", async () => {
  const cfg = { url: "http://trainer.test", secret: "s".repeat(40) };
  vi.stubGlobal("fetch", () => Promise.resolve(new Response("<html>ok</html>", { status: 200 })));
  const ok = await askTrainer(cfg, "PUT", "/v1/sessions/s1/dataset", "{}");
  expect(ok).toEqual({ status: 200, json: null });
  expect(sliceOf(ok.json, "s1" as Id<"sessions">, new Set())).toEqual({ split: null, heldout: null });
  vi.stubGlobal("fetch", () => Promise.resolve(new Response("<html>no</html>", { status: 409 })));
  await expect(askTrainer(cfg, "PUT", "/v1/sessions/s1/dataset", "{}")).rejects.toThrow("no JSON");
});
