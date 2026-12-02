// Contract 1: the app's API under /api/v1 (docs/spec.md#the-api). Every call but /health needs
// `Authorization: Bearer <key>`. Errors are {"error": {code, message}} with a fitting status.
import { httpRouter } from "convex/server";
import { ConvexError } from "convex/values";
import { internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { type ActionCtx, httpAction } from "./_generated/server";
import { keyUser } from "./auth";
import { type ApiErrorData, fail, iso, MAX_AUDIO_BYTES, newSecret, serverVersion, sha256Hex, UPLOAD_LINK_SECONDS } from "./lib";
import { deleteObject, getObject, presign } from "./store";
import { parsePackageLinks, trainer, TrainerUnavailable } from "./trainer";
import { APP_ID, format, integer, object, parseConfirmations, parseManifest, sha256, string } from "./validate";

const MAX_BODY = 20 * 1024 * 1024; // Convex's own limit for an HTTP action's request
const CHUNK_CHARS = 4 * 1024 * 1024;
const CHUNK_TAKES = 500; // each take writes two documents; a transaction may write 8,192
// Self-hosted Convex writes at most 4 MiB a second; a chunk it refuses for that wrote nothing and is sent
// again after a pause. A ConvexError (a refusal of the manifest itself) is never retried.
const CHUNK_TRIES = 30;
const CHUNK_PAUSE_MS = 1000;

/**
 * The app sends four takes at once, and each upload's mutations change its session: Convex refuses a
 * mutation that met a parallel change to the same session on every one of its own retries (optimistic
 * concurrency), having written nothing. Those calls are safe to repeat and are asked again a few times.
 */
async function again<T>(f: () => Promise<T>): Promise<T> {
  for (let attempt = 1; ; attempt++) {
    try {
      return await f();
    } catch (e) {
      if (e instanceof ConvexError || attempt === 5) throw e;
      await new Promise((r) => setTimeout(r, attempt * (50 + Math.random() * 150)));
    }
  }
}

/**
 * The trainer's API sleeps once idle, and Modal answers 503 for the few seconds it takes to wake it. A call the app
 * waits on is asked again for up to about 20 s, within the app's 30 s.
 */
async function waking<T>(f: () => Promise<T>): Promise<T> {
  for (const pause of [2000, 4000, 6000, 8000]) {
    try {
      return await f();
    } catch (e) {
      if (!(e instanceof TrainerUnavailable)) throw e;
      await new Promise((r) => setTimeout(r, pause));
    }
  }
  return await f();
}

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json", "Cache-Control": "no-store" } });
const error = (status: number, code: string, message: string) => json({ error: { code, message } }, status);

async function body(req: Request): Promise<unknown> {
  const text = await req.text();
  if (text.length > MAX_BODY) fail(413, "too_large", "the request body is too large");
  try {
    return JSON.parse(text);
  } catch {
    return fail(400, "invalid", "the body is not JSON");
  }
}

type Handler = (ctx: ActionCtx, userId: Id<"users">, req: Request, params: string[]) => Promise<Response>;

const routes: [string, RegExp, Handler][] = [
  [
    "GET",
    /^\/session$/,
    async (ctx, userId) => {
      const s = await ctx.runQuery(internal.app.session, { userId });
      return s ? json(s) : error(404, "not_found", "no session");
    },
  ],
  [
    "POST",
    /^\/session$/,
    async (ctx, userId, req) => {
      const { language, clientId, takes } = parseManifest(await body(req));
      const { sessionId, existing } = await ctx.runMutation(internal.app.createSession, { userId, language, clientId, takesSent: takes.length });
      // A retry of an attempt whose reply was lost (the same client_id): answer the session it made, once
      // all its takes are stored (createSession answers 409 importing until then).
      if (existing) return json(await ctx.runQuery(internal.app.session, { userId }));
      try {
        for (let i = 0; i < takes.length; ) {
          let size = 0;
          let j = i;
          while (j < takes.length && (j === i || (j - i < CHUNK_TAKES && size + JSON.stringify(takes[j]).length < CHUNK_CHARS))) size += JSON.stringify(takes[j++]).length;
          for (let attempt = 1; ; attempt++) {
            try {
              await ctx.runMutation(internal.app.addTakes, { userId, sessionId, takes: takes.slice(i, j), last: j === takes.length });
              break;
            } catch (e) {
              if (e instanceof ConvexError || attempt === CHUNK_TRIES) throw e;
              await new Promise((r) => setTimeout(r, CHUNK_PAUSE_MS));
            }
          }
          i = j;
        }
      } catch (e) {
        await ctx.runMutation(internal.app.abandon, { userId, sessionId });
        throw e;
      }
      return json(await ctx.runQuery(internal.app.session, { userId }), 201);
    },
  ],
  [
    "POST",
    /^\/session\/takes\/([^/]+)\/upload$/,
    async (ctx, userId, _req, [appId]) => {
      const t = await again(() => ctx.runMutation(internal.app.uploadTarget, { userId, appId }));
      const checksum = btoa(String.fromCharCode(...(t.sha256.match(/../g) ?? []).map((h) => parseInt(h, 16))));
      // The store checks the body against this signed header, and refuses another one.
      const headers = { "x-amz-checksum-sha256": checksum };
      const url = await presign("PUT", t.key, UPLOAD_LINK_SECONDS, headers);
      return json({
        format: 1,
        url,
        method: "PUT",
        headers: { ...headers, "Content-Type": "audio/wav" },
        expires_at: iso(Date.now() + UPLOAD_LINK_SECONDS * 1000),
      });
    },
  ],
  [
    "POST",
    /^\/session\/takes\/([^/]+)\/uploaded$/,
    async (ctx, userId, req, [appId]) => {
      const b = object(await body(req), "body", ["sha256", "bytes"], ["format"]);
      format(b, false);
      const sent = { sha256: sha256(b.sha256, "sha256"), bytes: integer(b.bytes, "bytes", 0, MAX_AUDIO_BYTES) };
      const t = await ctx.runQuery(internal.app.uploadState, { userId, appId });
      if (sent.sha256 !== t.sha256 || sent.bytes !== t.bytes) fail(409, "mismatch", "sha256 or bytes differ from the manifest");
      if (!t.arrived) {
        const audio = (await getObject(t.key, MAX_AUDIO_BYTES)) ?? fail(409, "not_uploaded", "the file store has no audio for this take; upload it again");
        if (audio.byteLength !== t.bytes || (await sha256Hex(audio)) !== t.sha256) {
          await deleteObject(t.key);
          fail(422, "checksum_mismatch", "the stored audio does not match; upload it again");
        }
        await again(() => ctx.runMutation(internal.app.markArrived, { userId, appId }));
      }
      return json(await ctx.runQuery(internal.app.session, { userId }));
    },
  ],
  [
    "DELETE",
    /^\/session\/takes\/([^/]+)$/,
    async (ctx, userId, _req, [appId]) => {
      const key = await ctx.runMutation(internal.app.withdrawTake, { userId, appId });
      // The record is gone. A failed delete or a late upload is caught by the take's `withdrawn` record.
      await deleteObject(key).catch(() => null);
      return json(await ctx.runQuery(internal.app.session, { userId }));
    },
  ],
  [
    "POST",
    /^\/session\/web-link$/,
    async (ctx, userId, req) => {
      await ctx.runMutation(internal.app.webLinkUser, { userId });
      const link = newSecret("fl_");
      const expiresAt = await ctx.runMutation(internal.auth.addWebLink, { userId, keyHash: await sha256Hex(bearer(req)), hash: await sha256Hex(link) });
      const web = process.env.WEB_URL ?? fail(503, "web_missing", "WEB_URL is not configured");
      // In the fragment, so the link never reaches a server log.
      return json({ format: 1, url: `${web.replace(/\/$/, "")}/#link=${link}`, expires_at: iso(expiresAt) });
    },
  ],
  [
    "GET",
    /^\/session\/changes$/,
    async (ctx, userId, req) => {
      const after = new URL(req.url).searchParams.get("after") ?? "0";
      if (!/^\d{1,15}$/.test(after)) fail(400, "invalid", "invalid cursor");
      return json(await ctx.runQuery(internal.app.changes, { userId, after: Number(after), limit: 200 }));
    },
  ],
  [
    "POST",
    /^\/session\/changes\/confirm$/,
    async (ctx, userId, req) => {
      const confirmed = parseConfirmations(await body(req));
      return json(await ctx.runMutation(internal.app.confirmChanges, { userId, confirmed }));
    },
  ],
  ["GET", /^\/session\/models$/, async (ctx, userId) => json(await ctx.runQuery(internal.app.models, { userId }))],
  [
    "POST",
    /^\/session\/models\/([a-z0-9]{1,64})\/download$/,
    async (ctx, userId, _req, [modelId]) => {
      const { runId, cfg } = await ctx.runQuery(internal.app.modelRun, { userId, modelId });
      const r = await waking(() => trainer(cfg, "GET", `/v1/runs/${runId}/package`));
      const links = r.status === 200 ? parsePackageLinks(r.json) : null;
      if (!links) fail(502, "trainer_refused", `the trainer gave no download links (${r.status})`);
      return json({ format: 1, ...links });
    },
  ],
  [
    "POST",
    /^\/session\/models\/([a-z0-9]{1,64})\/confirm$/,
    async (ctx, userId, _req, [modelId]) => {
      await ctx.runMutation(internal.app.confirmModel, { userId, modelId });
      return json({ format: 1, confirmed: true });
    },
  ],
  [
    "POST",
    /^\/session\/finish$/,
    async (ctx, userId) => {
      await ctx.runMutation(internal.app.finish, { userId });
      return json(await ctx.runQuery(internal.app.session, { userId }));
    },
  ],
  [
    "DELETE",
    /^\/session$/,
    async (ctx, userId) => {
      await ctx.runMutation(internal.app.deleteNow, { userId });
      return json({ format: 1, state: "deleting" });
    },
  ],
];

const PREFIX = "/api/v1";

function bearer(req: Request): string {
  const auth = req.headers.get("authorization") ?? "";
  return auth.startsWith("Bearer ") ? auth.slice(7) : "";
}

const handle = httpAction(async (ctx, req) => {
  const path = new URL(req.url).pathname.slice(PREFIX.length);
  try {
    if (req.method === "GET" && path === "/health") {
      const connected = await ctx.runQuery(internal.settings.connected, {});
      return json({ format: 1, server_version: serverVersion(), modal: connected ? "connected" : "missing" });
    }
    const key = bearer(req);
    const userId = key ? await keyUser(ctx as ActionCtx, key) : null;
    if (!userId) {
      const r = error(401, "unauthorized", "a valid key is needed");
      r.headers.set("WWW-Authenticate", "Bearer");
      return r;
    }
    for (const [method, pattern, handler] of routes) {
      const m = pattern.exec(path);
      if (!m) continue;
      if (method !== req.method) continue;
      const params = m.slice(1).map((p, i) => string(p, `path[${i}]`, 128, APP_ID)); // IDs need no URL decoding
      return await handler(ctx as ActionCtx, userId, req, params);
    }
    return error(404, "not_found", "no such call");
  } catch (e) {
    if (e instanceof ConvexError && typeof e.data === "object" && e.data !== null) {
      const d = e.data as ApiErrorData;
      return error(d.status, d.code, d.message);
    }
    if (e instanceof TrainerUnavailable) return error(503, "trainer_unavailable", "the trainer cannot be reached; try again");
    console.error(`api ${req.method} ${path.replace(/\/takes\/[^/]+/, "/takes/…")} failed: ${(e as Error).name}`);
    return error(500, "internal", "the server failed; try again");
  }
});

const http = httpRouter();
for (const method of ["GET", "POST", "DELETE", "PUT", "PATCH"] as const) http.route({ pathPrefix: `${PREFIX}/`, method, handler: handle });
export default http;
