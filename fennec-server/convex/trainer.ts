// Client of fennec-trainer's training interface (contract 2, owned by fennec-trainer). The trainer
// runs on Modal and cannot reach this server, so everything is asked for and polled.
//
// Where it is: the app the server deployed with the user's Modal token (settings.ts), or, for
// development and the end-to-end run, TRAINER_URL and TRAINER_SECRET from fennec-server/.env, which
// win when set.
import type { Id } from "./_generated/dataModel";
import type { QueryCtx } from "./_generated/server";

export type TrainerConfig = { url: string; secret: string };

/** The trainer this user trains on, or null when there is none yet (no Modal token, or not deployed). */
export async function trainerConfig(ctx: QueryCtx, userId: Id<"users"> | null): Promise<TrainerConfig | null> {
  const { TRAINER_URL: url, TRAINER_SECRET: secret } = process.env;
  if (url && secret) return { url, secret };
  const m = userId
    ? await ctx.db
        .query("modal")
        .withIndex("by_user", (q) => q.eq("userId", userId))
        .first()
    : await ctx.db.query("modal").first();
  // A redeploy keeps the app's name and so its URL: the last good deploy serves until the next one lands.
  return m?.trainerUrl && m.state !== "removing" && m.state !== "remove_failed" ? { url: m.trainerUrl, secret: m.trainerSecret } : null;
}

export type TrainerRun = {
  state: "queued" | "running" | "packaging" | "succeeded" | "failed" | "cancelled" | "no_improvement";
  phase: string | null; // what the run is doing; a name the page doesn't know shows as its state
  epoch: number;
  epochs: number;
  done: number; // within the phase: bytes of the base model downloaded, or takes prepared or scored
  total: number;
  split: "dev" | "heldout" | null; // which takes an evaluation scores
  part: string | null; // what preparing is doing: reading, aligner, cutting, model, examples
  long_left_out: number; // once ended: long takes training left out, with no safe cut
  step: number;
  steps: number;
  loss: number | null;
  gpu_seconds: number;
  error: { code: string; message: string } | null;
  result: {
    heldout_wer: { base: number; adapter: number };
    package: { manifest: Record<string, unknown>; files: PackageFile[] };
  } | null;
};
export type PackageFile = { path: string; bytes: number; sha256: string };
export type PackageLinks = { files: (PackageFile & { url: string })[]; expires_at: string };

/** A failure that asking again may fix (network, 5xx, 429). Anything else is the trainer's answer. */
export class TrainerUnavailable extends Error {}

export async function trainer(
  cfg: TrainerConfig | null,
  method: "GET" | "PUT" | "POST" | "DELETE",
  path: string,
  body?: BodyInit,
  headers: Record<string, string> = {},
  timeoutMs = 120_000,
): Promise<{ status: number; json: unknown }> {
  if (!cfg) throw new TrainerUnavailable("the trainer is not configured");
  let r: Response;
  try {
    r = await fetch(`${cfg.url.replace(/\/$/, "")}${path}`, {
      method,
      body,
      headers: { Authorization: `Bearer ${cfg.secret}`, ...headers },
      signal: AbortSignal.timeout(timeoutMs),
    });
  } catch (e) {
    throw new TrainerUnavailable(`trainer ${method} ${path.split("/").slice(0, 3).join("/")}: ${(e as Error).name}`);
  }
  if (r.status >= 500 || r.status === 429) {
    await r.body?.cancel();
    throw new TrainerUnavailable(`trainer answered ${r.status}`);
  }
  const text = await r.text();
  try {
    return { status: r.status, json: text ? (JSON.parse(text) as unknown) : null };
  } catch {
    // An answer the trainer accepted but that isn't JSON: accepted, with nothing to read (each caller checks
    // what it reads, so a dataset is frozen with unknown counts and IDs and a run is asked again).
    if (r.status < 300) return { status: r.status, json: null };
    throw new TrainerUnavailable(`trainer answered ${r.status} with no JSON`);
  }
}

/** The trainer's error code of a refusal (its messages never quote text), or "trainer_refused". */
export function errorCode(json: unknown): string {
  const e = isObj(json) ? json.error : null;
  return isObj(e) && typeof e.code === "string" && /^[a-z_]{1,64}$/.test(e.code) ? e.code : "trainer_refused";
}

const isObj = (x: unknown): x is Record<string, unknown> => typeof x === "object" && x !== null && !Array.isArray(x);
const num = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x);
const SHA = /^[0-9a-f]{64}$/;
const PATH = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/; // a file in the package folder, never a path out of it

function packageFile(x: unknown): PackageFile | null {
  if (!isObj(x) || typeof x.path !== "string" || !PATH.test(x.path) || !num(x.bytes) || x.bytes < 0) return null;
  if (typeof x.sha256 !== "string" || !SHA.test(x.sha256)) return null;
  return { path: x.path, bytes: x.bytes, sha256: x.sha256 };
}

// The parts of preparing fennec-trainer documents; any other value is dropped, never stored.
const PARTS = ["reading", "aligner", "cutting", "model", "examples"] as const;
const STATES = ["queued", "running", "packaging", "succeeded", "failed", "cancelled", "no_improvement"] as const;

/** The trainer's run, checked field by field; null when it is not a format-1 run. */
export function parseRun(x: unknown, runId: string): TrainerRun | null {
  if (!isObj(x) || x.format !== 1 || x.id !== runId) return null;
  const state = STATES.find((s) => s === x.state);
  if (!state || !num(x.step) || !num(x.steps) || !num(x.gpu_seconds) || x.gpu_seconds < 0) return null;
  if (x.loss !== null && x.loss !== undefined && !num(x.loss)) return null;
  let error: TrainerRun["error"] = null;
  if (x.error !== null && x.error !== undefined) {
    if (!isObj(x.error) || typeof x.error.code !== "string") return null;
    error = { code: x.error.code.slice(0, 64), message: typeof x.error.message === "string" ? x.error.message.slice(0, 500) : "" };
  }
  let result: TrainerRun["result"] = null;
  if (state === "succeeded") {
    const r = x.result;
    if (!isObj(r) || !isObj(r.heldout_wer) || !num(r.heldout_wer.base) || !num(r.heldout_wer.adapter)) return null;
    if (!isObj(r.package) || !isObj(r.package.manifest) || !Array.isArray(r.package.files)) return null;
    const files = r.package.files.map(packageFile);
    if (files.length === 0 || files.some((f) => f === null)) return null;
    result = {
      heldout_wer: { base: r.heldout_wer.base, adapter: r.heldout_wer.adapter },
      package: { manifest: r.package.manifest, files: files as PackageFile[] },
    };
  }
  // phase, epoch, epochs, done, total, split, part and long_left_out came later than format 1: a trainer without them still answers a run.
  const phase = typeof x.phase === "string" && /^[a-z_]{1,32}$/.test(x.phase) ? x.phase : null;
  const whole = (n: unknown) => (num(n) && n >= 0 ? Math.floor(n) : 0);
  return { state, phase, epoch: whole(x.epoch), epochs: whole(x.epochs), done: whole(x.done), total: whole(x.total), split: x.split === "dev" || x.split === "heldout" ? x.split : null, part: PARTS.find((p) => p === x.part) ?? null, long_left_out: whole(x.long_left_out), step: x.step, steps: x.steps, loss: num(x.loss) ? x.loss : null, gpu_seconds: x.gpu_seconds, error, result };
}

export function parsePackageLinks(x: unknown): PackageLinks | null {
  if (!isObj(x) || !Array.isArray(x.files) || typeof x.expires_at !== "string" || isNaN(Date.parse(x.expires_at))) return null;
  const files: PackageLinks["files"] = [];
  for (const f of x.files) {
    const p = packageFile(f);
    if (!p || !isObj(f) || typeof f.url !== "string" || !/^https?:\/\//.test(f.url)) return null;
    files.push({ ...p, url: f.url });
  }
  return { files, expires_at: x.expires_at };
}
