// Keys and the web sign-in (R2, R3). Every secret is 256 random bits made in an action (queries and
// mutations get seeded randomness), and only its SHA-256 is stored. A lookup by that hash compares
// hashes of high-entropy secrets, so it leaks nothing an attacker can use; no secret is ever compared
// as typed.
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { action, type ActionCtx, internalMutation, internalQuery, type QueryCtx } from "./_generated/server";
import { DEFAULT_MONTHLY_LIMIT_CENTS, fail, newSecret, sha256Hex, WEB_LINK_MS, WEB_SIGN_IN_MS } from "./lib";

const TOKEN = /^[A-Za-z0-9_-]{20,100}$/;

export const userByKey = internalQuery({
  args: { hash: v.string() },
  handler: async (ctx, { hash }) => {
    const k = await ctx.db
      .query("keys")
      .withIndex("by_hash", (q) => q.eq("hash", hash))
      .unique();
    return k?.userId ?? null;
  },
});

/** The user a key belongs to, or null. */
export async function keyUser(ctx: Pick<ActionCtx, "runQuery">, key: string): Promise<Id<"users"> | null> {
  if (!TOKEN.test(key)) return null;
  return await ctx.runQuery(internal.auth.userByKey, { hash: await sha256Hex(key) });
}

/** The user a web sign-in belongs to; 401 when it is unknown or past its time. */
export async function webUser(ctx: QueryCtx, token: string): Promise<Id<"users">> {
  if (!TOKEN.test(token)) return fail(401, "signed_out", "sign in again from the app");
  const hash = await sha256Hex(token);
  const s = await ctx.db
    .query("webSignIns")
    .withIndex("by_hash", (q) => q.eq("hash", hash))
    .unique();
  if (!s || s.expiresAt < Date.now()) return fail(401, "signed_out", "sign in again from the app");
  return s.userId;
}

/**
 * A one-time link, asked for with the key whose hash is `keyHash`. The key is checked again here, in the
 * transaction that writes the link: a key replaced since the request was let in makes no link.
 */
export const addWebLink = internalMutation({
  args: { userId: v.id("users"), keyHash: v.string(), hash: v.string() },
  handler: async (ctx, { userId, keyHash, hash }) => {
    const key = await ctx.db
      .query("keys")
      .withIndex("by_hash", (q) => q.eq("hash", keyHash))
      .unique();
    if (key?.userId !== userId) fail(401, "unauthorized", "a valid key is needed");
    const expiresAt = Date.now() + WEB_LINK_MS;
    await ctx.db.insert("webLinks", { userId, hash, expiresAt });
    return expiresAt;
  },
});

export const redeemLink = internalMutation({
  args: { linkHash: v.string(), signInHash: v.string() },
  handler: async (ctx, { linkHash, signInHash }) => {
    const link = await ctx.db
      .query("webLinks")
      .withIndex("by_hash", (q) => q.eq("hash", linkHash))
      .unique();
    if (!link) return false;
    await ctx.db.delete(link._id); // valid once, even when it is too late
    if (link.expiresAt < Date.now()) return false;
    await ctx.db.insert("webSignIns", { userId: link.userId, hash: signInHash, expiresAt: Date.now() + WEB_SIGN_IN_MS });
    return true;
  },
});

/** The page trades the app's one-time link for a sign-in that lasts the working day. */
export const signIn = action({
  args: { link: v.string() },
  handler: async (ctx, { link }): Promise<string> => {
    if (!TOKEN.test(link)) return fail(401, "link_invalid", "this link is not valid; open the page from the app again");
    const token = newSecret("fw_");
    const ok = await ctx.runMutation(internal.auth.redeemLink, { linkHash: await sha256Hex(link), signInHash: await sha256Hex(token) });
    if (!ok) return fail(401, "link_invalid", "this link was used or is too old; open the page from the app again");
    return token;
  },
});

/**
 * First run and key replacement (`docker compose run --rm init key`, or Replace in Settings): the
 * single user, and its one key. Replacing the key signs out every browser and voids every unused web
 * link, since they were reached through the old key. From Settings, `signInHash` is the page's sign-in,
 * checked here, in the transaction that replaces the key: of two replacements at once only the first
 * writes a key, since it ends the sign-in the second carries.
 */
export const setKey = internalMutation({
  args: { hash: v.string(), ending: v.optional(v.string()), signInHash: v.optional(v.string()) },
  handler: async (ctx, { hash, ending, signInHash }) => {
    if (!/^[0-9a-f]{64}$/.test(hash)) throw new Error("expected a SHA-256 hex digest");
    if (ending !== undefined && !/^[A-Za-z0-9_-]{4}$/.test(ending)) throw new Error("expected the key's last 4 characters");
    const user = await ctx.db.query("users").first();
    if (signInHash !== undefined) {
      const s = await ctx.db
        .query("webSignIns")
        .withIndex("by_hash", (q) => q.eq("hash", signInHash))
        .unique();
      if (!s || s.expiresAt < Date.now() || s.userId !== user?._id) fail(401, "signed_out", "sign in again from the app");
    }
    const userId = user?._id ?? (await ctx.db.insert("users", { monthlyLimitCents: DEFAULT_MONTHLY_LIMIT_CENTS }));
    let replaced = 0;
    for (const table of ["keys", "webSignIns", "webLinks"] as const) {
      const rows = await ctx.db
        .query(table)
        .withIndex("by_user", (q) => q.eq("userId", userId))
        .collect();
      for (const r of rows) await ctx.db.delete(r._id);
      if (table === "keys") replaced = rows.length;
    }
    await ctx.db.insert("keys", { userId, hash });
    await ctx.db.patch(userId, { keyEnding: ending });
    return { created: !user, replaced };
  },
});

export const setMonthlyLimit = internalMutation({
  args: { cents: v.number() },
  handler: async (ctx, { cents }) => {
    if (!Number.isInteger(cents) || cents < 0) throw new Error("expected whole cents, 0 or more");
    const user = await ctx.db.query("users").first();
    if (!user) throw new Error("no user yet; run the key command first");
    await ctx.db.patch(user._id, { monthlyLimitCents: cents });
  },
});
