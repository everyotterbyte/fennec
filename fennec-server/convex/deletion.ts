// Deleting a session (R22..R26): Finish once everything is collected, Delete now, and the 3-day
// expiry. Writes stop first (state "deleting"); then the audio, the trainer's copy and the records go,
// retried until each part is confirmed gone. The session's own row goes last, and only once every
// upload link ever signed for it has expired, after a last look at the file store: a link issued
// before Delete could otherwise still write audio after the folder was found empty. An hourly sweep
// (`orphans`) removes any stored audio whose session no longer exists. Nothing here logs text.
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc, Id } from "./_generated/dataModel";
import { internalAction, internalMutation, internalQuery, type MutationCtx } from "./_generated/server";
import { EXPIRY_MS, IMPORT_MS, LINK_MARGIN_MS, sessionPrefix } from "./lib";
import { deleteObject, listKeys } from "./store";
import { trainer, trainerConfig } from "./trainer";
import { requestCancel } from "./training";

export const ACTIVE_RUN_STATES: readonly Doc<"runs">["state"][] = ["waiting", "starting", "queued", "running", "packaging"];
const PURGE_LEASE_MS = 5 * 60_000; // a withdrawn take's audio not confirmed gone by then is tried again

export async function activeRuns(ctx: MutationCtx, sessionId: Id<"sessions">) {
  const runs = await ctx.db
    .query("runs")
    .withIndex("by_session", (q) => q.eq("sessionId", sessionId))
    .collect();
  return runs.filter((r) => ACTIVE_RUN_STATES.includes(r.state));
}

export async function startDeletion(ctx: MutationCtx, s: Doc<"sessions">): Promise<void> {
  if (s.state === "deleting") return;
  await ctx.db.patch(s._id, { state: "deleting", deleteAttempts: 0, deleteNextAt: Date.now(), deleted: { audio: false, trainer: false } });
  for (const r of await activeRuns(ctx, s._id)) await requestCancel(ctx, r);
  await ctx.scheduler.runAfter(0, internal.deletion.run, { sessionId: s._id });
}

/** After Finish: delete once every change and model is confirmed and no run is still going. */
export async function maybeFinish(ctx: MutationCtx, sessionId: Id<"sessions">): Promise<void> {
  const s = await ctx.db.get(sessionId);
  if (!s || s.state !== "finished" || s.changesUnconfirmed > 0 || s.modelsUnconfirmed > 0) return;
  if ((await activeRuns(ctx, s._id)).length > 0) return;
  await startDeletion(ctx, s);
}

/**
 * Finish (R22): no more runs (any going are cancelled), the page becomes read-only, and deletion
 * follows once Fennec has collected everything. `dropModels`: models the user chose not to keep, so
 * deletion does not wait for them.
 */
export async function finishSession(ctx: MutationCtx, s: Doc<"sessions">, dropModels: Id<"models">[]): Promise<void> {
  if (s.state === "deleting") return;
  let unconfirmed = s.modelsUnconfirmed;
  for (const id of dropModels) {
    const m = await ctx.db.get(id);
    if (m && m.sessionId === s._id && !m.confirmed) {
      await ctx.db.patch(m._id, { confirmed: true });
      unconfirmed--;
    }
  }
  await ctx.db.patch(s._id, { state: "finished", finishedAt: s.finishedAt ?? Date.now(), lastActivityAt: Date.now(), modelsUnconfirmed: unconfirmed });
  for (const r of await activeRuns(ctx, s._id)) await requestCancel(ctx, r);
  await maybeFinish(ctx, s._id);
}

export const get = internalQuery({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const s = await ctx.db.get(sessionId);
    if (!s) return null;
    const runs = await ctx.db
      .query("runs")
      .withIndex("by_session", (q) => q.eq("sessionId", sessionId))
      .collect();
    return {
      session: s,
      // A run still being started (and not yet sent) may push takes; it sees "deleting" and stops.
      starting: runs.some((r) => r.state === "starting" && !r.submitted),
      // The trainer holds something of this session once a run began pushing to it.
      trained: s.dataset !== "open" || runs.some((r) => r.startedAt !== null),
      trainer: await trainerConfig(ctx, s.userId),
    };
  },
});

export const run = internalAction({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const found = await ctx.runQuery(internal.deletion.get, { sessionId });
    if (!found || found.session.state !== "deleting") return;
    const { session, starting, trained } = found;
    const prefix = sessionPrefix(session);
    try {
      if (starting) throw new Error("a run is still starting");

      // 1. The audio in the file store, then check that nothing is listed under the session.
      for (const key of await listKeys(prefix)) await deleteObject(key);
      if ((await listKeys(prefix)).length > 0) throw new Error("the file store still lists audio");
      await ctx.runMutation(internal.deletion.progress, { sessionId, part: "audio" });

      // 2. The trainer's copy: it stops the session's runs and deletes its volume, and answers deleted
      // only once Modal no longer finds it.
      if (trained) {
        const r = await trainer(found.trainer, "DELETE", `/v1/sessions/${sessionId}`);
        const deleted = r.status === 200 && typeof r.json === "object" && r.json !== null && "deleted" in r.json && r.json.deleted === true;
        if (!deleted) throw new Error(`trainer delete answered ${r.status}`);
      }
      await ctx.runMutation(internal.deletion.progress, { sessionId, part: "trainer" });

      // 3. The records, in batches.
      while (await ctx.runMutation(internal.deletion.deleteRecords, { sessionId })) {
        /* more to delete */
      }
      await ctx.runMutation(internal.deletion.progress, { sessionId, part: "records" });

      // 4. Once no upload link for the session can still write: a last look, then the session itself.
      const wait = (session.uploadLinksUntil ?? 0) + LINK_MARGIN_MS - Date.now();
      if (wait > 0) {
        await ctx.runMutation(internal.deletion.later, { sessionId, ms: wait });
        return;
      }
      for (const key of await listKeys(prefix)) await deleteObject(key);
      if ((await listKeys(prefix)).length > 0) throw new Error("the file store still lists audio");
      await ctx.runMutation(internal.deletion.deleteSession, { sessionId });
    } catch (e) {
      const reason = e instanceof Error ? e.message : "unknown";
      await ctx.runMutation(internal.deletion.retryLater, { sessionId, reason });
    }
  },
});

export const progress = internalMutation({
  args: { sessionId: v.id("sessions"), part: v.union(v.literal("audio"), v.literal("trainer"), v.literal("records")) },
  handler: async (ctx, { sessionId, part }) => {
    const s = await ctx.db.get(sessionId);
    if (s?.state === "deleting") await ctx.db.patch(s._id, { deleted: { audio: false, trainer: false, ...s.deleted, [part]: true } });
  },
});

const BATCH = 256;
const TABLES = ["changes", "undo", "heard", "takes", "models", "runs", "withdrawn"] as const;

/** Deletes up to BATCH records of the session (not the session itself); true while more remain. */
export const deleteRecords = internalMutation({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    let budget = BATCH;
    for (const table of TABLES) {
      if (budget === 0) return true;
      const rows =
        table === "takes"
          ? await ctx.db
              .query("takes")
              .withIndex("by_session_app", (q) => q.eq("sessionId", sessionId))
              .take(budget)
          : table === "undo"
            ? await ctx.db
                .query("undo")
                .withIndex("by_session_seq", (q) => q.eq("sessionId", sessionId))
                .take(budget)
            : await ctx.db
                .query(table)
                .withIndex("by_session", (q) => q.eq("sessionId", sessionId))
                .take(budget);
      for (const r of rows) {
        if ("runId" in r && table === "runs") {
          // A run that never reported its end keeps its whole reservation as its cost.
          const spend = await ctx.db
            .query("spend")
            .withIndex("by_run", (q) => q.eq("runId", r.runId))
            .unique();
          if (spend && spend.actualCents === null) await ctx.db.patch(spend._id, { actualCents: spend.reservedCents });
        }
        await ctx.db.delete(r._id);
      }
      budget -= rows.length;
    }
    return budget === 0;
  },
});

export const deleteSession = internalMutation({
  args: { sessionId: v.id("sessions") },
  handler: async (ctx, { sessionId }) => {
    const s = await ctx.db.get(sessionId);
    if (s?.state === "deleting") await ctx.db.delete(s._id);
  },
});

/** Not a failure: the session waits for its last upload links to expire. */
export const later = internalMutation({
  args: { sessionId: v.id("sessions"), ms: v.number() },
  handler: async (ctx, { sessionId, ms }) => {
    await ctx.db.patch(sessionId, { deleteNextAt: Date.now() + ms });
    await ctx.scheduler.runAfter(ms, internal.deletion.run, { sessionId });
  },
});

export const retryLater = internalMutation({
  args: { sessionId: v.id("sessions"), reason: v.string() },
  handler: async (ctx, { sessionId, reason }) => {
    const s = await ctx.db.get(sessionId);
    if (!s || s.state !== "deleting") return;
    const attempts = (s.deleteAttempts ?? 0) + 1;
    const delay = Math.min(10_000 * 2 ** Math.min(attempts, 6), 10 * 60_000);
    await ctx.db.patch(s._id, { deleteAttempts: attempts, deleteNextAt: Date.now() + delay, deleteReason: reason.slice(0, 200) });
    await ctx.scheduler.runAfter(delay, internal.deletion.run, { sessionId });
    console.warn(`session deletion attempt ${attempts} failed, retrying in ${delay / 1000} s: ${reason}`);
  },
});

/**
 * Every minute (crons.ts): expires sessions idle for 3 days (and deletes one whose manifest import was
 * lost), restarts a deletion whose retry was lost, deletes the audio of withdrawn takes once their
 * upload links have expired (again every 5 minutes until the store confirms it), and drops spent
 * sign-in links. `asOf` lets an admin test the expiry without waiting three days.
 */
export const sweep = internalMutation({
  args: { asOf: v.optional(v.number()) },
  handler: async (ctx, { asOf }) => {
    const now = asOf ?? Date.now();
    for (const state of ["open", "finished"] as const) {
      const sessions = await ctx.db
        .query("sessions")
        .withIndex("by_state", (q) => q.eq("state", state))
        .collect();
      for (const s of sessions) if (s.lastActivityAt + EXPIRY_MS <= now || (s.importing && s.createdAt + IMPORT_MS <= now)) await startDeletion(ctx, s);
    }
    const deleting = await ctx.db
      .query("sessions")
      .withIndex("by_state", (q) => q.eq("state", "deleting"))
      .collect();
    for (const s of deleting) {
      if ((s.deleteNextAt ?? 0) + 5 * 60_000 < Date.now()) {
        await ctx.db.patch(s._id, { deleteNextAt: Date.now() });
        await ctx.scheduler.runAfter(0, internal.deletion.run, { sessionId: s._id });
      }
    }
    const due = await ctx.db
      .query("withdrawn")
      .withIndex("by_next", (q) => q.lte("nextAt", Date.now()))
      .take(100);
    for (const w of due) {
      await ctx.db.patch(w._id, { nextAt: Date.now() + PURGE_LEASE_MS });
      await ctx.scheduler.runAfter(0, internal.deletion.purgeWithdrawn, { id: w._id });
    }
    for (const table of ["webLinks", "webSignIns"] as const) {
      for (const l of await ctx.db.query(table).collect()) if (l.expiresAt < Date.now()) await ctx.db.delete(l._id);
    }
  },
});

export const withdrawnRow = internalQuery({
  args: { id: v.id("withdrawn") },
  handler: async (ctx, { id }) => await ctx.db.get(id),
});

export const withdrawnGone = internalMutation({
  args: { id: v.id("withdrawn") },
  handler: async (ctx, { id }) => {
    if (await ctx.db.get(id)) await ctx.db.delete(id);
  },
});

/** A withdrawn take's audio: deleted, and its record with it once the store confirmed. A failure throws and is tried again. */
export const purgeWithdrawn = internalAction({
  args: { id: v.id("withdrawn") },
  handler: async (ctx, { id }) => {
    const w = await ctx.runQuery(internal.deletion.withdrawnRow, { id });
    if (!w) return;
    await deleteObject(w.key);
    await ctx.runMutation(internal.deletion.withdrawnGone, { id });
  },
});

/** Which of these `<user>/<session>/` folders still belong to a session. */
export const liveFolders = internalQuery({
  args: { folders: v.array(v.string()) },
  handler: async (ctx, { folders }) => {
    const live: string[] = [];
    for (const f of folders) {
      const [user, session] = f.split("/");
      const id = ctx.db.normalizeId("sessions", session);
      const s = id && (await ctx.db.get(id));
      if (s && s.userId === user) live.push(f);
    }
    return live;
  },
});

/** Every hour (crons.ts): deletes stored audio whose session no longer exists. */
export const orphans = internalAction({
  args: {},
  handler: async (ctx) => {
    const byFolder = new Map<string, string[]>();
    for (const key of await listKeys("")) {
      const folder = key.split("/").slice(0, 2).join("/");
      byFolder.set(folder, [...(byFolder.get(folder) ?? []), key]);
    }
    const live = new Set(await ctx.runQuery(internal.deletion.liveFolders, { folders: [...byFolder.keys()] }));
    let removed = 0;
    for (const [folder, keys] of byFolder) {
      if (live.has(folder)) continue;
      for (const key of keys) await deleteObject(key);
      removed += keys.length;
    }
    if (removed > 0) console.warn(`removed ${removed} stored audio files whose session no longer exists`);
    return removed;
  },
});
