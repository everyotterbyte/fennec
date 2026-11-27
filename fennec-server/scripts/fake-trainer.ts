// A fake of fennec-trainer's training interface (contract 2), for the unit tests and the end-to-end
// run. It answers as fennec_trainer/server.py does: the same routes, status codes, error codes, body
// shapes, ID rule, limits, signed links and byte ranges. It trains nothing: a run counts steps as time
// passes, through the real one's phases (waiting for a GPU, the base model, the takes, scoring the base,
// each epoch with its evaluation, packaging), and its package is a small random file. Everything is
// held in memory.
//
// The unit tests call `fakeTrainer(...).handle(request)` behind a stubbed fetch. Run directly, it serves
// HTTP on 127.0.0.1 for the end-to-end run (the server reaches it at host.docker.internal):
//
//   FAKE_TRAINER_SECRET=… node scripts/fake-trainer.ts      (FAKE_TRAINER_PORT, default 8787)
//
// What the real one decides by itself is set through `knobs` (or POST /v1/_control with the bearer
// secret): how runs end, step timing, how few takes are too few, and failures to rehearse.
// GET /v1/_stats tells the end-to-end run what it was asked.

const FORMAT = 1;
const ID = /^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$/;
const SHA256 = /^[0-9a-f]{64}$/;
const MAX_TAKE_BYTES = 64 * 2 ** 20;
const MAX_JSON_BYTES = 64 * 2 ** 20;
const MAX_TEXT = 20000;
const LINK_SECONDS = 15 * 60;
const BASES = ["whisper-large-v3-turbo", "whisper-large-v3", "voxtral-mini-3b"];
const BASE_BYTES = 1_617_000_000; // about Whisper large-v3-turbo's files, downloaded on a first run

export type Knobs = {
  /** How a run ends once it has taken every step. */
  outcome: "succeeded" | "failed" | "no_improvement";
  stepMs: number;
  steps: number;
  epochs: number;
  /** How long each phase but training lasts; by default three steps. */
  phaseMs: number | null;
  /** Fewer usable takes than this answer 422 too_few_takes (the real one needs a take in each slice). */
  minTakes: number;
  /** Answer 503 to every call (as Modal does when the app is down). */
  down: boolean;
  /** The next this many calls answer 503 no upstreams available, as Modal does while it wakes an idle app. */
  asleep: number;
  /** The next PUT /v1/runs/{id} that starts a run drops its reply (the run starts). */
  dropNextRunReply: boolean;
  /** The next DELETE of a session answers 503 not_deleted_yet first. */
  slowDelete: boolean;
  packageBytes: number;
  /** Where download links point; by default the address the request came to, as the real one does. */
  publicUrl: string | null;
};

type Run = {
  id: string;
  session_id: string;
  base: string;
  name: string;
  max_seconds: number;
  created: number;
  end: { state: string; error: { code: string; message: string } | null; gpu_seconds: number; result: unknown } | null;
  file: Uint8Array | null;
};

class Problem extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string, message: string) {
    super(message);
    this.status = status;
    this.code = code;
  }
}

const enc = new TextEncoder();
const hex = (b: ArrayBuffer) => [...new Uint8Array(b)].map((x) => x.toString(16).padStart(2, "0")).join("");
const sha256 = async (b: Uint8Array) => hex(await crypto.subtle.digest("SHA-256", b as Uint8Array<ArrayBuffer>));
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
const iso = (s: number) => new Date(s * 1000).toISOString().replace(/\.\d{3}Z$/, "+00:00");

function equalTime(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function id(value: unknown, label: string): string {
  if (typeof value !== "string" || !ID.test(value)) throw new Problem(400, "invalid_request", `Invalid ${label}: 1-40 letters, digits, '-' or '_'`);
  return value;
}

function fields(body: unknown, keys: string[]): Record<string, unknown> {
  const ok = typeof body === "object" && body !== null && !Array.isArray(body) && Object.keys(body).sort().join() === [...keys].sort().join();
  if (!ok) throw new Problem(400, "invalid_request", `Expected exactly the fields ${[...keys].sort().join(", ")}`);
  const b = body as Record<string, unknown>;
  if (b.format !== FORMAT) throw new Problem(400, "unsupported_format", `Expected format ${FORMAT}`);
  return b;
}

/** A nonempty PCM WAV, as the real one checks with soundfile; silent when every sample is zero. */
function wav(body: Uint8Array): { silent: boolean } | null {
  const dv = new DataView(body.buffer, body.byteOffset, body.byteLength);
  const tag = (o: number) => String.fromCharCode(...body.subarray(o, o + 4));
  if (body.length < 12 || tag(0) !== "RIFF" || tag(8) !== "WAVE") return null;
  let pcm = false;
  for (let o = 12; o + 8 <= body.length; ) {
    const size = dv.getUint32(o + 4, true);
    if (tag(o) === "fmt ") pcm = dv.getUint16(o + 8, true) === 1;
    if (tag(o) === "data") {
      const data = body.subarray(o + 8, Math.min(body.length, o + 8 + size));
      if (!pcm || data.length === 0) return null;
      return { silent: data.every((x) => x === 0) };
    }
    o += 8 + size + (size % 2);
  }
  return null;
}

/** JSON with every object's keys sorted, as Python's json.dumps(sort_keys=True) orders them. */
const canon = (x: unknown): string =>
  Array.isArray(x)
    ? `[${x.map(canon).join(",")}]`
    : typeof x === "object" && x !== null
      ? `{${Object.keys(x).sort().map((key) => `${JSON.stringify(key)}:${canon((x as Record<string, unknown>)[key])}`).join(",")}}`
      : JSON.stringify(x);

const normalize = (t: string) => t.toLowerCase().replace(/[^\p{L}\p{N}\s']/gu, " ").split(/\s+/).filter(Boolean).join(" ");

export function fakeTrainer(secret: string, knobs: Partial<Knobs> = {}) {
  const k: Knobs = { outcome: "succeeded", stepMs: 300, steps: 20, epochs: 4, phaseMs: null, minTakes: 3, down: false, asleep: 0, dropNextRunReply: false, slowDelete: false, packageBytes: 1024 * 1024, publicUrl: null, ...knobs };
  const takes = new Map<string, Map<string, Uint8Array>>(); // session -> take -> WAV
  const datasets = new Map<string, { digest: string; result: unknown }>();
  const deleted = new Set<string>();
  const runs = new Map<string, Run>();
  const stats = { runs_started: 0, run_requests: 0, take_puts: 0, max_parallel_takes: 0, cancels: 0 };
  let inFlightTakes = 0;
  const linkKey = crypto.subtle.importKey("raw", enc.encode(`${secret}\nfennec-trainer download links`), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = async (runId: string, path: string, expires: number) =>
    hex(await crypto.subtle.sign("HMAC", await linkKey, enc.encode(`${runId}\n${path}\n${expires}`)));

  async function putTake(sid: string, tid: string, sha: string | null, body: Uint8Array) {
    stats.take_puts++;
    stats.max_parallel_takes = Math.max(stats.max_parallel_takes, ++inFlightTakes);
    try {
      id(sid, "session ID");
      id(tid, "take ID");
      if (sha === null || !SHA256.test(sha)) throw new Problem(400, "invalid_request", "X-Sha256 must be 64 lowercase hex digits");
      if ((await sha256(body)) !== sha) throw new Problem(400, "checksum_mismatch", "The body doesn't match X-Sha256");
      if (!wav(body)) throw new Problem(400, "invalid_audio", "Expected a nonempty PCM WAV");
      if (deleted.has(sid)) throw new Problem(409, "session_deleted", "The session was deleted");
      if (datasets.has(sid)) throw new Problem(409, "dataset_frozen", "The session's dataset is frozen");
      if (!takes.has(sid)) takes.set(sid, new Map());
      takes.get(sid)?.set(tid, body);
      return { format: FORMAT, take_id: tid, bytes: body.length, sha256: sha };
    } finally {
      inFlightTakes--;
    }
  }

  async function putDataset(sid: string, raw: unknown) {
    id(sid, "session ID");
    const body = fields(raw, ["format", "language", "takes"]);
    if (body.language !== "en") throw new Problem(400, "unsupported_language", 'Training forces English: language must be "en"');
    const list = body.takes;
    if (!Array.isArray(list) || list.length === 0) throw new Problem(400, "invalid_request", "takes must be a nonempty list");
    for (const t of list as unknown[]) {
      const o = t as Record<string, unknown>;
      if (typeof t !== "object" || t === null || Object.keys(o).sort().join() !== "id,sha256,text") throw new Problem(400, "invalid_request", "Each take is exactly {id, text, sha256}");
      id(o.id, "take ID");
      if (typeof o.text !== "string" || !o.text.trim() || o.text.length > MAX_TEXT) throw new Problem(400, "invalid_request", `Take ${String(o.id)}: text must be nonempty, at most ${MAX_TEXT} characters`);
      if (typeof o.sha256 !== "string" || !SHA256.test(o.sha256)) throw new Problem(400, "invalid_request", `Take ${String(o.id)}: sha256 must be 64 lowercase hex digits`);
    }
    const rows = list as { id: string; text: string; sha256: string }[];
    if (new Set(rows.map((t) => t.id)).size !== rows.length) throw new Problem(400, "invalid_request", "Take IDs must be unique");
    const digest = await sha256(enc.encode(canon(body)));
    if (deleted.has(sid)) throw new Problem(409, "session_deleted", "The session was deleted");
    const frozen = datasets.get(sid);
    if (frozen) {
      if (frozen.digest !== digest) throw new Problem(409, "dataset_frozen", "The session's dataset is already frozen with other takes");
      return frozen.result;
    }
    const usable: { id: string; text: string }[] = [];
    let silent = 0;
    for (const t of rows) {
      const w = takes.get(sid)?.get(t.id);
      if (!w) throw new Problem(409, "missing_take", `Not uploaded: takes/${t.id}.wav`);
      if ((await sha256(w)) !== t.sha256) throw new Problem(409, "checksum_mismatch", `Take ${t.id} doesn't match its sha256`);
      if (wav(w)?.silent) silent++;
      else usable.push(t);
    }
    if (usable.length < k.minTakes) throw new Problem(422, "too_few_takes", `Too few usable takes (${rows.length}) to fill training, dev and held-out; export more dictations.`);
    // Split by a hash of the normalized text, as the real one does, with at least one take in dev and held-out.
    const keyed = await Promise.all(usable.map(async (t) => ({ id: t.id, h: await sha256(enc.encode(normalize(t.text))) })));
    keyed.sort((a, b) => (a.h < b.h ? -1 : 1));
    const n = Math.max(1, Math.round(keyed.length * 0.1));
    const result = {
      format: FORMAT,
      session_id: sid,
      skipped: { silent, near_dev_or_heldout: 0 },
      train: keyed.slice(2 * n).map((t) => t.id),
      dev: keyed.slice(0, n).map((t) => t.id),
      heldout: keyed.slice(n, 2 * n).map((t) => t.id),
    };
    datasets.set(sid, { digest, result });
    return result;
  }

  async function finish(r: Run, state: string, error: { code: string; message: string } | null, gpuSeconds: number) {
    if (r.end) return;
    let result: unknown = null;
    if (state === "succeeded") {
      r.file = new Uint8Array(k.packageBytes);
      for (let o = 0; o < r.file.length; o += 65536) crypto.getRandomValues(r.file.subarray(o, o + 65536) as Uint8Array<ArrayBuffer>);
      const files = [{ path: "ggml-model.bin", bytes: r.file.length, sha256: await sha256(r.file) }];
      const manifest = { format: 1, name: `${r.base} ${r.name}`, base: r.base, runtime: "whisper.cpp", files, trained_on: [`fennec-server-${r.session_id}`], heldout_wer: null, created_at: iso(Date.now() / 1000) };
      result = { heldout_wer: { base: 0.6, adapter: 0.25 }, package: { manifest, files } };
    }
    r.end ??= { state, error, gpu_seconds: gpuSeconds, result };
  }

  type At = { state: string; phase: string | null; part: string | null; epoch: number; epochs: number; done: number; total: number; split: "dev" | "heldout" | null; step: number };
  /** A quarter of the training takes are long, and one in eight of those has no safe cut. Only Whisper cuts them. */
  const longOf = (split: { train: number }, base: string) => {
    const long = base.startsWith("whisper") ? Math.ceil(split.train / 4) : 0;
    return { long, leftOut: Math.floor(long / 8) };
  };
  /**
   * Where a run is, `elapsed` ms after it was started, as finetune.train reports it; null once it is
   * done. Within a phase, `done` of `total`: the base model's bytes (a first download), the training
   * takes prepared (in parts: reading the takes, loading the aligner, cutting the long takes, loading
   * the model, the examples), the takes scored; each epoch is the best yet, so its evaluation scores dev, then
   * held-out.
   */
  function progress(elapsed: number, base: string, split = { train: 0, dev: 0, heldout: 0 }): At | null {
    const phaseMs = k.phaseMs ?? 3 * k.stepMs;
    const epochs = Math.max(1, Math.min(k.epochs, k.steps));
    const part = (t: number, of: number, total: number) => ({ done: Math.floor((t / of) * total), total, split: null, part: null });
    const totals: Record<string, number> = { base: BASE_BYTES, preparing: split.train, scoring: split.dev + split.heldout };
    let t = elapsed;
    const whisper = base.startsWith("whisper"); // only Whisper cuts takes over 30 seconds
    const parts = [
      ["reading", split.train + split.dev + split.heldout] as const,
      ...(whisper ? ([["aligner", 0], ["cutting", longOf(split, base).long]] as const) : []),
      ["model", 0] as const,
      ["examples", split.train] as const,
    ];
    for (const phase of [null, "base", "preparing", "scoring"]) {
      if (phase === "preparing" && t < phaseMs) {
        const each = phaseMs / parts.length;
        const [name, total] = parts[Math.min(parts.length - 1, Math.floor(t / each))];
        return { state: "running", phase, epoch: 0, epochs, ...part(t % each, each, total), part: name, step: 0 };
      }
      if (t < phaseMs) return { state: phase === null ? "queued" : "running", phase, epoch: 0, epochs: phase === null ? 0 : epochs, ...part(t, phaseMs, phase ? totals[phase] : 0), step: 0 };
      t -= phaseMs;
    }
    let step = 0;
    for (let epoch = 1; epoch <= epochs; epoch++) {
      const n = epoch === epochs ? k.steps - step : Math.ceil(k.steps / epochs);
      if (t < n * k.stepMs) return { state: "running", phase: "training", part: null, epoch, epochs, done: 0, total: 0, split: null, step: step + Math.floor(t / k.stepMs) };
      t -= n * k.stepMs;
      step += n;
      if (t < k.stepMs) return { state: "running", phase: "evaluating", epoch, epochs, ...part(t, k.stepMs, split.dev), split: "dev", step };
      if (t < 2 * k.stepMs) return { state: "running", phase: "evaluating", epoch, epochs, ...part(t - k.stepMs, k.stepMs, split.heldout), split: "heldout", step };
      t -= 2 * k.stepMs;
    }
    return t < phaseMs ? { state: "packaging", phase: "packaging", part: null, epoch: epochs, epochs, done: 0, total: 0, split: null, step } : null;
  }
  const splitOf = (r: Run) => {
    const d = datasets.get(r.session_id)?.result as { train: unknown[]; dev: unknown[]; heldout: unknown[] } | undefined;
    return d ? { train: d.train.length, dev: d.dev.length, heldout: d.heldout.length } : undefined;
  };

  async function settle(r: Run) {
    if (r.end) return;
    const elapsed = Date.now() - r.created;
    if (elapsed > r.max_seconds * 1000) return finish(r, "failed", { code: "time_limit", message: `Stopped after max_seconds (${r.max_seconds} s)` }, r.max_seconds);
    if (progress(elapsed, r.base, splitOf(r))) return;
    const gpu = Math.round(elapsed / 1000);
    if (k.outcome === "failed") return finish(r, "failed", { code: "training_failed", message: "The fake was asked to fail" }, gpu);
    if (k.outcome === "no_improvement") return finish(r, "no_improvement", null, gpu);
    return finish(r, "succeeded", null, gpu);
  }

  async function run(runId: string) {
    id(runId, "run ID");
    const r = runs.get(runId);
    if (!r) throw new Problem(404, "not_found", "No such run");
    await settle(r);
    const at = progress(Date.now() - r.created, r.base, splitOf(r)) ?? { state: "packaging", phase: null, part: null, epoch: 0, epochs: 0, done: 0, total: 0, split: null, step: k.steps };
    const step = at.step;
    return {
      format: FORMAT,
      id: r.id,
      session_id: r.session_id,
      base: r.base,
      name: r.name,
      state: r.end ? r.end.state : at.state,
      phase: r.end ? null : at.phase,
      epoch: at.epoch,
      epochs: at.epochs,
      done: at.done,
      total: at.total,
      split: r.end ? null : at.split,
      part: r.end ? null : at.part,
      long_left_out: r.end && ["succeeded", "no_improvement"].includes(r.end.state) ? longOf(splitOf(r) ?? { train: 0 }, r.base).leftOut : 0,
      step,
      steps: k.steps,
      loss: step > 0 ? Math.round(10000 / (step + 1)) / 10000 : null,
      gpu_seconds: r.end ? r.end.gpu_seconds : Math.round((Date.now() - r.created) / 1000),
      error: r.end ? r.end.error : null,
      result: r.end ? r.end.result : null,
    };
  }

  async function putRun(runId: string, raw: unknown) {
    id(runId, "run ID");
    const body = fields(raw, ["format", "session_id", "base", "name", "max_seconds"]);
    id(body.session_id, "session ID");
    id(body.name, "run name");
    if (!BASES.includes(body.base as string)) throw new Problem(400, "invalid_request", `base must be one of ${[...BASES].sort().join(", ")}`);
    const ms = body.max_seconds;
    if (typeof ms !== "number" || !Number.isInteger(ms) || ms < 60 || ms > 86400) throw new Problem(400, "invalid_request", "max_seconds must be a whole number from 60 to 86400");
    const existing = runs.get(runId);
    if (!existing) {
      const sid = body.session_id as string;
      if (deleted.has(sid)) throw new Problem(409, "session_deleted", "The session was deleted");
      if (!datasets.has(sid)) throw new Problem(409, "dataset_not_frozen", "Freeze the session's dataset first");
      if ([...runs.values()].some((r) => r.id !== runId && r.session_id === sid && r.base === body.base && r.name === body.name)) {
        throw new Problem(409, "name_taken", "This session already has a run of this base with this name");
      }
      runs.set(runId, { id: runId, session_id: sid, base: body.base as string, name: body.name as string, max_seconds: ms, created: Date.now(), end: null, file: null });
      stats.runs_started++;
      return await run(runId);
    }
    const same = existing.session_id === body.session_id && existing.base === body.base && existing.name === body.name && existing.max_seconds === ms;
    if (!same) throw new Problem(409, "run_conflict", "This run ID was started with other values");
    return await run(runId);
  }

  async function cancel(runId: string) {
    id(runId, "run ID");
    const r = runs.get(runId);
    if (!r) throw new Problem(404, "not_found", "No such run");
    stats.cancels++;
    await settle(r);
    await finish(r, "cancelled", null, Math.round((Date.now() - r.created) / 1000));
    return await run(runId);
  }

  async function packageLinks(runId: string, baseUrl: string) {
    const state = await run(runId);
    if (state.state !== "succeeded") throw new Problem(409, "no_package", `The run is ${state.state}; only a run that succeeded has a package`);
    const expires = Math.floor(Date.now() / 1000) + LINK_SECONDS;
    const files = (state.result as { package: { files: { path: string; bytes: number; sha256: string }[] } }).package.files;
    const linked = await Promise.all(
      files.map(async (f) => ({ ...f, url: `${baseUrl}v1/files/${runId}/${encodeURIComponent(f.path)}?expires=${expires}&signature=${await signature(runId, f.path, expires)}` })),
    );
    return { format: FORMAT, files: linked, expires_at: iso(expires) };
  }

  async function openFile(runId: string, path: string, expires: string, sig: string, range: string | null): Promise<Response> {
    if (!/^\d+$/.test(expires) || !equalTime(sig, await signature(runId, path, Number(expires)))) throw new Problem(403, "bad_signature", "The link's signature doesn't match");
    if (Number(expires) < Date.now() / 1000) throw new Problem(403, "link_expired", "The link has expired; ask for a new one");
    const r = runs.get(runId);
    if (!r || r.end?.state !== "succeeded" || !r.file || path !== "ggml-model.bin") throw new Problem(404, "not_found", "No such file");
    const size = r.file.length;
    let start = 0;
    let stop = size;
    if (range !== null) {
      const m = /^bytes=(\d*)-(\d*)$/.exec(range.trim());
      if (!m || (m[1] === "" && m[2] === "")) throw new Problem(416, "bad_range", "Only one byte range is served");
      [start, stop] = m[1] === "" ? [size - Number(m[2]), size] : [Number(m[1]), m[2] ? Math.min(size, Number(m[2]) + 1) : size];
      if (!(start >= 0 && start < stop && stop <= size)) throw new Problem(416, "bad_range", `The file has ${size} bytes`);
    }
    const headers: Record<string, string> = { "accept-ranges": "bytes", "content-length": String(stop - start), "content-type": "application/octet-stream" };
    if (range !== null) headers["content-range"] = `bytes ${start}-${stop - 1}/${size}`;
    return new Response(r.file.slice(start, stop), { status: range !== null ? 206 : 200, headers });
  }

  async function deleteSession(sid: string) {
    id(sid, "session ID");
    deleted.add(sid);
    for (const r of runs.values()) if (r.session_id === sid) await cancel(r.id);
    takes.delete(sid);
    if (k.slowDelete) {
      k.slowDelete = false;
      throw new Problem(503, "not_deleted_yet", "The session's volume still exists; ask again");
    }
    for (const [rid, r] of runs) if (r.session_id === sid) runs.delete(rid);
    datasets.delete(sid);
    return { format: FORMAT, deleted: true };
  }

  async function body(req: Request, limit: number): Promise<Uint8Array> {
    const b = new Uint8Array(await req.arrayBuffer());
    if (b.length > limit) throw new Problem(413, "too_large", `The body is over ${limit} bytes`);
    return b;
  }
  async function jsonBody(req: Request): Promise<unknown> {
    try {
      return JSON.parse(new TextDecoder().decode(await body(req, MAX_JSON_BYTES))) as unknown;
    } catch (e) {
      if (e instanceof Problem) throw e;
      throw new Problem(400, "invalid_request", "The body must be JSON");
    }
  }

  /** One request, answered as the real trainer answers it. "drop" means: close the connection unanswered. */
  async function handle(req: Request): Promise<Response | "drop"> {
    const url = new URL(req.url);
    const p = url.pathname.split("/").slice(1);
    try {
      // Down answers everything but the test's own control, which must be able to bring it up again.
      if (k.down && url.pathname !== "/v1/_control") return json({ error: { code: "internal", message: "down" } }, 503);
      if (k.asleep > 0 && url.pathname !== "/v1/_control") {
        k.asleep--;
        return json({ error: "no upstreams available" }, 503);
      }
      if (req.method === "GET" && p[0] === "v1" && p[1] === "files" && p.length === 4) {
        return await openFile(p[2], decodeURIComponent(p[3]), url.searchParams.get("expires") ?? "", url.searchParams.get("signature") ?? "", req.headers.get("range"));
      }
      if (!equalTime(req.headers.get("authorization") ?? "", `Bearer ${secret}`)) throw new Problem(401, "unauthorized", "Missing or wrong bearer secret");
      const route = `${req.method} /${p.map((x, i) => (i >= 2 && !["takes", "dataset", "cancel", "package"].includes(x) ? "*" : x)).join("/")}`;
      switch (route) {
        case "GET /v1/health":
          return json({ format: FORMAT, trainer_version: "fake" });
        case "GET /v1/_stats":
          return json({ ...stats, sessions: [...new Set([...takes.keys(), ...datasets.keys()])] });
        case "POST /v1/_control":
          Object.assign(k, await jsonBody(req));
          return json({ format: FORMAT });
        case "PUT /v1/sessions/*/takes/*":
          return json(await putTake(p[2], p[4], req.headers.get("x-sha256"), await body(req, MAX_TAKE_BYTES)));
        case "PUT /v1/sessions/*/dataset":
          return json(await putDataset(p[2], await jsonBody(req)));
        case "GET /v1/sessions/*/dataset": {
          const frozen = datasets.get(p[2]);
          if (!frozen || deleted.has(p[2])) throw new Problem(404, "not_found", "The session has no frozen dataset");
          return json(frozen.result);
        }
        case "DELETE /v1/sessions/*":
          return json(await deleteSession(p[2]));
        case "PUT /v1/runs/*": {
          stats.run_requests++;
          const answer = await putRun(p[2], await jsonBody(req));
          if (k.dropNextRunReply) {
            k.dropNextRunReply = false;
            return "drop";
          }
          return json(answer);
        }
        case "GET /v1/runs/*":
          return json(await run(p[2]));
        case "POST /v1/runs/*/cancel":
          return json(await cancel(p[2]));
        case "GET /v1/runs/*/package":
          return json(await packageLinks(p[2], k.publicUrl ?? `${url.protocol}//${url.host}/`));
      }
      const known = ["/v1/health", "/v1/sessions/", "/v1/runs/"].some((x) => url.pathname.startsWith(x));
      return json({ error: known ? { code: "invalid_request", message: "Method Not Allowed" } : { code: "not_found", message: "Not Found" } }, known ? 405 : 404);
    } catch (e) {
      if (e instanceof Problem) return json({ error: { code: e.code, message: e.message } }, e.status);
      return json({ error: { code: "internal", message: (e as Error).name } }, 500);
    }
  }

  return { handle, knobs: k, stats, runs, datasets, takes, deleted };
}

export type FakeTrainer = ReturnType<typeof fakeTrainer>;

// Run directly: serve it over HTTP for the end-to-end run.
if (typeof process !== "undefined" && process.argv[1]?.endsWith("fake-trainer.ts")) {
  const { createServer } = await import("node:http");
  const secret = process.env.FAKE_TRAINER_SECRET ?? "";
  if (secret.length < 32) throw new Error("set FAKE_TRAINER_SECRET (32 characters or more, as the real one needs)");
  const port = Number(process.env.FAKE_TRAINER_PORT ?? 8787);
  const fake = fakeTrainer(secret, { publicUrl: `http://127.0.0.1:${port}/` });
  createServer((req, res) => {
    void (async () => {
      const chunks: Buffer[] = [];
      for await (const c of req) chunks.push(c as Buffer);
      const headers = new Headers();
      for (const [name, value] of Object.entries(req.headers)) if (typeof value === "string") headers.set(name, value);
      const hasBody = req.method !== "GET" && req.method !== "HEAD";
      const answer = await fake.handle(new Request(`http://${req.headers.host ?? "127.0.0.1"}${req.url ?? "/"}`, { method: req.method, headers, body: hasBody ? Buffer.concat(chunks) : undefined }));
      if (answer === "drop") return req.socket.destroy();
      res.writeHead(answer.status, Object.fromEntries(answer.headers));
      res.end(Buffer.from(await answer.arrayBuffer()));
    })();
  }).listen(port, "127.0.0.1", () => console.log(`fake trainer on http://127.0.0.1:${port}`));
}
