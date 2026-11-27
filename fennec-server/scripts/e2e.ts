// End to end: plays the Mac app and the web page against the running Docker setup.
//
//   FENNEC_KEY=fk_… npm run e2e                     the fake trainer (scripts/fake-trainer.ts)
//   E2E_TRAINER=real FENNEC_KEY=fk_… npm run e2e    the trainer in .env, e.g. a dev instance on Modal:
//                                                   one real training run (about $0.25)
//   E2E_RESTART=1 …                                 also takes the Docker setup down and up while it trains
//
// README.md#end-to-end-check says how to set up .env for each. With the fake, the stack must have been
// started with FENNEC_TRAINER_URL=http://host.docker.internal:8787; the fake drops its first reply to
// "start this run", so the server must retry without starting a second run.
//
// It prints IDs, counts and timings only, never take text, keys or links.
import { ConvexHttpClient } from "convex/browser";
import { ConvexError } from "convex/values";
import { execFileSync, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { createReadStream, createWriteStream, mkdtempSync, readFileSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import type { ReadableStream as NodeReadableStream } from "node:stream/web";
import { api } from "../convex/_generated/api.js";

const URL_ = process.env.FENNEC_URL ?? "http://127.0.0.1:3211";
const KEY = process.env.FENNEC_KEY ?? "";
const CONVEX = process.env.FENNEC_CONVEX_URL ?? "http://127.0.0.1:3210";
const RESTART = process.env.E2E_RESTART === "1";
const REAL = process.env.E2E_TRAINER === "real";
const FAKE = "http://127.0.0.1:8787";
const env: Record<string, string | undefined> = Object.fromEntries(
  readFileSync(new URL("../.env", import.meta.url), "utf8")
    .split("\n")
    .filter((l) => l.includes("="))
    .map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1)]),
);
const SECRET = env.FENNEC_TRAINER_SECRET ?? "";
const TRAINER_URL = (env.FENNEC_TRAINER_URL ?? "").replace(/\/$/, "");
if (!KEY || !SECRET) throw new Error("set FENNEC_KEY, and FENNEC_TRAINER_SECRET in .env");
if (REAL !== TRAINER_URL.startsWith("https://")) throw new Error("E2E_TRAINER=real needs an https FENNEC_TRAINER_URL in .env; the fake needs host.docker.internal:8787");

const started = Date.now();
const log = (m: string) => console.log(`${((Date.now() - started) / 1000).toFixed(1).padStart(7)} s  ${m}`);
function check(ok: boolean, what: string): asserts ok {
  if (!ok) throw new Error(`FAILED: ${what}`);
  log(`ok  ${what}`);
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const sha256 = (b: Buffer | Uint8Array) => createHash("sha256").update(b).digest("hex");

type Json = Record<string, unknown>;
async function call(method: string, path: string, body?: unknown): Promise<{ status: number; body: Json }> {
  const r = await fetch(`${URL_}/api/v1${path}`, {
    method,
    headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
  return { status: r.status, body: (await r.json()) as Json };
}
async function until<T>(what: string, seconds: number, f: () => Promise<T | null | undefined | false>, everyMs = 500): Promise<T> {
  const end = Date.now() + seconds * 1000;
  for (;;) {
    try {
      const v = await f();
      if (v) return v;
    } catch {
      /* the server may be restarting */
    }
    if (Date.now() > end) throw new Error(`FAILED: timed out waiting for ${what}`);
    await sleep(everyMs);
  }
}
/** Streams a download to a file, as the app does with a large model. */
async function save(r: Response, file: string, flags: "w" | "a") {
  if (!r.body) throw new Error("no body");
  await pipeline(Readable.fromWeb(r.body as unknown as NodeReadableStream), createWriteStream(file, { flags }));
}
const trainerCall = async (path: string) => fetch(`${REAL ? TRAINER_URL : FAKE}${path}`, { headers: { Authorization: `Bearer ${SECRET}` } });

// ---- the takes: WAVs made with `say` ---------------------------------------------------------------

// 24 sentences with invented names, each said twice (fennec-trainer's live check uses the same, and
// they split into training, dev and held-out). Three models "heard" each: two as written, one with the
// names misheard; every sixth take was misheard by two models, so it should get a Second look.
const NAMES = ["Zorvex", "Quillmar", "Brintaloo", "Kesswick", "Thoravin", "Mallorquin", "Vexbridge", "Oonagh"];
const MISHEARD = ["Sore vex", "Quill mar", "Brent a loo", "Kess wick", "Thor a vin", "Mallor quin", "Vex bridge", "Oona"];
const VERBS = ["called", "emailed", "visited", "thanked", "invited", "warned", "paid", "met"];
const PLACES = ["at the harbor", "before lunch", "on Tuesday", "near the station", "after the meeting", "in Glenmorrow"];
const english = Array.from({ length: 48 }, (_, i) => {
  const [a, b] = [i % 8, (i * 5 + 1) % 8];
  return {
    text: `${NAMES[a]} ${VERBS[(i * 3) % 8]} ${NAMES[b]} ${PLACES[i % 6]}.`,
    misheard: `${MISHEARD[a]} ${VERBS[(i * 3) % 8]} ${MISHEARD[b]} ${PLACES[i % 6]}.`,
  };
});
// No Bulgarian voice ships with macOS: the audio says a transliteration, the text is Cyrillic.
const bulgarian = [
  ["Добро утро, как си днес", "dobro utro, kak si dnes"],
  ["Ще се видим утре вечерта", "shte se vidim utre vecherta"],
  ["Благодаря за помощта", "blagodarya za pomoshta"],
  ["Времето е хубаво", "vremeto e hubavo"],
  ["Обади ми се по-късно", "obadi mi se po kasno"],
];
const dir = mkdtempSync(join(tmpdir(), "fennec-e2e-"));
const takes: { id: string; text: string; heard: string[]; audio: Buffer; duration: number; toCheck: boolean }[] = [];
const sources = [...english.map((e, i) => ({ text: e.text, spoken: e.text, heard: [e.text, e.text.toLowerCase(), e.misheard].map((h, k) => (i % 6 === 0 && k === 1 ? e.misheard : h)) })), ...bulgarian.map(([text, spoken]) => ({ text, spoken, heard: [spoken, text] }))];
sources.forEach(({ text, spoken, heard }, i) => {
  const aiff = join(dir, `${i}.aiff`);
  const wav = join(dir, `${i}.wav`);
  execFileSync("say", ["-v", "Albert", "-o", aiff, spoken]);
  execFileSync("afconvert", ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiff, wav]);
  const audio = readFileSync(wav);
  takes.push({ id: `e2e-${String(i).padStart(2, "0")}`, text, heard, audio, duration: (audio.length - 44) / 32000, toCheck: i < 48 && i % 8 === 7 });
});
log(`made ${takes.length} WAVs (${bulgarian.length} with Bulgarian text), ${takes.reduce((s, t) => s + t.audio.length, 0)} bytes`);

const manifestTake = (t: (typeof takes)[number], i: number) => ({
  id: t.id,
  created_at: new Date(Date.now() - (takes.length - i) * 60_000).toISOString(),
  duration_seconds: Math.round(t.duration * 100) / 100,
  text: t.text,
  text_version: `final-${i}`,
  state: t.toCheck ? "to_review" : "approved",
  to_check: t.toCheck ? "rewrote" : null,
  reviewed: false,
  transcriptions: t.heard.map((text, k) => ({ model: `model-${k}`, text })),
  audio: { bytes: t.audio.length, sha256: sha256(t.audio) },
});

// ---- the fake trainer --------------------------------------------------------------------------

const fake = REAL
  ? null
  : spawn(process.execPath, [new URL("./fake-trainer.ts", import.meta.url).pathname], {
      env: { ...process.env, FAKE_TRAINER_SECRET: SECRET },
      stdio: "ignore",
    });
const fakeDone = fake && new Promise((r) => fake.on("exit", r));
try {
  if (fake) {
    await until("the fake trainer", 10, async () => (await trainerCall("/v1/health")).ok);
    const control = { dropNextRunReply: true, stepMs: RESTART ? 4000 : 300, steps: 20, phaseMs: RESTART ? 2000 : 900 };
    await fetch(`${FAKE}/v1/_control`, { method: "POST", headers: { Authorization: `Bearer ${SECRET}` }, body: JSON.stringify(control) });
  }
  await main();
  log(`PASSED in ${((Date.now() - started) / 1000).toFixed(1)} s`);
} finally {
  fake?.kill();
  await fakeDone;
  rmSync(dir, { recursive: true, force: true });
}

async function main() {
  const health = (await (await fetch(`${URL_}/api/v1/health`)).json()) as Json;
  check(health.format === 1 && health.modal === "connected", `health: ${JSON.stringify(health)}`);
  if ((await call("GET", "/session")).status === 200) {
    await call("DELETE", "/session");
    log("asked to delete a session left by an earlier run");
  }

  // 0. An upload link issued before Delete now writes after the session's folder was emptied: the
  // deletion must outlast the link and remove that audio (checked at the very end).
  const early = await call("POST", "/session", { format: 1, language: "en", takes: [manifestTake(takes[0], 0)] });
  check(early.status === 201, "a first session opened");
  const earlyLink = (await call("POST", `/session/takes/${takes[0].id}/upload`)).body as { url: string; method: string; headers: Record<string, string> };
  check((await call("DELETE", "/session")).status === 200, "Delete now, with an upload link still valid");
  await sleep(3000);
  const lateWrite = await fetch(earlyLink.url, { method: earlyLink.method, headers: earlyLink.headers, body: new Uint8Array(takes[0].audio) });
  check(lateWrite.ok, "the old link still wrote audio after the folder was found empty (removed at the end)");

  // 1. Send (R5, R6): a new session may open while the first one's deletion finishes.
  const manifest = { format: 1, language: "en", client_id: `e2e-${Date.now()}`, takes: takes.map(manifestTake) };
  const created = await call("POST", "/session", manifest);
  check(created.status === 201, `session opened with ${takes.length} takes`);
  const sessionId = created.body.id as string;
  const retried = await call("POST", "/session", manifest);
  check(retried.status === 200 && retried.body.id === sessionId, "a retry with the same client_id answers the same session");
  check((await call("POST", "/session", { ...manifest, client_id: "another-attempt" })).status === 409, "a second open session is refused");

  // The dictation behind one take was deleted in the app: it is withdrawn before its audio is sent.
  const withdrawn = takes[4];
  const live = takes.filter((t) => t !== withdrawn);
  const w = (await call("DELETE", `/session/takes/${withdrawn.id}`)).body as { takes: { sent: number } };
  check(w.takes.sent === live.length, `a take withdrawn: ${w.takes.sent} takes in the session`);

  // The page signs in through the one-time link (R3).
  const link = (await call("POST", "/session/web-link")).body as { url: string };
  const webSecret = new URL(link.url).hash.replace("#link=", "");
  const convex = new ConvexHttpClient(CONVEX);
  const token = await convex.action(api.auth.signIn, { link: webSecret });
  check(token.startsWith("fw_"), "the web link signs the page in");
  check(await convex.action(api.auth.signIn, { link: webSecret }).then(() => false, () => true), "the link works only once");
  const blocked = await convex.query(api.training.overview, { token });
  check(blocked?.blocked?.code === "not_arrived", `Go waits for every take: ${blocked?.blocked?.message ?? ""}`.replace(/\d+ takes/, "N takes"));

  const put = async (t: (typeof takes)[number], body: Buffer) => {
    const up = (await call("POST", `/session/takes/${t.id}/upload`)).body as { url: string; method: string; headers: Record<string, string> };
    return fetch(up.url, { method: up.method, headers: up.headers, body: new Uint8Array(body) });
  };
  const corrupt = Buffer.from(takes[0].audio);
  corrupt[100] ^= 0xff;
  check((await put(takes[0], corrupt)).status === 400, "the store refuses audio that does not match its checksum");
  for (const t of live) {
    const r = await put(t, t.audio);
    if (!r.ok) throw new Error(`upload ${t.id}: ${r.status}`);
    const done = await call("POST", `/session/takes/${t.id}/uploaded`, { sha256: sha256(t.audio), bytes: t.audio.length });
    if (done.status !== 200) throw new Error(`uploaded ${t.id}: ${JSON.stringify(done.body)}`);
  }
  const s1 = (await call("GET", "/session")).body as { client_id: string; takes: { sent: number; arrived: number; left_to_look_at: number } };
  check(s1.takes.arrived === live.length && s1.takes.sent === live.length, `arrived ${s1.takes.arrived} of ${s1.takes.sent}`);
  check(s1.client_id === manifest.client_id, "GET /session returns the client_id");

  // 2. Flags (R12..R14) as the page shows them.
  const page = await convex.query(api.web.session, { token });
  if (!page) throw new Error("no session on the page");
  const toCheck = takes.filter((t) => t.toCheck).length;
  check(page.counts.otherLanguage === bulgarian.length && page.counts.leftOut === bulgarian.length, `${page.counts.otherLanguage} takes in another language, left out`);
  check(page.counts.secondLook === 8, `${page.counts.secondLook} takes flagged for a second look (two of three models misheard)`);
  check(page.counts.left === page.lookedAt.of && page.lookedAt.of === toCheck + 8, `left to look at: ${page.counts.left} (To check ${toCheck} and Second look 8)`);
  check(s1.takes.left_to_look_at === page.counts.left, "the app's left_to_look_at is the page's count");
  const pile = (await convex.query(api.web.takes, { token, paginationOpts: { numItems: 100, cursor: null } })).page;
  check(pile.length === page.counts.left && pile.slice(0, toCheck).every((r) => r.toCheck !== null), "the pile lists To check first, then Second look");
  const look = pile.find((r) => r.secondLook && r.toCheck === null);
  if (!look) throw new Error("no second-look take");
  const detail = await convex.query(api.web.take, { token, takeId: look.id });
  check(detail.disputed.length === 2 && detail.disputed.every((d) => d.heard[0].models === 2), "its two names are marked, each heard otherwise by 2 models");
  const wrong = detail.models.map((m) => m.wordsWrong ?? -1);
  check(wrong[0] === 0 && wrong[1] > 0 && wrong[1] === wrong[2], `words wrong per model, in words: ${wrong.join(", ")}`);

  const all = (await convex.query(api.web.takes, { token, filter: "all", sort: "date", order: "asc", paginationOpts: { numItems: 100, cursor: null } })).page;
  const byApp = new Map(all.map((t) => [t.appId, t.id]));
  const audioUrl = await convex.action(api.web.audioUrl, { token, takeId: byApp.get(takes[3].id) ?? "" });
  const ranged = await fetch(audioUrl, { headers: { Range: "bytes=1000-1999" } });
  check(ranged.status === 206 && Buffer.from(await ranged.arrayBuffer()).equals(takes[3].audio.subarray(1000, 2000)), "the player's link serves a byte range (seeking)");

  // 3. Review (R10): answer the To check pile (one stays to review), fix a text, undo a step.
  const checkIds = all.filter((t) => t.toCheck !== null).map((t) => t.id);
  await convex.mutation(api.web.answer, { token, takeIds: checkIds.slice(1), answer: "approve" });
  await convex.mutation(api.web.answer, { token, takeIds: [byApp.get(takes[1].id) ?? ""], answer: "leave_out" });
  const undone = await convex.mutation(api.web.undo, { token });
  check(undone?.length === 1, "undo takes back the last answer only");
  await convex.mutation(api.web.saveText, { token, takeId: byApp.get(takes[2].id) ?? "", text: `${takes[2].text} Again.`, from: takes[2].text, approve: false });
  await convex.mutation(api.web.saveText, { token, takeId: byApp.get(takes[48].id) ?? "", text: "Добро утро, как си днес!", from: takes[48].text, approve: false });
  const after = await convex.query(api.web.session, { token });
  check(after?.counts.left === page.counts.left - (checkIds.length - 1), `left to look at after the answers: ${after?.counts.left ?? -1}`);

  // 4. Collect the fixes (R15, R16), in pieces.
  type Change = { id: string; take_id: string; kind: string; base_text_version: string; text?: string; use?: string };
  const pulled = (await call("GET", "/session/changes")).body as { changes: Change[] };
  // use + reviewed per approved To check take; two texts; and the Bulgarian take, looked at now, as left out.
  const expected = 2 * (checkIds.length - 1) + 2 + 1;
  check(pulled.changes.length === expected, `${pulled.changes.length} changes to pull`);
  const bg = pulled.changes.find((c) => c.take_id === takes[48].id);
  check(bg?.kind === "text" && bg.text === "Добро утро, как си днес!" && bg.base_text_version === "final-48", "a Bulgarian fix arrives intact, against the version sent");
  const bgUse = pulled.changes.filter((c) => c.take_id === takes[48].id && c.kind === "use").map((c) => c.use);
  const untouched = pulled.changes.some((c) => c.take_id === takes[49].id);
  check(bgUse.join() === "left_out" && !untouched, "a take left out for its language reaches the app once looked at, not before");
  const first = pulled.changes.slice(0, 3).map((c) => c.id);
  check((await call("POST", "/session/changes/confirm", { confirmed: first.map((id) => ({ id, outcome: "applied" })) })).status === 200, "confirm the first three");
  check((await call("POST", "/session/changes/confirm", { confirmed: first.map((id) => ({ id, outcome: "applied" })) })).status === 200, "confirming again is a no-op");
  const rest = (await call("GET", "/session/changes")).body as { changes: Change[] };
  check(rest.changes.length === expected - 3, "only the unconfirmed ones are pulled again");
  // The app changed takes[2]'s text since sending, so it keeps its own and declines the web's (R17).
  const confirmed = rest.changes.map((c) =>
    c.take_id === takes[2].id && c.kind === "text" ? { id: c.id, outcome: "declined", text: `${takes[2].text} Kept.`, text_version: "app-final" } : { id: c.id, outcome: "applied" },
  );
  check(confirmed.some((c) => c.outcome === "declined"), "one text change is declined");
  await call("POST", "/session/changes/confirm", { confirmed });
  const kept = await convex.query(api.web.take, { token, takeId: byApp.get(takes[2].id) ?? "" });
  check(kept.text === `${takes[2].text} Kept.` && !kept.editedHere, "the app's own text replaced the declined fix");
  const stale = await convex
    .mutation(api.web.saveText, { token, takeId: byApp.get(takes[2].id) ?? "", text: "a draft from before", from: `${takes[2].text} Again.`, approve: false })
    .then(() => "saved", (e: unknown) => (e instanceof ConvexError ? (e.data as { code: string }).code : "failed"));
  check(stale === "text_changed", "a save from an editor opened before the app kept its text is refused");
  check(((await call("GET", "/session/changes")).body.changes as Change[]).length === 0, "nothing left to pull");

  // 5. Train (R18..R21).
  const o = await convex.query(api.training.overview, { token });
  const turbo = o?.bases.find((b) => b.base === "whisper-large-v3-turbo");
  check(o?.blocked === null && turbo !== undefined, `Go is possible: ${o?.approved.takes ?? 0} approved takes; at most $${((turbo?.atMostCents ?? 0) / 100).toFixed(2)}, about $${((turbo?.aboutCents ?? 0) / 100).toFixed(2)}; ${o?.notLookedAt ?? 0} not looked at`);
  const [runId] = await convex.mutation(api.training.go, { token, bases: ["whisper-large-v3-turbo"] });
  log(`run ${runId} asked for`);
  const t0 = Date.now();
  if (RESTART) {
    await until("the run to train", 600, async () => {
      const r = (await convex.query(api.training.overview, { token }))?.runs[0];
      return r?.state === "running" && r.step >= 2;
    });
    log("the run trains: docker compose down, then up");
    execFileSync("docker", ["compose", "down"], { stdio: "ignore" });
    const t1 = Date.now();
    execFileSync("docker", ["compose", "up", "-d", "--wait", "store", "backend", "web"], { stdio: "ignore" });
    log(`up again after ${((Date.now() - t1) / 1000).toFixed(1)} s`);
  }
  let last = "";
  const ended = await until(
    "the run to end",
    REAL ? 1800 : 180,
    async () => {
      const r = (await convex.query(api.training.overview, { token }))?.runs.find((x) => x.id === runId);
      const now = r ? `${r.state}${r.phase ? ` (${r.phase})` : ""} step ${r.step}/${r.steps} loss ${r.loss ?? "-"}` : "";
      if (r && now !== last && (r.step % 10 === 0 || r.state !== "running" || r.phase !== "training")) log(`    ${now}`);
      last = now;
      return r && ["succeeded", "failed", "cancelled", "no_improvement"].includes(r.state) ? r : null;
    },
    REAL ? 5000 : 500,
  );
  check(ended.state === "succeeded", `the run ${ended.state} after ${((Date.now() - t0) / 1000).toFixed(0)} s: step ${ended.step} of ${ended.steps}, ${ended.gpuSeconds} GPU seconds, cost $${(ended.costCents / 100).toFixed(2)}`);
  const fixed = (await convex.query(api.training.overview, { token }))?.fixed;
  check(fixed !== null && fixed !== undefined && (fixed.heldout ?? 0) > 0, `takes fixed for the session: ${fixed?.takes ?? 0}, scored on ${fixed?.heldout ?? 0} held-out`);
  if (!REAL) {
    const stats = (await (await trainerCall("/v1/_stats")).json()) as { runs_started: number; run_requests: number; max_parallel_takes: number };
    check(stats.runs_started === 1 && stats.run_requests >= 2, `one run started for ${stats.run_requests} start requests (a lost reply was retried)`);
    check(stats.max_parallel_takes > 1, `takes were pushed in parallel (up to ${stats.max_parallel_takes} at once)`);
  }

  // 6. Collect the model (R21) as the app will: straight from the trainer, resumed, checksummed.
  const models = (await call("GET", "/session/models")).body.models as { id: string; heldout_wer: { base: number; adapter: number }; package: { manifest: Json; files: { path: string; sha256: string }[] } }[];
  check(models.length === 1, `the session lists one model: held-out WER ${models[0].heldout_wer.base} → ${models[0].heldout_wer.adapter}`);
  const manifestKeys = Object.keys(models[0].package.manifest).sort().join();
  check(manifestKeys === "base,created_at,files,format,heldout_wer,name,runtime,trained_on", `the package manifest has the app spec's fields (${String(models[0].package.manifest.name)})`);
  const dl = (await call("POST", `/session/models/${models[0].id}/download`)).body as { files: { path: string; url: string; sha256: string; bytes: number }[] };
  for (const f of dl.files) {
    const file = join(dir, f.path);
    const half = Math.floor(f.bytes / 2);
    const t1 = Date.now();
    const a = await fetch(f.url, { headers: { Range: `bytes=0-${half - 1}` } });
    check(a.status === 206, `${f.path}: the first half comes as a range`);
    await save(a, file, "w");
    const b = await fetch(f.url, { headers: { Range: `bytes=${statSync(file).size}-` } });
    check(b.status === 206 && (b.headers.get("content-range") ?? "").endsWith(`/${f.bytes}`), `${f.path}: the download resumes at byte ${half}`);
    await save(b, file, "a");
    const hash = createHash("sha256");
    await pipeline(createReadStream(file), hash);
    const digest = hash.digest("hex");
    check(statSync(file).size === f.bytes && digest === f.sha256 && digest === models[0].package.files.find((x) => x.path === f.path)?.sha256, `${f.path}: ${f.bytes} bytes in ${((Date.now() - t1) / 1000).toFixed(0)} s, SHA-256 matches`);
    rmSync(file);
  }
  const bad = await fetch(dl.files[0].url.replace(/signature=[0-9a-f]+/, `signature=${"0".repeat(64)}`), { headers: { Range: "bytes=0-9" } });
  check(bad.status === 403, "a link with a wrong signature is refused");

  // 7. Finish (R22) on the page: read-only, waiting for the model; the app confirms it; deletion follows.
  const liveAudioUrl = await convex.action(api.web.audioUrl, { token, takeId: byApp.get(takes[3].id) ?? "" }); // valid 5 minutes
  await convex.mutation(api.web.finish, { token, dropModels: [] });
  check((await call("GET", "/session")).body.state === "finished", "finished: waiting for Fennec to confirm the model");
  check(await convex.mutation(api.web.answer, { token, takeIds: [byApp.get(takes[5].id) ?? ""], answer: "approve" }).then(() => false, () => true), "the page is read-only after Finish");
  await call("POST", `/session/models/${models[0].id}/confirm`);
  const t2 = Date.now();
  await until("the session's parts to be deleted", 600, async () => {
    const s = await convex.query(api.web.session, { token }).catch(() => null);
    return s === null || (s.id === sessionId && s.state === "deleting" && s.deleting?.audio && s.deleting.trainer);
  });
  log(`audio and the trainer's copy deleted ${((Date.now() - t2) / 1000).toFixed(1)} s after the last confirmation`);

  // Deleted everywhere.
  check((await fetch(liveAudioUrl)).status === 404, "the file store no longer has the audio (a still-valid link answers 404)");
  check((await trainerCall(`/v1/runs/${runId}`)).status === 404, "the trainer no longer knows the run");
  check((await fetch(dl.files[0].url, { headers: { Range: "bytes=0-9" } })).status === 404, "the model's download link answers 404");
  if (REAL) {
    const app = new URL(TRAINER_URL).hostname.split("--")[1].split(".")[0].replace(/-(web|api)$/, "");
    const py = new URL("../../fennec-trainer/.venv/bin/python", import.meta.url).pathname;
    const found = execFileSync(py, ["-c", `import modal,sys\ntry:\n  modal.Volume.from_name(sys.argv[1]).hydrate(); print("exists")\nexcept modal.exception.NotFoundError: print("gone")`, `${app}-${sessionId}`], { encoding: "utf8" }).trim();
    check(found === "gone", `Modal no longer finds the session's volume ${app}-<session>`);
  } else {
    const stats = (await (await trainerCall("/v1/_stats")).json()) as { sessions: string[] };
    check(!stats.sessions.includes(sessionId), "the trainer no longer has the session");
  }

  // Both sessions' rows go once their upload links expired; then nothing of either is stored.
  await until("both sessions to be gone (each waits for its upload links to expire)", 900, async () => (await call("GET", "/session")).status === 404, 5000);
  log(`both sessions deleted ${((Date.now() - t2) / 1000).toFixed(0)} s after the last confirmation`);
  check((await convex.query(api.web.session, { token })) === null, "Convex has no session");
  const orphans = execFileSync("docker", ["compose", "run", "--rm", "-T", "init", "run", "deletion:orphans"], { encoding: "utf8" }).trim();
  check(orphans.endsWith("0"), "the file store holds nothing of either session: the late audio was removed too");

  const logs = execFileSync("docker", ["compose", "logs", "--no-color"], { encoding: "utf8", maxBuffer: 64 * 1024 * 1024 });
  const leaked = takes.filter((t) => logs.includes(t.text.slice(0, 20)) || logs.includes(t.text.split(" ").slice(-3).join(" ")));
  check(leaked.length === 0 && !logs.includes(KEY) && !logs.includes(webSecret) && !logs.includes(SECRET), "no take text, key, link or trainer secret in the containers' logs");
}
