// What the app's API (http.ts) reads and writes. Every function takes the user the key belongs to
// and reaches only that user's session; another user's IDs answer 404, as unknown ones do.
import { v } from "convex/values";
import type { Doc, Id } from "./_generated/dataModel";
import { internalMutation, internalQuery, type MutationCtx, type QueryCtx } from "./_generated/server";
import { finishSession, maybeFinish, startDeletion } from "./deletion";
import { otherLanguage, review, secondLook } from "./flags";
import { audioKey, currentSession, EXPIRY_MS, fail, iso, LINK_MARGIN_MS, notFound, ownSession, ownTake, UPLOAD_LINK_SECONDS, UPLOAD_LINKS_AHEAD_MS } from "./lib";
import { confirmChange, declineChange, takeCounts } from "./review";
import { trainerConfig } from "./trainer";

const touch = (ctx: MutationCtx, s: Doc<"sessions">) => ctx.db.patch(s._id, { lastActivityAt: Date.now() });

export async function sessionJson(ctx: QueryCtx, s: Doc<"sessions">) {
  const runs = await ctx.db
    .query("runs")
    .withIndex("by_session", (q) => q.eq("sessionId", s._id))
    .collect();
  return {
    format: 1,
    id: s._id,
    state: s.state,
    language: s.language,
    client_id: s.clientId ?? null,
    created_at: iso(s.createdAt),
    expires_at: iso(s.lastActivityAt + EXPIRY_MS),
    takes: { sent: s.takesSent, arrived: s.arrived, to_review: s.toReview, approved: s.approved, left_out: s.leftOut, left_to_look_at: s.pileLeft },
    changes_unconfirmed: s.changesUnconfirmed,
    runs: runs.map((r) => ({
      id: r.runId,
      base: r.base,
      name: r.name,
      state: r.state,
      step: r.step,
      steps: r.steps,
      loss: r.loss,
      error: r.error,
    })),
    models_unconfirmed: s.modelsUnconfirmed,
  };
}

export const session = internalQuery({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const s = await currentSession(ctx, userId);
    return s ? await sessionJson(ctx, s) : null;
  },
});

/**
 * Opens a session, `importing` until its last chunk of takes is stored. `existing` when the open session
 * was made by an earlier attempt with this client_id (its reply was lost), which is answered instead of
 * 409; while that attempt is still storing its takes, `409 importing` says to ask again.
 */
export const createSession = internalMutation({
  args: { userId: v.id("users"), language: v.string(), clientId: v.union(v.null(), v.string()), takesSent: v.number() },
  handler: async (ctx, { userId, language, clientId, takesSent }) => {
    const sessions = await ctx.db
      .query("sessions")
      .withIndex("by_user", (q) => q.eq("userId", userId))
      .collect();
    const current = sessions.find((s) => s.state !== "deleting"); // currentSession, with one still importing
    if (current && current.state === "open" && clientId !== null && current.clientId === clientId) {
      if (current.importing) fail(409, "importing", "this session's takes are still being stored; ask again in a moment");
      return { sessionId: current._id, existing: true };
    }
    if (current) fail(409, "session_exists", "a session is already open; finish or delete it first");
    const now = Date.now();
    const sessionId = await ctx.db.insert("sessions", {
      userId,
      state: "open",
      language,
      ...(clientId !== null ? { clientId } : {}),
      importing: true,
      createdAt: now,
      lastActivityAt: now,
      takesSent,
      arrived: 0,
      toReview: 0,
      approved: 0,
      leftOut: 0,
      approvedSeconds: 0,
      secondLook: 0,
      otherLanguage: 0,
      pileTotal: 0,
      pileLeft: 0,
      changesUnconfirmed: 0,
      modelsUnconfirmed: 0,
      nextChangeSeq: 1,
      nextUndoSeq: 1,
      dataset: "open",
    });
    return { sessionId, existing: false };
  },
});

const manifestTake = v.object({
  appId: v.string(),
  createdAt: v.string(),
  durationSeconds: v.number(),
  text: v.string(),
  textVersion: v.string(),
  state: v.union(v.literal("approved"), v.literal("to_review")),
  toCheck: v.union(v.null(), v.literal("rewrote"), v.literal("recovered")),
  reviewed: v.boolean(),
  transcriptions: v.array(v.object({ model: v.string(), text: v.string() })),
  audioBytes: v.number(),
  audioSha256: v.string(),
});

/**
 * One chunk of the manifest's takes (a manifest can be larger than one transaction may write). Each
 * take's flags are worked out here, once (flags.ts, R12..R14): a take reviewed in an earlier session is
 * not flagged; one in another language starts as left out. The `last` chunk ends the import: from then
 * on the session is there for every call.
 */
export const addTakes = internalMutation({
  args: { userId: v.id("users"), sessionId: v.id("sessions"), takes: v.array(manifestTake), last: v.boolean() },
  handler: async (ctx, { userId, sessionId, takes, last }) => {
    const s = await ctx.db.get(sessionId);
    if (!s || s.userId !== userId || s.state !== "open") return notFound();
    const sum = { toReview: 0, approved: 0, leftOut: 0, approvedSeconds: 0, pileLeft: 0, secondLook: 0, otherLanguage: 0 };
    for (const t of takes) {
      const dup = await ctx.db
        .query("takes")
        .withIndex("by_session_app", (q) => q.eq("sessionId", sessionId).eq("appId", t.appId))
        .first();
      if (dup) fail(400, "invalid", "two takes share an id");
      const { textVersion, transcriptions, ...rest } = t;
      const heard = transcriptions.map((x) => x.text);
      const flagLanguage = !t.reviewed && otherLanguage(s.language, t.text, heard);
      const reviewed = review(t.text, heard);
      const { score } = reviewed;
      // Marks against a text in another language would cover every word: those get no second look.
      const flagSecondLook = !t.reviewed && !flagLanguage && secondLook(reviewed);
      const tier = t.toCheck !== null ? 2 : flagSecondLook ? 1 : 0;
      const take = {
        ...rest,
        userId,
        sessionId,
        createdMs: Date.parse(t.createdAt),
        state: flagLanguage ? ("left_out" as const) : t.state,
        reviewedBefore: t.reviewed,
        lookedAt: false,
        editedHere: false,
        flagSecondLook,
        flagLanguage,
        score: tier > 0 ? score : 0, // the rest are ordered newest first
        tier,
        arrived: false,
        baseText: t.text,
        baseTextVersion: textVersion,
        baseTextSeq: 0,
        baseUse: t.state === "approved" ? ("training" as const) : null,
        baseUseSeq: 0,
        baseReviewedVersion: t.reviewed ? textVersion : null,
        inDataset: false,
        pushed: false,
      };
      const takeId = await ctx.db.insert("takes", take);
      await ctx.db.insert("heard", { userId, sessionId, takeId, transcriptions });
      const c = takeCounts(take);
      for (const k of ["toReview", "approved", "leftOut", "approvedSeconds", "pileLeft"] as const) sum[k] += c[k];
      if (flagSecondLook) sum.secondLook++;
      if (flagLanguage) sum.otherLanguage++;
    }
    await ctx.db.patch(s._id, {
      toReview: s.toReview + sum.toReview,
      approved: s.approved + sum.approved,
      leftOut: s.leftOut + sum.leftOut,
      approvedSeconds: s.approvedSeconds + sum.approvedSeconds,
      pileTotal: s.pileTotal + sum.pileLeft,
      pileLeft: s.pileLeft + sum.pileLeft,
      secondLook: s.secondLook + sum.secondLook,
      otherLanguage: s.otherLanguage + sum.otherLanguage,
      ...(last ? { importing: undefined } : {}),
    });
  },
});

/** A manifest that could not be stored whole is deleted again, so the app can simply send it again. */
export const abandon = internalMutation({
  args: { userId: v.id("users"), sessionId: v.id("sessions") },
  handler: async (ctx, { userId, sessionId }) => {
    const s = await ctx.db.get(sessionId);
    if (s && s.userId === userId) await startDeletion(ctx, s);
  },
});

/** Where the take's audio goes, for an upload link. Deletion waits until every such link expired. */
export const uploadTarget = internalMutation({
  args: { userId: v.id("users"), appId: v.string() },
  handler: async (ctx, { userId, appId }) => {
    const s = await ownSession(ctx, userId, ["open"]);
    const t = await ownTake(ctx, s, appId);
    if (t.arrived) fail(409, "arrived", "this take's audio has arrived already");
    // The session records a time past which no link signed for it works, a minute ahead, so the app's parallel
    // uploads write it about once a minute rather than all at once (each write makes the others' conflict).
    const until = Date.now() + UPLOAD_LINK_SECONDS * 1000;
    if ((s.uploadLinksUntil ?? 0) < until) await ctx.db.patch(s._id, { lastActivityAt: Date.now(), uploadLinksUntil: until + UPLOAD_LINKS_AHEAD_MS });
    return { key: audioKey(t), sha256: t.audioSha256, bytes: t.audioBytes, arrived: t.arrived };
  },
});

export const uploadState = internalQuery({
  args: { userId: v.id("users"), appId: v.string() },
  handler: async (ctx, { userId, appId }) => {
    const s = await ownSession(ctx, userId, ["open"]);
    const t = await ownTake(ctx, s, appId);
    return { key: audioKey(t), sha256: t.audioSha256, bytes: t.audioBytes, arrived: t.arrived };
  },
});

export const markArrived = internalMutation({
  args: { userId: v.id("users"), appId: v.string() },
  handler: async (ctx, { userId, appId }) => {
    const s = await ownSession(ctx, userId, ["open"]);
    const t = await ownTake(ctx, s, appId);
    if (t.arrived) return await touch(ctx, s);
    await ctx.db.patch(t._id, { arrived: true });
    await ctx.db.patch(s._id, { arrived: s.arrived + 1, lastActivityAt: Date.now() });
  },
});

/** Opening the page counts as activity for an open or finished session. With none, the page opens on Settings. */
export const webLinkUser = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const s = await currentSession(ctx, userId);
    if (s && s.state !== "deleting") await touch(ctx, s);
  },
});

export const changes = internalQuery({
  args: { userId: v.id("users"), after: v.number(), limit: v.number() },
  handler: async (ctx, { userId, after, limit }) => {
    const s = await ownSession(ctx, userId, ["open", "finished"]);
    const rows = await ctx.db
      .query("changes")
      .withIndex("by_session_status_seq", (q) => q.eq("sessionId", s._id).eq("status", "pending").gt("seq", after))
      .take(limit);
    const changes = [];
    for (const c of rows) {
      const t = await ctx.db.get(c.takeId);
      if (!t) continue;
      changes.push({
        id: c._id,
        take_id: t.appId,
        base_text_version: c.baseTextVersion,
        kind: c.kind,
        ...(c.text !== undefined ? { text: c.text } : {}),
        ...(c.use !== undefined ? { use: c.use } : {}),
        ...(c.kind === "reviewed" ? { text_change_id: c.textChangeId ?? null } : {}),
        at: iso(c.at),
      });
    }
    return { format: 1, changes, cursor: String(rows.at(-1)?.seq ?? after) };
  },
});

const confirmation = v.union(
  v.object({ id: v.string(), outcome: v.literal("applied") }),
  v.object({ id: v.string(), outcome: v.literal("declined"), text: v.string(), textVersion: v.string() }),
);

/** The app saved these changes (applied) or kept its own text instead (declined), in the order given. */
export const confirmChanges = internalMutation({
  args: { userId: v.id("users"), confirmed: v.array(confirmation) },
  handler: async (ctx, { userId, confirmed }) => {
    const s = await ownSession(ctx, userId, ["open", "finished"]);
    // Every ID is checked before any is applied: one unknown ID changes nothing.
    for (const c of confirmed) {
      const id = ctx.db.normalizeId("changes", c.id);
      const found = id && (await ctx.db.get(id));
      if (!found || found.sessionId !== s._id || found.userId !== userId) return notFound("change");
    }
    for (const c of confirmed) {
      const id = ctx.db.normalizeId("changes", c.id);
      const fresh = id && (await ctx.db.get(id)); // an earlier confirmation in this request may have moved it
      if (!fresh) continue;
      if (c.outcome === "applied") await confirmChange(ctx, fresh);
      else await declineChange(ctx, fresh, c.text, c.textVersion);
    }
    await touch(ctx, s);
    await maybeFinish(ctx, s._id);
    return { format: 1, confirmed: confirmed.length };
  },
});

/**
 * Withdraws a take: the dictation was deleted in the app. Its record, what the models heard and its
 * changes go; the session's counts follow, so Go no longer waits for it. Refused once a run began
 * fixing the takes for training (R18). Answers the audio's key, which the caller deletes at once; a
 * `withdrawn` record has it deleted again once the session's upload links have expired, since an upload
 * through one of them can still land after that first delete (deletion.ts, `sweep`).
 */
export const withdrawTake = internalMutation({
  args: { userId: v.id("users"), appId: v.string() },
  handler: async (ctx, { userId, appId }) => {
    const s = await ownSession(ctx, userId, ["open", "finished"]);
    const t = await ownTake(ctx, s, appId);
    if (s.dataset !== "open") fail(409, "dataset_frozen", "the takes for training are fixed; this take can no longer be withdrawn");
    const c = takeCounts(t);
    let pending = 0;
    const changes = await ctx.db
      .query("changes")
      .withIndex("by_take_kind_status", (q) => q.eq("takeId", t._id))
      .collect();
    for (const ch of changes) {
      if (ch.status === "pending") pending++;
      await ctx.db.delete(ch._id);
    }
    const heard = await ctx.db
      .query("heard")
      .withIndex("by_take", (q) => q.eq("takeId", t._id))
      .collect();
    for (const h of heard) await ctx.db.delete(h._id);
    await ctx.db.delete(t._id);
    const nextAt = Math.max(Date.now(), s.uploadLinksUntil ?? 0) + LINK_MARGIN_MS;
    await ctx.db.insert("withdrawn", { userId, sessionId: s._id, key: audioKey(t), nextAt });
    await ctx.db.patch(s._id, {
      takesSent: s.takesSent - 1,
      arrived: s.arrived - (t.arrived ? 1 : 0),
      toReview: s.toReview - c.toReview,
      approved: s.approved - c.approved,
      leftOut: s.leftOut - c.leftOut,
      approvedSeconds: Math.max(0, s.approvedSeconds - c.approvedSeconds),
      pileTotal: s.pileTotal - (t.toCheck !== null || t.flagSecondLook ? 1 : 0),
      pileLeft: s.pileLeft - c.pileLeft,
      secondLook: s.secondLook - (t.flagSecondLook ? 1 : 0),
      otherLanguage: s.otherLanguage - (t.flagLanguage ? 1 : 0),
      changesUnconfirmed: s.changesUnconfirmed - pending,
      lastActivityAt: Date.now(),
    });
    await maybeFinish(ctx, s._id);
    return audioKey(t);
  },
});

function modelJson(m: Doc<"models">, heldout: string[] | null) {
  return {
    id: m._id,
    run_id: m.runId,
    name: m.name,
    base: m.base,
    heldout_wer: m.heldoutWer,
    created_at: iso(m.createdAt),
    confirmed: m.confirmed,
    heldout_takes: heldout,
    package: { manifest: JSON.parse(m.manifestJson) as unknown, files: m.files },
  };
}

export const models = internalQuery({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const s = await ownSession(ctx, userId, ["open", "finished"]);
    const models = await ctx.db
      .query("models")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    return { format: 1, models: models.map((m) => modelJson(m, s.heldoutTakes ?? null)) };
  },
});

async function ownModel(ctx: QueryCtx, userId: Id<"users">, raw: string) {
  const s = await ownSession(ctx, userId, ["open", "finished"]);
  const id = ctx.db.normalizeId("models", raw);
  const m = id && (await ctx.db.get(id));
  if (!m || m.sessionId !== s._id || m.userId !== userId) return notFound("model");
  return { s, m };
}

export const modelRun = internalQuery({
  args: { userId: v.id("users"), modelId: v.string() },
  handler: async (ctx, { userId, modelId }) => ({ runId: (await ownModel(ctx, userId, modelId)).m.runId, cfg: await trainerConfig(ctx, userId) }),
});

/** The app needs nothing more of this model: it imported it, or the user chose not to. */
export const confirmModel = internalMutation({
  args: { userId: v.id("users"), modelId: v.string() },
  handler: async (ctx, { userId, modelId }) => {
    const { s, m } = await ownModel(ctx, userId, modelId);
    if (!m.confirmed) {
      await ctx.db.patch(m._id, { confirmed: true });
      await ctx.db.patch(s._id, { modelsUnconfirmed: s.modelsUnconfirmed - 1 });
    }
    await touch(ctx, s);
    await maybeFinish(ctx, s._id);
  },
});

export const finish = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const s = await ownSession(ctx, userId, ["open", "finished"]);
    await finishSession(ctx, s, []);
    const after = await ctx.db.get(s._id);
    return after ? await sessionJson(ctx, after) : null;
  },
});

export const deleteNow = internalMutation({
  args: { userId: v.id("users") },
  handler: async (ctx, { userId }) => {
    const s = await currentSession(ctx, userId);
    if (!s) return notFound();
    await startDeletion(ctx, s);
  },
});
