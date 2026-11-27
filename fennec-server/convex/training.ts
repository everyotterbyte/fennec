// Training runs on the trainer (contract 2), started and polled from here (R18..R21, R28..R30).
//
// A run's ID is made and stored before the trainer is asked, and every step is safe to repeat with it:
// takes are pushed once each, the dataset body is the same every time, and PUT /v1/runs/{id} starts
// at most one run. So a lost reply or a restart only means asking again; `kick` (crons.ts) restarts a
// start or poll chain that a restart cut.
//
// Each run has one chain of steps at a time (its `chain` number): a start chain, then a poll chain.
// Every step first checks that its chain still owns the run, and `kick` starts a new chain only when
// the last one is surely gone: a poll chain touches the run every 5 seconds, so 2 minutes without one
// means it was cut; a start chain touches it at each step, but a step can wait minutes on the trainer
// (the dataset request reads every take back), so a start chain is taken over only after
// START_LEASE_MS, longer than an action can live. So two chains never ask the trainer at once.
//
// Two facts are recorded before the request they guard is sent, so a cancel or a failure never
// guesses: the session's dataset becomes "sent" before PUT .../dataset (from then on the trainer may
// have frozen it, so only a definitive refusal opens it again), and a run becomes `submitted` before
// PUT /v1/runs/{id} (from then on the trainer may be running it, so a cancel goes to the trainer, and
// the run, its reservation and the one-run lock end only when the trainer reports its end).
import { ConvexError, v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc, Id } from "./_generated/dataModel";
import { type ActionCtx, internalAction, internalMutation, internalQuery, mutation, type MutationCtx, query, type QueryCtx } from "./_generated/server";
import { webUser } from "./auth";
import { ACTIVE_RUN_STATES, maybeFinish } from "./deletion";
import {
  type ApiErrorData,
  audioKey,
  BASE_INFO,
  type Base,
  BASES,
  costCents,
  currentSession,
  estimateSeconds,
  fail,
  isBase,
  MAX_AUDIO_BYTES,
  monthOf,
  newRunId,
  notFound,
  ownSession,
  RUN_GRACE_MS,
  sha256Hex,
} from "./lib";
import { getObject } from "./store";
import { errorCode, parseRun, trainer, type TrainerConfig, trainerConfig, TrainerUnavailable } from "./trainer";

const POLL_MS = 5_000;
const RETRY_MS = 30_000;
const PUSH_PARALLEL = 20; // the trainer serves 20 requests at once; each take takes about 2.6 s
const PUSH_BYTES = 24 * 1024 * 1024; // audio held at once, within an action's memory
const ACTION_BUDGET_MS = 5 * 60_000; // an action may run 10 minutes; a long push continues in a new one
const ACTION_LIFE_MS = 10 * 60_000; // the most an action runs before Convex ends it
const START_LEASE_MS = ACTION_LIFE_MS + 60_000; // a start chain untouched this long has no live step
const POLL_LEASE_MS = 2 * 60_000;
const DATASET_TIMEOUT_MS = 8 * 60_000; // the trainer reads back and converts every take before it answers
const HELDOUT_RETRY_MS = 10 * 60_000; // asking the trainer again for a frozen session's held-out takes
const MAX_HELDOUT = 4_000; // held-out take IDs kept, well within a Convex array's 8,192
const TRAINER_STATES = ["queued", "running", "packaging"] as const;
const ENDED = ["succeeded", "failed", "cancelled", "no_improvement"] as const;

/** The trainer trains English only for now (fennec-trainer's `unsupported_language`). */
export const trainsLanguage = (language: string) => language.split("-")[0] === "en";

async function spentCents(ctx: QueryCtx, userId: Id<"users">, month: string) {
  const rows = await ctx.db
    .query("spend")
    .withIndex("by_user_month", (q) => q.eq("userId", userId).eq("month", month))
    .collect();
  return rows.reduce((sum, r) => sum + (r.actualCents ?? r.reservedCents), 0);
}

const runBy = (ctx: QueryCtx, runId: string) =>
  ctx.db
    .query("runs")
    .withIndex("by_run", (q) => q.eq("runId", runId))
    .unique();

/** Why Go cannot start now, or null. Checked by Go itself and shown by the Train page. */
async function goBlocked(ctx: QueryCtx, userId: Id<"users">, s: Doc<"sessions">): Promise<ApiErrorData | null> {
  const no = (status: number, code: string, message: string) => ({ status, code, message });
  if (!(await trainerConfig(ctx, userId))) return no(503, "trainer_missing", "add a Modal token in the server's settings first");
  if (s.state !== "open") return no(409, s.state === "deleting" ? "deleting" : "finished", `the session is ${s.state}`);
  if (!trainsLanguage(s.language)) return no(409, "unsupported_language", "training works on English sessions only for now; review still works");
  if (s.arrived < s.takesSent) return no(409, "not_arrived", `${s.takesSent - s.arrived} takes have not arrived yet`);
  if (s.dataset === "open" && s.approved === 0) return no(409, "no_takes", "approve some takes first");
  const runs = await ctx.db
    .query("runs")
    .withIndex("by_user", (q) => q.eq("userId", userId))
    .collect();
  if (runs.some((r) => ACTIVE_RUN_STATES.includes(r.state))) return no(409, "run_active", "one run at a time");
  return null;
}

/**
 * Go (R18, R28..R30): one run per chosen base, one at a time: the first starts, the rest wait their
 * turn. Their highest costs (each base's time limit) are reserved together within the monthly limit.
 * Every take must have arrived and the session's language must be one the trainer trains.
 */
export const go = mutation({
  args: { token: v.string(), bases: v.array(v.string()) },
  handler: async (ctx, { token, bases }) => {
    const userId = await webUser(ctx, token);
    const chosen = [...new Set(bases)];
    if (chosen.length === 0 || !chosen.every(isBase)) fail(400, "invalid", "choose one or more of the base models");
    const s = await ownSession(ctx, userId, ["open"]);
    const blocked = await goBlocked(ctx, userId, s);
    if (blocked) fail(blocked.status, blocked.code, blocked.message);
    const user = (await ctx.db.get(userId)) ?? notFound("user");
    const now = Date.now();
    const month = monthOf(now);
    const reserve = (chosen as Base[]).map((b) => costCents(BASE_INFO[b].maxSeconds));
    if ((await spentCents(ctx, userId, month)) + reserve.reduce((a, b) => a + b, 0) > user.monthlyLimitCents) {
      fail(409, "spend_limit", "these runs could pass this month's spending limit");
    }
    const earlier = await ctx.db
      .query("runs")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    const runIds: string[] = [];
    for (const [i, base] of (chosen as Base[]).entries()) {
      // The trainer refuses a base and name twice in a session, so each try gets the next name.
      let n = earlier.filter((r) => r.base === base).length + 1;
      while (earlier.some((r) => r.base === base && r.name === `v${n}`)) n++;
      const runId = newRunId();
      await ctx.db.insert("spend", { userId, month, runId, reservedCents: reserve[i], actualCents: null });
      await ctx.db.insert("runs", {
        userId,
        sessionId: s._id,
        runId,
        base,
        name: `v${n}`,
        maxSeconds: BASE_INFO[base].maxSeconds,
        state: "waiting",
        step: 0,
        steps: 0,
        loss: null,
        gpuSeconds: 0,
        error: null,
        createdAt: now,
        startedAt: null,
        endedAt: null,
        deadlineAt: 0,
        lastPollAt: now,
        cancelRequested: false,
        submitted: false,
      });
      runIds.push(runId);
    }
    await ctx.db.patch(s._id, { lastActivityAt: now });
    await startNext(ctx, s._id);
    return runIds;
  },
});

/** Starts the session's oldest waiting run when no other run of it is going. */
async function startNext(ctx: MutationCtx, sessionId: Id<"sessions">): Promise<void> {
  const s = await ctx.db.get(sessionId);
  const runs = await ctx.db
    .query("runs")
    .withIndex("by_session", (q) => q.eq("sessionId", sessionId))
    .collect();
  if (!s || runs.some((r) => r.state !== "waiting" && ACTIVE_RUN_STATES.includes(r.state))) return;
  const next = runs.filter((r) => r.state === "waiting").sort((a, b) => a.createdAt - b.createdAt).at(0);
  if (!next) return;
  const now = Date.now();
  await ctx.db.patch(next._id, { state: "starting", phase: "sending", phaseAt: now, sent: 0, sendOf: 0, startedAt: now, lastPollAt: now, deadlineAt: now + next.maxSeconds * 1000 + RUN_GRACE_MS });
  if (s.dataset === "open") await ctx.db.patch(s._id, { dataset: "freezing" });
  await ctx.scheduler.runAfter(0, internal.training.start, { runId: next.runId, chain: next.chain ?? 0 });
}

/**
 * Asks a run to stop. A waiting run ends at once and costs nothing. One still being started stops at
 * its next step, unless it was submitted: then the trainer is asked, and the run ends when the
 * trainer reports it ended.
 */
export async function requestCancel(ctx: MutationCtx, run: Doc<"runs">): Promise<void> {
  if (!ACTIVE_RUN_STATES.includes(run.state) || run.cancelRequested) return;
  if (run.state === "waiting") {
    await ctx.db.patch(run._id, { state: "cancelled", endedAt: Date.now(), cancelRequested: true });
    await endRun(ctx, run, 0);
    return;
  }
  await ctx.db.patch(run._id, { cancelRequested: true });
  // A poll asks the trainer to stop it now, in place of the poll chain going (a start chain, still
  // starting, stops at its next step or sends the cancel once the run is recorded).
  if (run.submitted && run.state !== "starting") await newChain(ctx, run, internal.training.poll);
}

export const cancelRun = mutation({
  args: { token: v.string(), runId: v.string() },
  handler: async (ctx, { token, runId }) => {
    const userId = await webUser(ctx, token);
    const run = await runBy(ctx, runId);
    if (!run || run.userId !== userId) return notFound("run");
    await requestCancel(ctx, run);
  },
});

// ---- what the Train page shows --------------------------------------------------------------------

/** Everything the Train page shows: what Go trains on, each base's estimate and cap, the month, the runs. */
export const overview = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const userId = await webUser(ctx, token);
    const s = await currentSession(ctx, userId);
    if (!s) return null;
    const user = (await ctx.db.get(userId)) ?? notFound("user");
    const runs = await ctx.db
      .query("runs")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    const models = await ctx.db
      .query("models")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    const frozen = s.dataset === "frozen";
    const takes = frozen && s.split ? s.split.train + s.split.dev + s.split.heldout : s.approved;
    const blocked = await goBlocked(ctx, userId, s);
    const scored = models.filter((m) => m.heldoutWer.adapter < m.heldoutWer.base);
    const best = scored.sort((a, b) => a.heldoutWer.adapter - b.heldoutWer.adapter)[0]?.runId ?? null;
    const spend = await ctx.db
      .query("spend")
      .withIndex("by_user_month", (q) => q.eq("userId", userId).eq("month", monthOf(Date.now())))
      .collect();
    return {
      approved: { takes: s.approved, seconds: Math.round(s.approvedSeconds) },
      // Fixed at the first Go (R18): when, and how many held-out takes every model is scored on.
      fixed: frozen ? { at: s.frozenAt ?? null, takes, heldout: s.split?.heldout ?? null } : null,
      notArrived: s.takesSent - s.arrived,
      notLookedAt: s.pileLeft,
      languageSupported: trainsLanguage(s.language),
      trainer: (await trainerConfig(ctx, userId)) !== null,
      // Go is possible when this is null; otherwise why not ({code, message}).
      blocked: blocked && { code: blocked.code, message: blocked.message },
      bases: BASES.map((base) => {
        const about = estimateSeconds(base, takes);
        return { base, label: BASE_INFO[base].label, aboutSeconds: about, aboutCents: costCents(about), maxSeconds: BASE_INFO[base].maxSeconds, atMostCents: costCents(BASE_INFO[base].maxSeconds) };
      }),
      month: {
        spentCents: spend.reduce((sum, r) => sum + (r.actualCents ?? r.reservedCents), 0),
        limitCents: user.monthlyLimitCents,
      },
      runs: runs
        .sort((a, b) => a.createdAt - b.createdAt)
        .map((r) => {
          const m = models.find((x) => x.runId === r.runId);
          const cents = spend.find((x) => x.runId === r.runId);
          return {
            id: r.runId,
            base: r.base,
            label: isBase(r.base) ? BASE_INFO[r.base].label : r.base,
            name: r.name,
            state: r.state,
            cancelRequested: r.cancelRequested,
            step: r.step,
            steps: r.steps,
            loss: r.loss,
            error: r.error,
            phase: r.phase ?? null,
            phaseAt: r.phaseAt ?? null,
            sent: r.sent ?? 0,
            sendOf: r.sendOf ?? 0,
            epoch: r.epoch ?? 0,
            epochs: r.epochs ?? 0,
            done: r.done ?? 0,
            total: r.total ?? 0,
            split: r.split ?? null,
            part: r.part ?? null,
            longLeftOut: r.longLeftOut ?? 0,
            createdAt: r.createdAt,
            startedAt: r.startedAt,
            endedAt: r.endedAt,
            gpuSeconds: r.gpuSeconds,
            costCents: cents?.actualCents ?? costCents(r.gpuSeconds),
            maxSeconds: r.maxSeconds,
            model: m ? { id: m._id, heldoutWer: m.heldoutWer, inFennec: m.confirmed, best: best === r.runId, bytes: m.files.reduce((sum, f) => sum + f.bytes, 0) } : null,
          };
        }),
    };
  },
});

// ---- internal steps -------------------------------------------------------------------------

export const get = internalQuery({
  args: { runId: v.string() },
  handler: async (ctx, { runId }) => {
    const run = await runBy(ctx, runId);
    const session = run && (await ctx.db.get(run.sessionId));
    return run && session ? { run, session, trainer: await trainerConfig(ctx, run.userId) } : null;
  },
});

/** A step of `chain` is alive: true when that chain still owns the run, so the step may go on. */
export const touch = internalMutation({
  args: { runId: v.string(), chain: v.optional(v.number()) },
  handler: async (ctx, { runId, chain }) => {
    const run = await runBy(ctx, runId);
    if (!run || (run.chain ?? 0) !== (chain ?? 0)) return false;
    await ctx.db.patch(run._id, { lastPollAt: Date.now() });
    return true;
  },
});

/** Gives the run to a new chain of `step` (start or poll); the one before stops at its next step. */
async function newChain(ctx: MutationCtx, run: Doc<"runs">, step: typeof internal.training.start | typeof internal.training.poll) {
  const chain = (run.chain ?? 0) + 1;
  await ctx.db.patch(run._id, { chain, lastPollAt: Date.now() });
  await ctx.scheduler.runAfter(0, step, { runId: run.runId, chain });
}

/**
 * Marks one page of the dataset: every approved take that arrived and has text keeps its text as it
 * is now; every other take is out. Edits wait while this runs (seconds), so the marks are one view.
 */
export const freezePage = internalMutation({
  args: { sessionId: v.id("sessions"), cursor: v.union(v.string(), v.null()) },
  handler: async (ctx, { sessionId, cursor }) => {
    const page = await ctx.db
      .query("takes")
      .withIndex("by_session_app", (q) => q.eq("sessionId", sessionId))
      .paginate({ cursor, numItems: 200 });
    let count = 0;
    let pushed = 0; // sent by an earlier start that failed, so the count of takes sent starts there
    for (const t of page.page) {
      const inDataset = t.state === "approved" && t.arrived && t.text.trim() !== "";
      if (inDataset) count++;
      if (inDataset && t.pushed) pushed++;
      if (inDataset || t.inDataset) await ctx.db.patch(t._id, { inDataset, datasetText: inDataset ? t.text : undefined });
    }
    return { count, pushed, cursor: page.isDone ? null : page.continueCursor };
  },
});

export const endFreeze = internalMutation({
  args: { sessionId: v.id("sessions"), runId: v.string(), count: v.number(), pushed: v.number() },
  handler: async (ctx, { sessionId, runId, count, pushed }) => {
    const s = await ctx.db.get(sessionId);
    if (s?.dataset === "freezing") await ctx.db.patch(sessionId, { dataset: "pushing" });
    const run = await runBy(ctx, runId);
    if (run) await ctx.db.patch(run._id, { sent: pushed, sendOf: count });
  },
});

export const unpushed = internalQuery({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const takes = await ctx.db
      .query("takes")
      .withIndex("by_session_dataset_pushed", (q) => q.eq("sessionId", sessionId).eq("inDataset", true).eq("pushed", false))
      .take(100);
    return takes.map((t) => ({ id: t._id, appId: t.appId, key: audioKey(t), sha256: t.audioSha256, bytes: t.audioBytes }));
  },
});

export const markPushed = internalMutation({
  args: { runId: v.string(), takeIds: v.array(v.id("takes")) },
  handler: async (ctx, { runId, takeIds }) => {
    for (const id of takeIds) await ctx.db.patch(id, { pushed: true });
    const run = await runBy(ctx, runId);
    if (run && takeIds.length > 0) await ctx.db.patch(run._id, { sent: (run.sent ?? 0) + takeIds.length });
  },
});

export const datasetPage = internalQuery({
  args: { sessionId: v.id("sessions"), cursor: v.union(v.string(), v.null()) },
  handler: async (ctx, { sessionId, cursor }) => {
    const page = await ctx.db
      .query("takes")
      .withIndex("by_session_dataset_pushed", (q) => q.eq("sessionId", sessionId).eq("inDataset", true))
      .paginate({ cursor, numItems: 500 });
    const takes = page.page.map((t) => ({ id: t.appId, text: t.datasetText ?? "", sha256: t.audioSha256 }));
    return { takes, cursor: page.isDone ? null : page.continueCursor };
  },
});

/**
 * Just before a request that cannot be taken back: "dataset" before PUT .../dataset, "run" before
 * PUT /v1/runs/{id}. False when the run was cancelled or the session is being deleted: then it is not sent.
 */
export const beforeSending = internalMutation({
  args: { runId: v.string(), what: v.union(v.literal("dataset"), v.literal("run")) },
  handler: async (ctx, { runId, what }) => {
    const run = await runBy(ctx, runId);
    const s = run && (await ctx.db.get(run.sessionId));
    if (!run || !s || run.state !== "starting" || s.state === "deleting") return false;
    if (run.submitted) return true;
    if (run.cancelRequested) return false;
    if (what === "dataset" && (s.dataset === "pushing" || s.dataset === "freezing")) await ctx.db.patch(s._id, { dataset: "sent" });
    if (what === "dataset") await ctx.db.patch(run._id, { phase: "checking", phaseAt: Date.now() }); // the trainer reads every take back
    if (what === "run") await ctx.db.patch(run._id, { submitted: true });
    return true;
  },
});

/** The dataset body: every take in it, sorted, so the same takes always make the same body; and their IDs. */
async function datasetBody(ctx: ActionCtx, sessionId: Id<"sessions">) {
  const takes: { id: string; text: string; sha256: string }[] = [];
  let cursor: string | null = null;
  do {
    const page: { takes: typeof takes; cursor: string | null } = await ctx.runQuery(internal.training.datasetPage, { sessionId, cursor });
    takes.push(...page.takes);
    cursor = page.cursor;
  } while (cursor);
  takes.sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
  return { body: JSON.stringify({ format: 1, language: "en", takes }), ids: new Set(takes.map((t) => t.id)) };
}

/**
 * The trainer's answer to the dataset, checked whole: a format-1 object for this session with three
 * arrays of IDs. Then the counts per slice, and the held-out take IDs when every one is a take of the
 * session's dataset in neither training nor dev; at most MAX_HELDOUT of them, the first by ID (a sample
 * is enough to score on). Anything else gives no counts and unknown IDs, and never throws.
 */
export function sliceOf(json: unknown, sessionId: Id<"sessions">, ids: Set<string>) {
  const d = (typeof json === "object" && json !== null ? json : {}) as Record<string, unknown>;
  const list = (x: unknown): string[] | null => (Array.isArray(x) && x.every((y) => typeof y === "string") ? x : null);
  const [train, dev, heldout] = [list(d.train), list(d.dev), list(d.heldout)];
  if (d.format !== 1 || d.session_id !== sessionId || !train || !dev || !heldout) return { split: null, heldout: null };
  const trained = new Set([...train, ...dev]);
  const fits = heldout.every((x) => ids.has(x) && !trained.has(x));
  return { split: { train: train.length, dev: dev.length, heldout: heldout.length }, heldout: fits ? [...new Set(heldout)].sort().slice(0, MAX_HELDOUT) : null };
}

/** Keeps the held-out take IDs: known ones replace unknown or none, never the other way. */
async function keepHeldout(ctx: MutationCtx, s: Doc<"sessions">, heldout: string[] | null) {
  if (heldout && (s.heldoutTakes === undefined || (s.heldoutTakes.length === 0 && heldout.length > 0))) await ctx.db.patch(s._id, { heldoutTakes: heldout });
}

export const datasetAccepted = internalMutation({
  args: {
    sessionId: v.id("sessions"),
    split: v.union(v.null(), v.object({ train: v.number(), dev: v.number(), heldout: v.number() })),
    heldout: v.union(v.null(), v.array(v.string())),
  },
  handler: async (ctx, { sessionId, split, heldout }) => {
    const s = await ctx.db.get(sessionId);
    // The trainer froze it either way; without counts the Train page shows the approved takes.
    if (s && s.dataset !== "frozen") await ctx.db.patch(sessionId, { dataset: "frozen", frozenAt: Date.now(), ...(split ? { split } : {}) });
    if (s) await keepHeldout(ctx, s, heldout);
  },
});

const runFields = {
  state: v.union(...[...TRAINER_STATES, ...ENDED].map((s) => v.literal(s))),
  phase: v.union(v.null(), v.string()),
  epoch: v.number(),
  epochs: v.number(),
  done: v.number(),
  total: v.number(),
  split: v.union(v.null(), v.literal("dev"), v.literal("heldout")),
  part: v.union(v.null(), v.string()),
  longLeftOut: v.number(),
  step: v.number(),
  steps: v.number(),
  loss: v.union(v.null(), v.number()),
  gpuSeconds: v.number(),
  error: v.union(v.null(), v.object({ code: v.string(), message: v.string() })),
  model: v.optional(
    v.object({
      heldoutWer: v.object({ base: v.number(), adapter: v.number() }),
      manifestJson: v.string(),
      files: v.array(v.object({ path: v.string(), bytes: v.number(), sha256: v.string() })),
    }),
  ),
};

/** A run ended: its real cost replaces its reservation, the next waiting run starts, Finish may proceed. */
async function endRun(ctx: MutationCtx, run: Doc<"runs">, cents: number) {
  const spend = await ctx.db
    .query("spend")
    .withIndex("by_run", (q) => q.eq("runId", run.runId))
    .unique();
  if (spend) await ctx.db.patch(spend._id, { actualCents: cents });
  const s = await ctx.db.get(run.sessionId);
  if (s?.state === "open") await startNext(ctx, run.sessionId);
  else await maybeFinish(ctx, run.sessionId);
}

/** Records what the trainer says; on its end, the real cost and the model. True once the run ended. */
export const applyRun = internalMutation({
  args: { runId: v.string(), ...runFields },
  handler: async (ctx, { runId, model, ...r }) => {
    const run = await runBy(ctx, runId);
    if (!run || !ACTIVE_RUN_STATES.includes(run.state)) return true;
    const ended = ENDED.some((x) => x === r.state);
    const moved = r.state !== run.state || r.phase !== (run.phase ?? null) || r.split !== (run.split ?? null); // a new step: its time starts now
    await ctx.db.patch(run._id, { ...r, lastPollAt: Date.now(), ...(moved ? { phaseAt: Date.now() } : {}), ...(ended ? { endedAt: Date.now() } : {}) });
    if (!ended) return false;
    if (r.state === "succeeded" && model) {
      await ctx.db.insert("models", {
        userId: run.userId,
        sessionId: run.sessionId,
        runId,
        name: run.name,
        base: run.base,
        ...model,
        createdAt: Date.now(),
        confirmed: false,
      });
      const s = await ctx.db.get(run.sessionId);
      if (s) await ctx.db.patch(s._id, { modelsUnconfirmed: s.modelsUnconfirmed + 1 });
    }
    await endRun(ctx, run, costCents(r.gpuSeconds));
    return true;
  },
});

/**
 * Ends a run on the server's side. `keepReservation` when the trainer may have spent it all.
 * The dataset opens again only if the trainer cannot have frozen it: it was never sent, or the
 * trainer refused it (`refusedDataset`).
 */
export const failRun = internalMutation({
  args: {
    runId: v.string(),
    state: v.union(v.literal("failed"), v.literal("cancelled")),
    code: v.string(),
    message: v.string(),
    keepReservation: v.boolean(),
    refusedDataset: v.optional(v.boolean()),
  },
  handler: async (ctx, { runId, state, code, message, keepReservation, refusedDataset }) => {
    const run = await runBy(ctx, runId);
    if (!run || !ACTIVE_RUN_STATES.includes(run.state)) return;
    await ctx.db.patch(run._id, { state, endedAt: Date.now(), error: state === "failed" ? { code, message } : null });
    const s = await ctx.db.get(run.sessionId);
    if (s && (s.dataset === "freezing" || s.dataset === "pushing" || (s.dataset === "sent" && refusedDataset))) {
      await ctx.db.patch(s._id, { dataset: "open" });
    }
    await endRun(ctx, run, keepReservation ? costCents(run.maxSeconds) : costCents(run.gpuSeconds));
  },
});

/** A refusal: fails the run with the trainer's own error code (its messages never quote text). */
function refused(r: { status: number; json: unknown }, what: string): never {
  const code = errorCode(r.json);
  return fail(502, code, `the trainer refused ${what} (${r.status} ${code})`);
}

const errorOf = (e: unknown): ApiErrorData | null =>
  e instanceof ConvexError && typeof e.data === "object" && e.data !== null ? (e.data as ApiErrorData) : null;

type PushTake = { id: Id<"takes">; appId: string; key: string; sha256: string; bytes: number };

/** Sends takes to the trainer, up to PUSH_PARALLEL at once and PUSH_BYTES of audio held. */
async function push(cfg: TrainerConfig | null, sid: Id<"sessions">, batch: PushTake[]): Promise<{ done: Id<"takes">[]; error: unknown }> {
  const done: Id<"takes">[] = [];
  let error: unknown = null;
  let held = 0;
  const running = new Set<Promise<void>>();
  for (const t of batch) {
    while (running.size >= PUSH_PARALLEL || (running.size > 0 && held + t.bytes > PUSH_BYTES)) await Promise.race(running);
    if (error) break;
    held += t.bytes;
    const p = (async () => {
      try {
        const audio = await getObject(t.key, MAX_AUDIO_BYTES);
        if (!audio || (await sha256Hex(audio)) !== t.sha256) fail(409, "audio_missing", "a take's audio is missing or changed");
        const r = await trainer(cfg, "PUT", `/v1/sessions/${sid}/takes/${t.appId}`, audio as Uint8Array<ArrayBuffer>, {
          "Content-Type": "audio/wav",
          "X-Sha256": t.sha256,
        });
        // dataset_frozen: the trainer froze this session's dataset already (a reply was lost). The
        // dataset request that follows checks every take against its checksum, so that verifies it.
        if (r.status >= 300 && !(r.status === 409 && errorCode(r.json) === "dataset_frozen")) refused(r, "a take");
        done.push(t.id);
      } catch (e) {
        error ??= e;
      } finally {
        held -= t.bytes;
      }
    })();
    running.add(p);
    void p.finally(() => running.delete(p));
  }
  await Promise.all(running);
  return { done, error };
}

/** Freeze, push, dataset, start. Each step is safe to repeat; a step the trainer cannot answer now is retried. */
export const start = internalAction({
  args: { runId: v.string(), chain: v.optional(v.number()) },
  handler: async (ctx, { runId, chain }) => {
    const began = Date.now();
    const found = await ctx.runQuery(internal.training.get, { runId });
    if (!found || found.run.state !== "starting") return;
    const { run, session, trainer: cfg } = found;
    const sid = session._id;
    // Before each step: this chain still owns the run (and it is alive, for kick).
    const mine = (): Promise<boolean> => ctx.runMutation(internal.training.touch, { runId, chain });
    const goOn = (after: number) => ctx.scheduler.runAfter(after, internal.training.start, { runId, chain });
    if (!(await mine())) return;
    // Before the run is submitted, a cancel or a deletion stops it here, at no cost.
    const stopped = async () => {
      const now = await ctx.runQuery(internal.training.get, { runId });
      if (now && now.run.state === "starting" && (now.run.submitted || (!now.run.cancelRequested && now.session.state !== "deleting"))) return false;
      await ctx.runMutation(internal.training.failRun, { runId, state: "cancelled", code: "cancelled", message: "", keepReservation: false });
      return true;
    };
    let datasetSent = false;
    try {
      if (Date.now() > run.deadlineAt) {
        if (!run.submitted) throw new TrainerUnavailable("past the run's deadline");
        // Submitted, maybe started: never start it now. If the trainer has it, the poll stops it.
        const has = await trainer(cfg, "GET", `/v1/runs/${runId}`);
        if (has.status === 404 && errorCode(has.json) === "not_found") fail(504, "trainer_unreachable", "the trainer could not be reached");
        if (has.status !== 200) throw new TrainerUnavailable(`trainer answered ${has.status} for the run`);
        await record(ctx, runId, has.json);
        await ctx.scheduler.runAfter(0, internal.training.poll, { runId, chain });
        return;
      }
      if (!run.submitted) {
        if (await stopped()) return;
        if (session.dataset === "freezing") {
          let cursor: string | null = null;
          let count = 0;
          let pushed = 0;
          do {
            if (!(await mine())) return;
            const page: { count: number; pushed: number; cursor: string | null } = await ctx.runMutation(internal.training.freezePage, { sessionId: sid, cursor });
            count += page.count;
            pushed += page.pushed;
            cursor = page.cursor;
          } while (cursor);
          await ctx.runMutation(internal.training.endFreeze, { sessionId: sid, runId, count, pushed });
          if (count === 0) fail(409, "no_takes", "no approved take with text has arrived");
        }

        for (;;) {
          const batch = await ctx.runQuery(internal.training.unpushed, { sessionId: sid });
          if (batch.length === 0) break;
          if (await stopped()) return;
          if (Date.now() - began > ACTION_BUDGET_MS) {
            await goOn(0); // go on in a fresh action
            return;
          }
          if (!(await mine())) return;
          const { done, error } = await push(cfg, sid, batch);
          await ctx.runMutation(internal.training.markPushed, { runId, takeIds: done });
          if (error !== null) throw error instanceof Error ? error : new Error("a push failed");
        }

        // The dataset request can take minutes: it gets a fresh action, so it can wait that long.
        if (Date.now() - began > 60_000) {
          await goOn(0);
          return;
        }
        if (!(await mine())) return;
        if (!(await ctx.runMutation(internal.training.beforeSending, { runId, what: "dataset" }))) {
          await stopped();
          return;
        }
        const { body, ids } = await datasetBody(ctx, sid);
        datasetSent = true;
        const d = await trainer(cfg, "PUT", `/v1/sessions/${sid}/dataset`, body, { "Content-Type": "application/json" }, DATASET_TIMEOUT_MS);
        if (d.status >= 300) refused(d, "the dataset"); // e.g. too_few_takes; nothing was frozen
        await ctx.runMutation(internal.training.datasetAccepted, { sessionId: sid, ...sliceOf(d.json, sid, ids) });
        datasetSent = false;

        if (!(await mine())) return;
        if (!(await ctx.runMutation(internal.training.beforeSending, { runId, what: "run" }))) {
          await stopped();
          return;
        }
      }
      if (!(await mine())) return;
      const body = { format: 1, session_id: sid, base: run.base, name: run.name, max_seconds: run.maxSeconds };
      const r = await trainer(cfg, "PUT", `/v1/runs/${runId}`, JSON.stringify(body), { "Content-Type": "application/json" });
      if (r.status >= 300) {
        // A refusal starts nothing, but an earlier request (a lost reply, a step cut short) may have
        // started this run: the trainer says whether it has it before the run counts as failed.
        const has = await trainer(cfg, "GET", `/v1/runs/${runId}`);
        // Only the trainer saying it doesn't know the run means it never started; any other answer
        // (a wrong secret after a redeploy, …) is asked again, with the run still holding its place.
        if (has.status === 404 && errorCode(has.json) === "not_found") refused(r, "the run");
        if (has.status !== 200) throw new TrainerUnavailable(`trainer answered ${has.status} for the run`);
        await record(ctx, runId, has.json);
      } else await record(ctx, runId, r.json);
      await ctx.scheduler.runAfter(0, internal.training.poll, { runId, chain });
    } catch (e) {
      if (!(await mine())) return; // a newer chain has the run: it decides
      const known = errorOf(e);
      if (known) {
        await ctx.runMutation(internal.training.failRun, { runId, state: "failed", code: known.code, message: known.message, keepReservation: false, refusedDataset: datasetSent });
      } else if (Date.now() > run.deadlineAt && !(await ctx.runQuery(internal.training.get, { runId }))?.run.submitted) {
        // Never submitted: nothing can be running on the trainer, so it ends now and costs nothing. A
        // submitted run may have started without the reply reaching us: it is asked again until the
        // trainer answers, then polled, and the poll stops it at its deadline.
        await ctx.runMutation(internal.training.failRun, {
          runId,
          state: "failed",
          code: "trainer_unreachable",
          message: "the trainer could not be reached",
          keepReservation: false,
        });
      } else {
        console.warn(`run ${runId}: start step failed, retrying: ${(e as Error).message}`);
        await goOn(RETRY_MS);
      }
    }
  },
});

/** Checks the trainer's answer and records it. True once the run ended. */
async function record(ctx: ActionCtx, runId: string, json: unknown): Promise<boolean> {
  const r = parseRun(json, runId);
  if (!r) throw new TrainerUnavailable("the trainer's answer is not a format-1 run");
  const model = r.result
    ? { heldoutWer: r.result.heldout_wer, manifestJson: JSON.stringify(r.result.package.manifest), files: r.result.package.files }
    : undefined;
  return await ctx.runMutation(internal.training.applyRun, {
    runId,
    state: r.state,
    phase: r.phase,
    epoch: r.epoch,
    epochs: r.epochs,
    done: r.done,
    total: r.total,
    split: r.split,
    part: r.part,
    longLeftOut: r.long_left_out,
    step: r.step,
    steps: r.steps,
    loss: r.loss,
    gpuSeconds: r.gpu_seconds,
    error: r.error,
    model,
  });
}

/** Every 5 seconds while the trainer has the run: its state, and a cancel when one was asked for. */
export const poll = internalAction({
  args: { runId: v.string(), chain: v.optional(v.number()) },
  handler: async (ctx, { runId, chain }) => {
    const found = await ctx.runQuery(internal.training.get, { runId });
    if (!found || !TRAINER_STATES.some((s) => s === found.run.state)) return;
    const { run, trainer: cfg } = found;
    if (!(await ctx.runMutation(internal.training.touch, { runId, chain }))) return; // a newer chain polls it
    if (Date.now() > run.deadlineAt) {
      // R30's hard limit, held here too in case the trainer does not. The run keeps its reservation and
      // the one-run lock until the trainer says it ended (or doesn't know it); until then, ask again.
      const r = await trainer(cfg, "POST", `/v1/runs/${runId}/cancel`).catch(() => null);
      const ended = r && (r.status === 404 || (r.status === 200 && ENDED.some((x) => x === parseRun(r.json, runId)?.state)));
      if (ended) {
        await ctx.runMutation(internal.training.failRun, { runId, state: "failed", code: "time_limit", message: "the run passed its time limit", keepReservation: true });
        return;
      }
      console.warn(`run ${runId}: past its deadline, not stopped yet; asking again`);
      await ctx.scheduler.runAfter(POLL_MS, internal.training.poll, { runId, chain });
      return;
    }
    try {
      const r = run.cancelRequested ? await trainer(cfg, "POST", `/v1/runs/${runId}/cancel`) : await trainer(cfg, "GET", `/v1/runs/${runId}`);
      if (r.status === 404) {
        await ctx.runMutation(internal.training.failRun, {
          runId,
          state: "failed",
          code: "run_lost",
          message: "the trainer no longer knows this run",
          keepReservation: true,
        });
        return;
      }
      if (r.status >= 300) throw new TrainerUnavailable(`trainer answered ${r.status}`);
      if (await record(ctx, runId, r.json)) return;
    } catch (e) {
      console.warn(`run ${runId}: poll failed, retrying: ${(e as Error).message}`);
    }
    await ctx.scheduler.runAfter(POLL_MS, internal.training.poll, { runId, chain });
  },
});

/**
 * Every minute (crons.ts): restarts a start or poll chain that a restart cut, and a queue that stalled.
 * Only a chain surely gone is replaced (the leases above), and the new one owns the run from then on.
 * It also asks for the held-out takes of a frozen session that has none (`heldout`).
 */
export const kick = internalMutation({
  args: {},
  handler: async (ctx) => {
    const now = Date.now();
    for (const state of ACTIVE_RUN_STATES) {
      const runs = await ctx.db
        .query("runs")
        .withIndex("by_state", (q) => q.eq("state", state))
        .collect();
      for (const run of runs) {
        if (run.lastPollAt > now - (state === "starting" ? START_LEASE_MS : POLL_LEASE_MS)) continue;
        if (state === "waiting") {
          await ctx.db.patch(run._id, { lastPollAt: now });
          await startNext(ctx, run.sessionId);
        } else await newChain(ctx, run, state === "starting" ? internal.training.start : internal.training.poll);
      }
    }
    for (const state of ["open", "finished"] as const) {
      const sessions = await ctx.db
        .query("sessions")
        .withIndex("by_state", (q) => q.eq("state", state))
        .collect();
      for (const s of sessions) {
        if (s.dataset !== "frozen" || s.heldoutTakes !== undefined || (s.heldoutAskedAt ?? 0) > now - HELDOUT_RETRY_MS) continue;
        await ctx.db.patch(s._id, { heldoutAskedAt: now });
        await ctx.scheduler.runAfter(0, internal.training.heldout, { sessionId: s._id });
      }
    }
  },
});

/**
 * A session frozen before the held-out take IDs were kept: the trainer's frozen split, read only (GET
 * .../dataset), so asking can never freeze or write anything. Its answer is checked against the session's
 * dataset first. Only a trainer that has no frozen dataset for it (404 not_found) or refuses it (409)
 * leaves the session with none; anything else is asked again by `kick`.
 */
export const heldout = internalAction({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const cfg = await ctx.runQuery(internal.training.heldoutTrainer, { sessionId });
    if (!cfg) return;
    const d = await trainer(cfg, "GET", `/v1/sessions/${sessionId}/dataset`).catch(() => null);
    if (d?.status === 200) {
      const { heldout } = sliceOf(d.json, sessionId, (await datasetBody(ctx, sessionId)).ids);
      if (heldout) await ctx.runMutation(internal.training.heldoutKnown, { sessionId, heldout });
    } else if ((d?.status === 404 && errorCode(d.json) === "not_found") || d?.status === 409) {
      await ctx.runMutation(internal.training.heldoutKnown, { sessionId, heldout: [] });
    }
  },
});

/** The trainer to ask for a session's held-out takes, while it is frozen and they are unknown. */
export const heldoutTrainer = internalQuery({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const s = await ctx.db.get(sessionId);
    return s && s.state !== "deleting" && s.dataset === "frozen" && s.heldoutTakes === undefined ? await trainerConfig(ctx, s.userId) : null;
  },
});

export const heldoutKnown = internalMutation({
  args: { sessionId: v.id("sessions"), heldout: v.array(v.string()) },
  handler: async (ctx, { sessionId, heldout }) => {
    const s = await ctx.db.get(sessionId);
    if (s && s.state !== "deleting") await keepHeldout(ctx, s, heldout);
  },
});
