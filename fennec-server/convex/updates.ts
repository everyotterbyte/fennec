// Updates (spec: Parts › Updates): GitHub's latest release, always the newest server release since the
// Mac app's are never marked latest, read when init starts the server and every 6 hours.
import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, query } from "./_generated/server";
import { webUser } from "./auth";
import { serverVersion } from "./lib";

const LATEST = "https://api.github.com/repos/everyotterbyte/fennec/releases/latest";
const VERSION = /^(\d+)\.(\d+)\.(\d+)$/;

const parts = (version: string) => VERSION.exec(version)?.slice(1).map(Number) ?? null;

/** The version of GitHub's latest release, if it is a server release with its compose.yaml; otherwise null. */
export function serverRelease(release: { tag_name?: unknown; assets?: { name?: unknown }[] }): string | null {
  const tag = typeof release.tag_name === "string" ? release.tag_name : "";
  const version = tag.startsWith("server-v") ? tag.slice("server-v".length) : "";
  return parts(version) && release.assets?.some((a) => a.name === "compose.yaml") ? version : null;
}

/** Whether `current` is 0.1 or more behind `newest`: a newer major, or the same major and a newer minor. */
export function behind(current: string, newest: string): boolean {
  const c = parts(current);
  const n = parts(newest);
  return Boolean(c && n && (n[0] > c[0] || (n[0] === c[0] && n[1] > c[1])));
}

export const check = internalAction({
  args: {},
  handler: async (ctx) => {
    if (!parts(serverVersion())) return "a development build; no update check";
    try {
      // init waits for this, and the page waits for init: never longer than 10 s.
      const r = await fetch(LATEST, { headers: { accept: "application/vnd.github+json" }, signal: AbortSignal.timeout(10_000) });
      if (!r.ok) return `the update check got ${r.status}`;
      const newest = serverRelease((await r.json()) as never);
      await ctx.runMutation(internal.updates.save, { newest });
      return `newest release ${newest ?? "none"}`;
    } catch {
      return "the update check could not reach GitHub";
    }
  },
});

/** Keeps the newest release, or with null forgets it (the latest release is not a server one); writes only a change. */
export const save = internalMutation({
  args: { newest: v.union(v.string(), v.null()) },
  handler: async (ctx, { newest }) => {
    const row = await ctx.db.query("updates").first();
    if ((row?.newest ?? null) === newest) return;
    if (row) await ctx.db.delete(row._id);
    if (newest !== null) await ctx.db.insert("updates", { newest });
  },
});

/** This server's version and the newest release while the page stops for it (0.1 or more behind), otherwise null. */
export const status = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    await webUser(ctx, token);
    const current = serverVersion();
    const newest = (await ctx.db.query("updates").first())?.newest;
    return newest && behind(current, newest) ? { current, newest } : null;
  },
});
