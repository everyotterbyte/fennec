// Review state of a take, and the changes the app pulls back (R10, R14..R17).
//
// A take holds what the app is known to have (base*) and what the web has now. After every web edit
// and every confirmation, `syncChanges` makes the pending changes say exactly the difference:
// at most one pending change of each kind per take, recorded against the base text version.
// `updateTake` is the one way a take's review fields change: it keeps the session's counters in step.
import type { Doc, Id } from "./_generated/dataModel";
import type { MutationCtx } from "./_generated/server";
import { fail } from "./lib";

type Kind = Doc<"changes">["kind"];
type Wanted = { text?: string; use?: "training" | "left_out"; textChangeId?: Id<"changes"> | null } | null;
export type Answer = "approve" | "leave_out" | "to_review";
type ReviewFields = Pick<Doc<"takes">, "state" | "text" | "lookedAt" | "reviewed" | "editedHere">;

const UNDO_STEPS = 100;

const useOf = (state: Doc<"takes">["state"]) => (state === "approved" ? "training" : state === "left_out" ? "left_out" : null);

/**
 * The change of each kind the app still needs, or null when it already has that. A reviewed change names
 * the pending text change whose text was approved (`textChange`), or null when that is the app's own text.
 */
function wanted(t: Doc<"takes">, kind: Kind, textChange: Id<"changes"> | null): Wanted {
  if (kind === "text") return t.text !== t.baseText ? { text: t.text } : null;
  if (kind === "use") {
    // A take set aside for its language (R12) is the server's suggestion, not the user's answer:
    // the app hears about it only once the user looked at the take.
    if (t.flagLanguage && !t.lookedAt) return null;
    const u = useOf(t.state);
    return u !== null && u !== t.baseUse ? { use: u } : null;
  }
  // The version approved: the pending text change's, else the app's own. The app has that review only when
  // its last confirmed review was of that very version.
  return t.reviewed && (textChange ?? t.baseTextVersion) !== t.baseReviewedVersion ? { textChangeId: textChange } : null;
}

export async function syncChanges(ctx: MutationCtx, takeId: Id<"takes">): Promise<void> {
  const t = await ctx.db.get(takeId);
  if (!t) return;
  const s = await ctx.db.get(t.sessionId);
  if (!s) return;
  let { nextChangeSeq, changesUnconfirmed } = s;
  let textChange: Id<"changes"> | null = null; // the pending text change, once the text kind is done
  for (const kind of ["text", "use", "reviewed"] as const) {
    const want = wanted(t, kind, textChange);
    const pending = await ctx.db
      .query("changes")
      .withIndex("by_take_kind_status", (q) => q.eq("takeId", t._id).eq("kind", kind).eq("status", "pending"))
      .unique();
    const same =
      pending &&
      want &&
      pending.text === want.text &&
      pending.use === want.use &&
      (pending.textChangeId ?? null) === (want.textChangeId ?? null) &&
      pending.baseTextVersion === t.baseTextVersion;
    if (same) {
      if (kind === "text") textChange = pending._id;
      continue;
    }
    if (pending) {
      await ctx.db.patch(pending._id, { status: "superseded" });
      changesUnconfirmed--;
    }
    if (want) {
      const id = await ctx.db.insert("changes", {
        userId: t.userId,
        sessionId: t.sessionId,
        takeId: t._id,
        seq: nextChangeSeq++,
        kind,
        baseTextVersion: t.baseTextVersion,
        ...want,
        at: Date.now(),
        status: "pending",
      });
      changesUnconfirmed++;
      if (kind === "text") textChange = id;
    }
  }
  await ctx.db.patch(s._id, { nextChangeSeq, changesUnconfirmed });
}

/** What a take adds to the session's counters. */
function counts(t: Pick<Doc<"takes">, "state" | "durationSeconds" | "lookedAt" | "toCheck" | "flagSecondLook">) {
  return {
    toReview: t.state === "to_review" ? 1 : 0,
    approved: t.state === "approved" ? 1 : 0,
    leftOut: t.state === "left_out" ? 1 : 0,
    approvedSeconds: t.state === "approved" ? t.durationSeconds : 0,
    pileLeft: (t.toCheck !== null || t.flagSecondLook) && !t.lookedAt ? 1 : 0,
  };
}
export const takeCounts = counts;

/** Changes a take's review fields, keeps the session's counters in step, and the changes for the app. */
export async function updateTake(ctx: MutationCtx, take: Doc<"takes">, patch: Partial<ReviewFields>): Promise<void> {
  const after = { ...take, ...patch };
  const changed = (Object.keys(patch) as (keyof ReviewFields)[]).filter((k) => patch[k] !== take[k]);
  if (changed.length === 0) return;
  const s = await ctx.db.get(take.sessionId);
  if (!s) return;
  const a = counts(take);
  const b = counts(after);
  await ctx.db.patch(s._id, {
    toReview: s.toReview + b.toReview - a.toReview,
    approved: s.approved + b.approved - a.approved,
    leftOut: s.leftOut + b.leftOut - a.leftOut,
    approvedSeconds: Math.max(0, s.approvedSeconds + b.approvedSeconds - a.approvedSeconds),
    pileLeft: s.pileLeft + b.pileLeft - a.pileLeft,
  });
  await ctx.db.patch(take._id, Object.fromEntries(changed.map((k) => [k, patch[k]])));
  await syncChanges(ctx, take._id);
}

/** What an answer sets. Approving is the user's review (R14); back to review undoes the looking. */
export function answered(answer: Answer): Partial<ReviewFields> {
  if (answer === "approve") return { state: "approved", reviewed: true, lookedAt: true };
  if (answer === "leave_out") return { state: "left_out", lookedAt: true };
  return { state: "to_review", reviewed: false, lookedAt: false };
}

/** Refuses an edit while the first run marks its dataset (seconds) or the session is not open. */
export function editable(s: Doc<"sessions">): void {
  if (s.state !== "open") fail(409, s.state === "deleting" ? "deleting" : "finished", `the session is ${s.state}`);
  if (s.dataset === "freezing") fail(409, "freezing", "the takes for training are being fixed; try again in a moment");
}

/** One undo step for these takes as they are now, keeping only the newest UNDO_STEPS. */
export async function recordUndo(ctx: MutationCtx, s: Doc<"sessions">, takes: Doc<"takes">[]): Promise<void> {
  const seq = s.nextUndoSeq;
  await ctx.db.insert("undo", {
    userId: s.userId,
    sessionId: s._id,
    seq,
    takes: takes.map((t) => ({ takeId: t._id, state: t.state, text: t.text, lookedAt: t.lookedAt, reviewed: t.reviewed, editedHere: t.editedHere })),
  });
  await ctx.db.patch(s._id, { nextUndoSeq: seq + 1 });
  const old = await ctx.db
    .query("undo")
    .withIndex("by_session_seq", (q) => q.eq("sessionId", s._id).lte("seq", seq - UNDO_STEPS))
    .take(10);
  for (const u of old) await ctx.db.delete(u._id);
}

/** Undoes the newest step: every take in it goes back as it was. Null when there is nothing to undo. */
export async function undoStep(ctx: MutationCtx, s: Doc<"sessions">): Promise<Id<"takes">[] | null> {
  const last = await ctx.db
    .query("undo")
    .withIndex("by_session_seq", (q) => q.eq("sessionId", s._id))
    .order("desc")
    .first();
  if (!last) return null;
  for (const { takeId, ...before } of last.takes) {
    const t = await ctx.db.get(takeId);
    if (t) await updateTake(ctx, t, before);
  }
  await ctx.db.delete(last._id);
  return last.takes.map((t) => t.takeId);
}

/** The app saved this change (`applied`). Confirming twice is a no-op; a superseded change still moves the base. */
export async function confirmChange(ctx: MutationCtx, c: Doc<"changes">): Promise<void> {
  if (c.status === "confirmed") return;
  await ctx.db.patch(c._id, { status: "confirmed" });
  if (c.status === "pending") {
    const s = await ctx.db.get(c.sessionId);
    if (s) await ctx.db.patch(s._id, { changesUnconfirmed: s.changesUnconfirmed - 1 });
  }
  const t = await ctx.db.get(c.takeId);
  if (!t) return;
  if (c.kind === "text" && c.text !== undefined && c.seq > t.baseTextSeq) {
    // The app made a new final from this change; later changes are recorded against it.
    await ctx.db.patch(t._id, { baseText: c.text, baseTextVersion: c._id, baseTextSeq: c.seq });
  } else if (c.kind === "use" && c.use !== undefined && c.seq > t.baseUseSeq) {
    await ctx.db.patch(t._id, { baseUse: c.use, baseUseSeq: c.seq });
  } else if (c.kind === "reviewed") {
    await ctx.db.patch(t._id, { baseReviewedVersion: c.textChangeId ?? c.baseTextVersion });
  }
  await syncChanges(ctx, t._id);
}

/**
 * The app kept its own text (`declined`): its text had changed since it was sent (R17). Its text and
 * version become the base, and, while the declined change was still the web's newest, the take's text
 * too: the change is dropped and the take is to be looked at again. When a newer web edit replaced the
 * declined change, that edit stays and is recorded against the app's version. Repeating is a no-op.
 */
export async function declineChange(ctx: MutationCtx, c: Doc<"changes">, text: string, textVersion: string): Promise<void> {
  if (c.status === "confirmed") return;
  await ctx.db.patch(c._id, { status: "confirmed" });
  const t = await ctx.db.get(c.takeId);
  if (c.status === "pending") {
    const s = await ctx.db.get(c.sessionId);
    if (s) await ctx.db.patch(s._id, { changesUnconfirmed: s.changesUnconfirmed - 1 });
  }
  if (!t) return;
  if (c.seq > t.baseTextSeq) await ctx.db.patch(t._id, { baseText: text, baseTextVersion: textVersion, baseTextSeq: c.seq });
  const fresh = await ctx.db.get(t._id);
  if (!fresh) return;
  if (c.status === "pending") await updateTake(ctx, fresh, { text, editedHere: false, lookedAt: false, reviewed: false });
  await syncChanges(ctx, t._id);
}
