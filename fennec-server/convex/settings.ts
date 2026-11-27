// Settings (wireframes: settings.html): the Modal token and the trainer the server deploys with it,
// the monthly limit, the API key's ending and Replace, and the page's reading preferences.
//
// The token is stored here, used only by `deploy` and `remove`, and never returned by a query, put
// in a log, a scheduled function's arguments or an error. With it, the deployer container (docker/
// deployer.py) deploys the training code this server shipped with (`python -m fennec_trainer.deploy
// --app NAME`) under a name unique to this server, and the server keeps the endpoint's URL and its
// shared secret. When the shipped trainer's version differs from the deployed one, `ensureDeployed`
// (run by init on every start) deploys again. Without a token everything but training works (R8).
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc, Id } from "./_generated/dataModel";
import { action, type ActionCtx, internalAction, internalMutation, internalQuery, mutation, query, type QueryCtx } from "./_generated/server";
import { webUser } from "./auth";
import { ACTIVE_RUN_STATES } from "./deletion";
import { EXPIRY_MS, fail, monthOf, newSecret, notFound, sha256Hex } from "./lib";
import { trainerConfig } from "./trainer";

const TOKEN_ID = /^ak-[A-Za-z0-9]{10,64}$/;
const TOKEN_SECRET = /^as-[A-Za-z0-9]{10,64}$/;
const WATCH_MS = 10_000;
const MAX_LIMIT_CENTS = 1_000_000;

const modalOf = (ctx: QueryCtx, userId: Id<"users">) =>
  ctx.db
    .query("modal")
    .withIndex("by_user", (q) => q.eq("userId", userId))
    .first();

/**
 * One operation at a time: connecting, replacing and removing are refused while a deploy or a removal
 * runs, so a removal never forgets the token while a deploy may still create the app.
 */
function idle(m: Doc<"modal">) {
  if (m.state === "deploying") fail(409, "busy", "the training code is being deployed; try again in a moment");
  if (m.state === "removing") fail(409, "busy", "the Modal token is being removed; try again in a moment");
}

/**
 * Replacing or removing the token is refused while a run is going or a session has takes on Modal:
 * only that session's deletion removes them, and it needs the trainer it sent them to.
 */
async function refuseWhileOnModal(ctx: QueryCtx, userId: Id<"users">) {
  const sessions = await ctx.db
    .query("sessions")
    .withIndex("by_user", (q) => q.eq("userId", userId))
    .collect();
  for (const s of sessions) {
    const runs = await ctx.db
      .query("runs")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    if (runs.some((r) => ACTIVE_RUN_STATES.includes(r.state))) fail(409, "run_active", "a run is going; cancel it first");
    if (s.dataset !== "open" || runs.some((r) => r.startedAt !== null)) {
      fail(409, "session_on_modal", "this session has takes on Modal; finish or delete it first, which deletes them there");
    }
  }
}

// ---- what the page reads and writes ----------------------------------------------------------------

export const get = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const userId = await webUser(ctx, token);
    const user = (await ctx.db.get(userId)) ?? notFound("user");
    const m = await modalOf(ctx, userId);
    const spend = await ctx.db
      .query("spend")
      .withIndex("by_user_month", (q) => q.eq("userId", userId).eq("month", monthOf(Date.now())))
      .collect();
    return {
      modal: m && {
        state: m.state,
        tokenIdEnding: m.tokenId.slice(-4),
        trainerVersion: m.trainerVersion,
        error: m.error,
        appName: m.appName,
      },
      // Training works when this is true: a deployed trainer, or one set in .env for development.
      trainer: (await trainerConfig(ctx, userId)) !== null,
      trainerFromEnv: Boolean(process.env.TRAINER_URL && process.env.TRAINER_SECRET),
      keyEnding: user.keyEnding ?? null,
      monthlyLimitCents: user.monthlyLimitCents,
      spentThisMonthCents: spend.reduce((sum, r) => sum + (r.actualCents ?? r.reservedCents), 0),
      textSize: user.textSize ?? "m",
      slowPlayback: user.slowPlayback ?? false,
      budgetNoticeDismissed: user.budgetNoticeDismissed ?? false,
      expiryDays: EXPIRY_MS / 86_400_000,
    };
  },
});

export const userOf = internalQuery({
  args: { token: v.string() },
  handler: async (ctx, { token }) => await webUser(ctx, token),
});

/** Connect (or Replace): stores the token and deploys the trainer with it. */
export const connectModal = action({
  args: { token: v.string(), tokenId: v.string(), tokenSecret: v.string() },
  handler: async (ctx, { token, tokenId, tokenSecret }): Promise<null> => {
    const userId = await ctx.runQuery(internal.settings.userOf, { token });
    if (!TOKEN_ID.test(tokenId.trim()) || !TOKEN_SECRET.test(tokenSecret.trim())) {
      fail(400, "invalid", "a Modal token is an ID starting ak- and a secret starting as-");
    }
    // Made here once and kept: the app's name, unique to this server, and the trainer's shared secret.
    const appName = `fennec-${(await sha256Hex(newSecret(""))).slice(0, 10)}`;
    await ctx.runMutation(internal.settings.storeToken, { userId, tokenId: tokenId.trim(), tokenSecret: tokenSecret.trim(), appName, trainerSecret: newSecret("ft_") });
    return null;
  },
});

export const storeToken = internalMutation({
  args: { userId: v.id("users"), tokenId: v.string(), tokenSecret: v.string(), appName: v.string(), trainerSecret: v.string() },
  handler: async (ctx, { userId, tokenId, tokenSecret, appName, trainerSecret }) => {
    const m = await modalOf(ctx, userId);
    if (m) {
      idle(m);
      await refuseWhileOnModal(ctx, userId);
    }
    const op = (m?.op ?? 0) + 1;
    // A replaced token deploys the same app again; after a failed removal it finishes the removal instead.
    const state = m?.state === "remove_failed" ? ("removing" as const) : ("deploying" as const);
    const fields = { tokenId, tokenSecret, state, job: null, error: null, attempts: 0, op, updatedAt: Date.now() };
    if (m) await ctx.db.patch(m._id, fields);
    else await ctx.db.insert("modal", { userId, appName, trainerSecret, trainerUrl: null, trainerVersion: null, ...fields });
    await ctx.scheduler.runAfter(0, state === "removing" ? internal.settings.remove : internal.settings.deploy, { userId, op });
  },
});

/** Remove: refused while the trainer holds a session's data, which only the session's deletion removes. */
export const removeModal = mutation({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const userId = await webUser(ctx, token);
    const m = (await modalOf(ctx, userId)) ?? notFound("Modal token");
    idle(m);
    await refuseWhileOnModal(ctx, userId);
    const op = (m.op ?? 0) + 1;
    await ctx.db.patch(m._id, { state: "removing", job: null, error: null, attempts: 0, op, updatedAt: Date.now() });
    await ctx.scheduler.runAfter(0, internal.settings.remove, { userId, op });
  },
});

export const setMonthlyLimit = mutation({
  args: { token: v.string(), cents: v.number() },
  handler: async (ctx, { token, cents }) => {
    const userId = await webUser(ctx, token);
    if (!Number.isInteger(cents) || cents < 0 || cents > MAX_LIMIT_CENTS) fail(400, "invalid", "the limit is whole cents, from 0 to $10,000");
    await ctx.db.patch(userId, { monthlyLimitCents: cents });
  },
});

export const setPrefs = mutation({
  args: {
    token: v.string(),
    textSize: v.optional(v.union(v.literal("s"), v.literal("m"), v.literal("l"), v.literal("xl"))),
    slowPlayback: v.optional(v.boolean()),
    budgetNoticeDismissed: v.optional(v.boolean()),
  },
  handler: async (ctx, { token, ...prefs }) => {
    const userId = await webUser(ctx, token);
    await ctx.db.patch(userId, prefs);
  },
});

/**
 * Replace the key: a new one is shown once, here; the old key, every browser sign-in (this one too)
 * and every unused web link stop working. The page then says to open it from Fennec with the new key.
 * The sign-in is checked in the transaction that replaces the key (auth.setKey).
 */
export const replaceKey = action({
  args: { token: v.string() },
  handler: async (ctx, { token }): Promise<string> => {
    const key = newSecret("fk_");
    await ctx.runMutation(internal.auth.setKey, { hash: await sha256Hex(key), ending: key.slice(-4), signInHash: await sha256Hex(token) });
    return key;
  },
});

// ---- deploying, through the deployer container ------------------------------------------------------

type Job = { state: "running" | "done" | "failed"; url?: string; version?: string; error?: string };

async function deployer(method: "GET" | "POST", path: string, body?: unknown): Promise<{ status: number; json: Record<string, unknown> }> {
  const url = process.env.DEPLOYER_URL;
  const secret = process.env.DEPLOYER_SECRET;
  if (!url || !secret) throw new Error("the deployer is not configured");
  const r = await fetch(`${url}${path}`, {
    method,
    headers: { Authorization: `Bearer ${secret}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
    signal: AbortSignal.timeout(30_000),
  });
  return { status: r.status, json: (await r.json()) as Record<string, unknown> };
}

export const row = internalQuery({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => await modalOf(ctx, userId),
});

/** A step of operation `op`: it changes nothing once another operation began. */
export const update = internalMutation({
  args: {
    userId: v.id("users"),
    op: v.number(),
    patch: v.object({
      state: v.optional(v.literal("deployed")),
      job: v.optional(v.union(v.null(), v.string())),
      error: v.optional(v.union(v.null(), v.string())),
      trainerUrl: v.optional(v.string()),
      trainerVersion: v.optional(v.string()),
      attempts: v.optional(v.number()),
    }),
    forget: v.optional(v.boolean()),
  },
  handler: async (ctx, { userId, op, patch, forget }) => {
    const m = await modalOf(ctx, userId);
    if (!m || (m.op ?? 0) !== op) return;
    if (forget) await ctx.db.delete(m._id);
    else await ctx.db.patch(m._id, { ...patch, updatedAt: Date.now() });
  },
});

async function startJob(ctx: ActionCtx, userId: Id<"users">, op: number, action: "deploy" | "remove") {
  const m: Doc<"modal"> | null = await ctx.runQuery(internal.settings.row, { userId });
  if (!m || (m.op ?? 0) !== op || m.state !== (action === "deploy" ? "deploying" : "removing")) return;
  try {
    const r = await deployer("POST", "/jobs", { action, app: m.appName, token_id: m.tokenId, token_secret: m.tokenSecret, trainer_secret: m.trainerSecret });
    if (r.status !== 202 || typeof r.json.job !== "string") throw new Error(`the deployer answered ${r.status}`);
    await ctx.runMutation(internal.settings.update, { userId, op, patch: { job: r.json.job } });
    await ctx.scheduler.runAfter(WATCH_MS, internal.settings.watch, { userId, op });
  } catch (e) {
    await ctx.runMutation(internal.settings.jobFailed, { userId, op, error: (e as Error).message });
  }
}

const opArgs = { userId: v.id("users"), op: v.number() };

export const deploy = internalAction({
  args: opArgs,
  handler: async (ctx, { userId, op }) => await startJob(ctx, userId, op, "deploy"),
});

export const remove = internalAction({
  args: opArgs,
  handler: async (ctx, { userId, op }) => await startJob(ctx, userId, op, "remove"),
});

/** Follows the deployer's job until it is done. */
export const watch = internalAction({
  args: opArgs,
  handler: async (ctx, { userId, op }) => {
    const m = await ctx.runQuery(internal.settings.row, { userId });
    if (!m?.job || (m.op ?? 0) !== op || (m.state !== "deploying" && m.state !== "removing")) return;
    try {
      const r = await deployer("GET", `/jobs/${m.job}`);
      if (r.status === 404) throw new Error("the deployer restarted during the job");
      const job = r.json as Job;
      if (job.state === "running") {
        await ctx.scheduler.runAfter(WATCH_MS, internal.settings.watch, { userId, op });
      } else if (job.state === "failed") {
        await ctx.runMutation(internal.settings.jobFailed, { userId, op, error: job.error ?? `the ${m.state === "removing" ? "removal" : "deploy"} failed` });
      } else if (m.state === "removing") {
        // Only now, with Modal's app, Dict and volumes confirmed gone, is the token forgotten.
        await ctx.runMutation(internal.settings.update, { userId, op, patch: {}, forget: true });
      } else if (typeof job.url === "string" && /^https:\/\/[^\s]+$/.test(job.url) && typeof job.version === "string") {
        await ctx.runMutation(internal.settings.update, { userId, op, patch: { state: "deployed", job: null, error: null, trainerUrl: job.url, trainerVersion: job.version, attempts: 0 } });
      } else {
        throw new Error("the deployer gave no URL");
      }
    } catch (e) {
      await ctx.runMutation(internal.settings.jobFailed, { userId, op, error: (e as Error).message });
    }
  },
});

/**
 * A deploy or a removal that failed is tried again twice, a minute apart. Then a deploy shows its error;
 * a removal becomes `remove_failed` and keeps the token, so Remove (or a new token) can try again.
 */
export const jobFailed = internalMutation({
  args: { ...opArgs, error: v.string() },
  handler: async (ctx, { userId, op, error }) => {
    const m = await modalOf(ctx, userId);
    if (!m || (m.op ?? 0) !== op || (m.state !== "deploying" && m.state !== "removing")) return;
    console.warn(`modal ${m.state} failed: ${error.slice(0, 300)}`);
    const removing = m.state === "removing";
    const attempts = m.attempts + 1;
    if (attempts < 3) {
      await ctx.db.patch(m._id, { job: null, attempts, error: error.slice(0, 300), updatedAt: Date.now() });
      await ctx.scheduler.runAfter(60_000, removing ? internal.settings.remove : internal.settings.deploy, { userId, op });
    } else {
      await ctx.db.patch(m._id, { state: removing ? "remove_failed" : "failed", job: null, attempts, error: error.slice(0, 300), updatedAt: Date.now() });
    }
  },
});

export const all = internalQuery({
  args: {},
  handler: async (ctx) => (await ctx.db.query("modal").collect()).map((m) => ({ userId: m.userId, state: m.state, version: m.trainerVersion })),
});

export const redeploy = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const m = await modalOf(ctx, userId);
    if (!m || m.state === "deploying" || m.state === "removing" || m.state === "remove_failed") return;
    const op = (m.op ?? 0) + 1;
    await ctx.db.patch(m._id, { state: "deploying", job: null, attempts: 0, op, updatedAt: Date.now() });
    await ctx.scheduler.runAfter(0, internal.settings.deploy, { userId, op });
  },
});

/** On every start (init.sh): deploys again where the deployed trainer is not the one this server shipped. */
export const ensureDeployed = internalAction({
  args: {},
  handler: async (ctx): Promise<string> => {
    const r = await deployer("GET", "/version");
    const shipped = r.json.version;
    if (typeof shipped !== "string") throw new Error("the deployer did not say its version");
    let redeployed = 0;
    for (const m of await ctx.runQuery(internal.settings.all, {})) {
      if (m.state === "removing" || m.state === "remove_failed" || m.state === "deploying" || m.version === shipped) continue;
      await ctx.runMutation(internal.settings.redeploy, { userId: m.userId });
      redeployed++;
    }
    return `trainer ${shipped}; ${redeployed} deploy(s) started`;
  },
});

/** For GET /health: whether training can run (R8). */
export const connected = internalQuery({
  args: {},
  handler: async (ctx) => (await trainerConfig(ctx, null)) !== null,
});
