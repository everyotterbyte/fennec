// What the web page reads and writes (wireframes: review.html, session.html; planning/server/
// wireframes/REVIEW.md). Every call carries the page's sign-in token (auth.signIn) and reaches only
// that user's session; another user's IDs answer as unknown ones do.
import { paginationOptsValidator } from "convex/server";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc, Id } from "./_generated/dataModel";
import { action, internalQuery, mutation, query, type QueryCtx } from "./_generated/server";
import { webUser } from "./auth";
import { ACTIVE_RUN_STATES, finishSession, startDeletion } from "./deletion";
import { review } from "./flags";
import { audioKey, AUDIO_LINK_SECONDS, BASE_INFO, currentSession, EXPIRY_MS, fail, isBase, MAX_TEXT, notFound, ownSession } from "./lib";
import { answered, editable, recordUndo, undoStep, updateTake } from "./review";
import { view } from "./schema";
import { presign } from "./store";

const MAX_ANSWER = 500;
const SEARCH_LIMIT = 200;
const SEARCH_PAGE = 1000;

async function ownTakeById(ctx: QueryCtx, s: Doc<"sessions">, takeId: string): Promise<Doc<"takes">> {
  const id = ctx.db.normalizeId("takes", takeId);
  const t = id && (await ctx.db.get(id));
  if (!t || t.sessionId !== s._id || t.userId !== s.userId) return notFound("take");
  return t;
}

const row = (t: Doc<"takes">) => ({
  id: t._id,
  appId: t.appId,
  createdAt: t.createdAt,
  durationSeconds: t.durationSeconds,
  text: t.text,
  state: t.state,
  toCheck: t.toCheck, // the app's reason, "rewrote" or "recovered" (R11)
  secondLook: t.flagSecondLook,
  otherLanguage: t.flagLanguage,
  score: t.score,
  inPile: (t.toCheck !== null || t.flagSecondLook) && !t.lookedAt, // Left to look at
  lookedAt: t.lookedAt,
  reviewedBefore: t.reviewedBefore, // reviewed in an earlier session (R14)
  editedHere: t.editedHere,
  arrived: t.arrived,
});
export type Row = ReturnType<typeof row>;

// ---- the session, as every page's header and the Session page show it ------------------------------

/** The session for the page: counts for the filters and tabs, the deadline, what deletion waits for. */
export const session = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const s = await currentSession(ctx, await webUser(ctx, token));
    if (!s) return null;
    return {
      id: s._id,
      state: s.state,
      language: s.language,
      createdAt: s.createdAt,
      // Kept until (R23): three days after the last change; moves with every one.
      expiresAt: s.lastActivityAt + EXPIRY_MS,
      finishedAt: s.finishedAt ?? null,
      arriving: { sent: s.takesSent, arrived: s.arrived },
      // Counts for the whole session (REVIEW.md 1): `left` is the one pile, "Left to look at".
      counts: {
        all: s.takesSent,
        left: s.pileLeft,
        toReview: s.toReview,
        approved: s.approved,
        leftOut: s.leftOut,
        secondLook: s.secondLook,
        otherLanguage: s.otherLanguage,
      },
      lookedAt: { done: s.pileTotal - s.pileLeft, of: s.pileTotal },
      dataset: s.dataset,
      view: s.view ?? null,
      deleting:
        s.state === "deleting"
          ? { audio: s.deleted?.audio ?? false, trainer: s.deleted?.trainer ?? false, records: s.deleted?.records ?? false, retrying: (s.deleteAttempts ?? 0) > 0 }
          : null,
    };
  },
});

/** The Session page: what is not in Fennec yet, what is, and what Finish would stop. */
export const collect = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const s = await currentSession(ctx, await webUser(ctx, token));
    if (!s) return null;
    const pending = await ctx.db
      .query("changes")
      .withIndex("by_session_status_seq", (q) => q.eq("sessionId", s._id).eq("status", "pending"))
      .collect();
    const kinds = { text: new Set<string>(), leftOut: new Set<string>(), approved: new Set<string>() };
    for (const c of pending) {
      if (c.kind === "text") kinds.text.add(c.takeId);
      else if (c.kind === "use" && c.use === "left_out") kinds.leftOut.add(c.takeId);
      else kinds.approved.add(c.takeId);
    }
    const confirmed = await ctx.db
      .query("changes")
      .withIndex("by_session_status_seq", (q) => q.eq("sessionId", s._id).eq("status", "confirmed"))
      .collect();
    const models = await ctx.db
      .query("models")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    const runs = await ctx.db
      .query("runs")
      .withIndex("by_session", (q) => q.eq("sessionId", s._id))
      .collect();
    return {
      changes: {
        pending: pending.length,
        takes: new Set(pending.map((c) => c.takeId)).size,
        text: kinds.text.size,
        leftOut: kinds.leftOut.size,
        approved: kinds.approved.size,
        inFennec: new Set(confirmed.map((c) => c.takeId)).size,
      },
      models: models.map((m) => ({ id: m._id, runId: m.runId, base: m.base, label: isBase(m.base) ? BASE_INFO[m.base].label : m.base, name: m.name, createdAt: m.createdAt, bytes: m.files.reduce((n, f) => n + f.bytes, 0), inFennec: m.confirmed })),
      // Finish cancels these (REVIEW.md 18).
      runsGoing: runs.filter((r) => ACTIVE_RUN_STATES.includes(r.state)).map((r) => ({ id: r.runId, base: r.base, label: isBase(r.base) ? BASE_INFO[r.base].label : r.base, state: r.state })),
    };
  },
});

// ---- the table ------------------------------------------------------------------------------------

const filters = {
  sort: v.optional(v.union(v.literal("flags"), v.literal("state"), v.literal("length"), v.literal("date"))),
  order: v.optional(v.union(v.literal("asc"), v.literal("desc"))),
  filter: v.optional(v.union(v.literal("left"), v.literal("all"), v.literal("to_review"), v.literal("approved"), v.literal("left_out"))),
  secondLook: v.optional(v.boolean()),
  otherLanguage: v.optional(v.boolean()),
  from: v.optional(v.number()), // dates, ms since the epoch, inclusive
  to: v.optional(v.number()),
  minSeconds: v.optional(v.number()), // length, inclusive
  maxSeconds: v.optional(v.number()),
};

/**
 * Rows of the review table (R9), a page at a time, sorted on an index so a session of several
 * thousand takes reads only what a page needs. `flags` (the default) is To check first, then Second
 * look strongest first, then the rest newest first; the order rests on flags fixed at arrival, so an
 * answer never moves a row. Filters: the pile ("left", the default), a state, the two flags, a date
 * range and a length range. Text is not an index key (AGENTS.md), so text has no sort; `search`
 * finds text.
 */
export const takes = query({
  args: { token: v.string(), sessionId: v.optional(v.id("sessions")), paginationOpts: paginationOptsValidator, ...filters },
  handler: async (ctx, { token, sessionId, paginationOpts, ...f }) => {
    const userId = await webUser(ctx, token);
    // With the session's ID the page's rows never read the session itself, so an answer, which changes
    // the session's counts, re-runs only the page holding that take. Ownership is checked on the takes.
    const s = sessionId ? { _id: sessionId } : await currentSession(ctx, userId);
    if (!s) return { page: [] as Row[], isDone: true, continueCursor: "" };
    const order = f.order ?? (f.sort === "length" ? "asc" : "desc");
    const sort = f.sort ?? "flags";
    const state = f.filter && f.filter !== "all" && f.filter !== "left" ? f.filter : null;
    const sid = s._id;
    const base =
      sort === "date"
        ? ctx.db.query("takes").withIndex("by_session_created", (q) => {
            const e = q.eq("sessionId", sid);
            const lo = f.from !== undefined ? e.gte("createdMs", f.from) : e;
            return f.to !== undefined ? lo.lte("createdMs", f.to) : lo;
          })
        : sort === "length"
          ? ctx.db.query("takes").withIndex("by_session_duration", (q) => {
              const e = q.eq("sessionId", sid);
              const lo = f.minSeconds !== undefined ? e.gte("durationSeconds", f.minSeconds) : e;
              return f.maxSeconds !== undefined ? lo.lte("durationSeconds", f.maxSeconds) : lo;
            })
          : sort === "state"
            ? ctx.db.query("takes").withIndex("by_session_state", (q) => (state ? q.eq("sessionId", sid).eq("state", state) : q.eq("sessionId", sid)))
            : ctx.db.query("takes").withIndex("by_session_rank", (q) => q.eq("sessionId", sid));
    const page = await base
      .order(order)
      .filter((q) => {
        const all = [];
        if (state) all.push(q.eq(q.field("state"), state));
        if ((f.filter ?? "left") === "left") all.push(q.and(q.eq(q.field("lookedAt"), false), q.or(q.neq(q.field("toCheck"), null), q.eq(q.field("flagSecondLook"), true))));
        if (f.secondLook) all.push(q.eq(q.field("flagSecondLook"), true));
        if (f.otherLanguage) all.push(q.eq(q.field("flagLanguage"), true));
        if (f.from !== undefined) all.push(q.gte(q.field("createdMs"), f.from));
        if (f.to !== undefined) all.push(q.lte(q.field("createdMs"), f.to));
        if (f.minSeconds !== undefined) all.push(q.gte(q.field("durationSeconds"), f.minSeconds));
        if (f.maxSeconds !== undefined) all.push(q.lte(q.field("durationSeconds"), f.maxSeconds));
        return all.length > 0 ? q.and(...all) : q.eq(q.field("sessionId"), sid);
      })
      .paginate({ ...paginationOpts, numItems: Math.min(paginationOpts.numItems, 200) });
    if (page.page.some((t) => t.userId !== userId)) return { page: [] as Row[], isDone: true, continueCursor: "" }; // another user's: as unknown
    return { ...page, page: page.page.map(row) };
  },
});

/** One page of the search: up to SEARCH_PAGE takes in table order, and those whose text contains `needle`. */
export const searchPage = internalQuery({
  args: { token: v.string(), needle: v.string(), cursor: v.union(v.string(), v.null()), ...filters },
  handler: async (ctx, { token, needle, cursor, ...f }) => {
    const s = await currentSession(ctx, await webUser(ctx, token));
    if (!s) return { ids: [] as Id<"takes">[], cursor: null };
    const state = f.filter && f.filter !== "all" && f.filter !== "left" ? f.filter : null;
    const page = await ctx.db
      .query("takes")
      .withIndex("by_session_rank", (q) => q.eq("sessionId", s._id))
      .order("desc")
      .paginate({ cursor, numItems: SEARCH_PAGE });
    const ids: Id<"takes">[] = [];
    for (const t of page.page) {
      if (!t.text.toLowerCase().includes(needle)) continue;
      if ((state && t.state !== state) || ((f.filter ?? "left") === "left" && !row(t).inPile)) continue;
      if ((f.secondLook && !t.flagSecondLook) || (f.otherLanguage && !t.flagLanguage)) continue;
      if ((f.from !== undefined && t.createdMs < f.from) || (f.to !== undefined && t.createdMs > f.to)) continue;
      if ((f.minSeconds !== undefined && t.durationSeconds < f.minSeconds) || (f.maxSeconds !== undefined && t.durationSeconds > f.maxSeconds)) continue;
      ids.push(t._id);
    }
    return { ids, cursor: page.isDone ? null : page.continueCursor };
  },
});

/**
 * Search (`/`): takes whose text contains what was typed, case folded, with the table's filters, best
 * first, at most SEARCH_LIMIT. Text is never an index key (AGENTS.md), so this reads the session's takes
 * a page at a time, which a single query could not do for the largest sessions. The page then follows
 * the rows found with `rows`, which is reactive.
 */
export const search = action({
  args: { token: v.string(), text: v.string(), ...filters },
  handler: async (ctx, { token, text, ...f }): Promise<{ ids: Id<"takes">[]; more: boolean }> => {
    const needle = text.trim().toLowerCase();
    if (needle === "" || needle.length > 200) return { ids: [], more: false };
    const ids: Id<"takes">[] = [];
    let cursor: string | null = null;
    do {
      const page: { ids: Id<"takes">[]; cursor: string | null } = await ctx.runQuery(internal.web.searchPage, { token, needle, cursor, ...f });
      ids.push(...page.ids);
      cursor = page.cursor;
    } while (cursor !== null && ids.length <= SEARCH_LIMIT);
    return { ids: ids.slice(0, SEARCH_LIMIT), more: ids.length > SEARCH_LIMIT || cursor !== null };
  },
});

/** The rows of these takes, in this order (the search's), as the table shows them. */
export const rows = query({
  args: { token: v.string(), ids: v.array(v.string()) },
  handler: async (ctx, { token, ids }) => {
    const s = await currentSession(ctx, await webUser(ctx, token));
    if (!s || ids.length > SEARCH_LIMIT) return [] as Row[];
    const out: Row[] = [];
    for (const raw of ids) {
      const id = ctx.db.normalizeId("takes", raw);
      const t = id && (await ctx.db.get(id));
      if (t && t.sessionId === s._id && t.userId === s.userId) out.push(row(t)); // a withdrawn take is left out
    }
    return out;
  },
});

/**
 * One take beside the table: its text, what each model heard with its words wrong (a count of words,
 * REVIEW.md 6), and the disputed words with what the models heard instead, as offsets into the text
 * the page can mark (REVIEW.md 5). A place where models heard extra words has start = end.
 */
export const take = query({
  args: { token: v.string(), takeId: v.string() },
  handler: async (ctx, { token, takeId }) => {
    const s = (await currentSession(ctx, await webUser(ctx, token))) ?? notFound();
    const t = await ownTakeById(ctx, s, takeId);
    const heard = await ctx.db
      .query("heard")
      .withIndex("by_take", (q) => q.eq("takeId", t._id))
      .unique();
    const transcriptions = heard?.transcriptions ?? [];
    const r = review(t.text, transcriptions.map((x) => x.text));
    return {
      ...row(t),
      models: transcriptions.map((x, i) => ({ model: x.model, text: x.text, wordsWrong: t.flagLanguage ? null : r.wordsWrong[i] })),
      disputed: t.flagLanguage ? [] : r.disputed,
    };
  },
});

/** A short-lived link the page's player streams from the file store, with seeking (range requests). */
export const audioTarget = internalQuery({
  args: { token: v.string(), takeId: v.string() },
  handler: async (ctx, { token, takeId }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    const t = await ownTakeById(ctx, s, takeId);
    if (!t.arrived) return notFound("take");
    return audioKey(t);
  },
});

export const audioUrl = action({
  args: { token: v.string(), takeId: v.string() },
  handler: async (ctx, { token, takeId }): Promise<string> => {
    const key = await ctx.runQuery(internal.web.audioTarget, { token, takeId });
    return await presign("GET", key, AUDIO_LINK_SECONDS);
  },
});

// ---- answers, edits, undo ------------------------------------------------------------------------------

/**
 * Answers one take or many (R10): approve (also "Yes, it's right" and "It's right" on an approved take),
 * leave out, or back to to review. Every answer is one undo step, however many rows it covers.
 */
export const answer = mutation({
  args: { token: v.string(), takeIds: v.array(v.string()), answer: v.union(v.literal("approve"), v.literal("leave_out"), v.literal("to_review")) },
  handler: async (ctx, { token, takeIds, answer }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    editable(s);
    const ids = [...new Set(takeIds)];
    if (ids.length === 0 || ids.length > MAX_ANSWER) fail(400, "invalid", `answer 1 to ${MAX_ANSWER} takes at a time`);
    const takes: Doc<"takes">[] = [];
    for (const id of ids) takes.push(await ownTakeById(ctx, s, id));
    await recordUndo(ctx, s, takes);
    for (const t of takes) await updateTake(ctx, t, answered(answer));
    await ctx.db.patch(s._id, { lastActivityAt: Date.now() });
    return { answered: takes.length };
  },
});

/**
 * Save (and Save and approve): new text for one take; a fixed text has been looked at (R10, R15). A text
 * is never empty. Saving another text without approving it ends an earlier approval of the old text.
 * `from` is the take's text the editor showed when editing began: when the text changed since (the app
 * kept its own, another tab saved, Undo), the save is refused (`text_changed`) and changes nothing.
 */
export const saveText = mutation({
  args: { token: v.string(), takeId: v.string(), text: v.string(), from: v.string(), approve: v.boolean() },
  handler: async (ctx, { token, takeId, text, from, approve }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    editable(s);
    if (text.length > MAX_TEXT) fail(400, "invalid", "the text is too long");
    if (!/[^\s\p{Cf}]/u.test(text)) fail(400, "empty", "the text is empty");
    const t = await ownTakeById(ctx, s, takeId);
    if (t.text !== from) fail(409, "text_changed", "the text changed while you were editing");
    await recordUndo(ctx, s, [t]);
    const changed = text !== t.text ? { editedHere: true, reviewed: false } : {};
    await updateTake(ctx, t, { text, lookedAt: true, ...changed, ...(approve ? answered("approve") : {}) });
    await ctx.db.patch(s._id, { lastActivityAt: Date.now() });
  },
});

/** Undo, one step at a time: the takes of the newest answer or save go back as they were. */
export const undo = mutation({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    editable(s);
    const ids = await undoStep(ctx, s);
    if (ids === null) return null;
    await ctx.db.patch(s._id, { lastActivityAt: Date.now() });
    return ids; // the rows to return focus to
  },
});

/** Where the review page was, so it reopens there. Not activity: it moves no deadline. */
export const setView = mutation({
  args: { token: v.string(), view },
  handler: async (ctx, { token, view: next }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    if ((next.search?.length ?? 0) > 200) fail(400, "invalid", "the search is too long");
    await ctx.db.patch(s._id, { view: next });
  },
});

// ---- the session ---------------------------------------------------------------------------------

/** Finish (R22): read-only from now; deletion follows once Fennec has collected. `dropModels` are not wanted. */
export const finish = mutation({
  args: { token: v.string(), dropModels: v.array(v.string()) },
  handler: async (ctx, { token, dropModels }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    const ids = dropModels.map((m) => ctx.db.normalizeId("models", m) ?? notFound("model"));
    await finishSession(ctx, s, ids);
  },
});

/** Reopen: cancels Finish (REVIEW.md 19). */
export const reopen = mutation({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const s = await ownSession(ctx, await webUser(ctx, token), ["open", "finished"]);
    await ctx.db.patch(s._id, { state: "open", finishedAt: undefined, lastActivityAt: Date.now() });
  },
});

/** Delete now (R25): always available. */
export const deleteNow = mutation({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    const s = (await currentSession(ctx, await webUser(ctx, token))) ?? notFound();
    await startDeletion(ctx, s);
  },
});
