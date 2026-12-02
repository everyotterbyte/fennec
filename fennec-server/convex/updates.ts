// Updates: the newest Fennec server release, read from GitHub when init starts the server and every
// 6 hours, so the page can stop while this server is a minor version or more behind (spec: Updates).
// GitHub's latest release is always the newest server release (the Mac app's are never marked
// latest), and its compose.yaml is what the update command downloads. The request carries nothing
// about this server; a failed check leaves the last answer as it was.
import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalMutation, query } from "./_generated/server";
import { webUser } from "./auth";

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
    if (!parts(process.env.SERVER_VERSION ?? "")) return "a development build; no update check";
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

/** Keeps the newest release, or with null forgets it (the latest release is not a server one). */
export const save = internalMutation({
  args: { newest: v.union(v.string(), v.null()) },
  handler: async (ctx, { newest }) => {
    const row = await ctx.db.query("updates").first();
    if (newest === null) {
      if (row) await ctx.db.delete(row._id);
    } else if (row) await ctx.db.patch(row._id, { newest, checkedAt: Date.now() });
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
