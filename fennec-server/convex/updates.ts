// Updates: the newest Fennec server release, read from GitHub when init starts the server and every
// 6 hours, so the page can stop while this server is a minor version or more behind (spec: Updates).
// The request carries nothing about this server; a failed check leaves the last answer as it was.
import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, query } from "./_generated/server";
import { webUser } from "./auth";

const RELEASES = "https://api.github.com/repos/everyotterbyte/fennec/releases?per_page=100";
const VERSION = /^(\d+)\.(\d+)\.(\d+)$/;

const parts = (version: string) => VERSION.exec(version)?.slice(1).map(Number) ?? null;
const newer = (a: number[], b: number[]) => a[0] - b[0] || a[1] - b[1] || a[2] - b[2];

/** The newest `server-vX.Y.Z` release that is neither a draft nor a pre-release, or null. */
export function newestRelease(releases: { tag_name?: unknown; draft?: unknown; prerelease?: unknown }[]): string | null {
  let best: number[] | null = null;
  for (const r of releases) {
    if (r.draft || r.prerelease || typeof r.tag_name !== "string" || !r.tag_name.startsWith("server-v")) continue;
    const p = parts(r.tag_name.slice("server-v".length));
    if (p && (!best || newer(p, best) > 0)) best = p;
  }
  return best && best.join(".");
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
    if (!parts(process.env.SERVER_VERSION ?? "")) return "a development build; no update check";
    try {
      const r = await fetch(RELEASES, { headers: { accept: "application/vnd.github+json" } });
      if (!r.ok) return `the update check got ${r.status}`;
      const newest = newestRelease((await r.json()) as never[]);
      if (newest) await ctx.runMutation(internal.updates.save, { newest });
      return `newest release ${newest ?? "unknown"}`;
    } catch {
      return "the update check could not reach GitHub";
    }
  },
});

export const save = internalMutation({
  args: { newest: v.string() },
  handler: async (ctx, { newest }) => {
    const row = await ctx.db.query("updates").first();
    if (row) await ctx.db.patch(row._id, { newest, checkedAt: Date.now() });
    else await ctx.db.insert("updates", { newest, checkedAt: Date.now() });
  },
});

/** This server's version, the newest release and whether the page stops for it. */
export const status = query({
  args: { token: v.string() },
  handler: async (ctx, { token }) => {
    await webUser(ctx, token);
    const current = process.env.SERVER_VERSION ?? "dev";
    const newest = (await ctx.db.query("updates").first())?.newest ?? null;
    return { current, newest, blocked: newest !== null && behind(current, newest) };
  },
});
