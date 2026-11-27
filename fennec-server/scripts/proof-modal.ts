// Proof: the server deploys the training code to the user's Modal account from a token pasted into
// Settings, trains through it, and removes it again (docs/spec.md#settings). Costs one cancelled run on
// Modal (a container's start-up) and the deploy's image build.
//
//   FENNEC_KEY=fk_… node scripts/proof-modal.ts
//
// Needs the stack running with no trainer in .env (so the deployed one is used), the Modal login in
// ~/.modal.toml (read here, never printed), and ../fennec-trainer/.venv for checking Modal's side.
// Prints IDs, states and timings only.
import { ConvexHttpClient } from "convex/browser";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { api } from "../convex/_generated/api.js";

const URL_ = "http://127.0.0.1:3211/api/v1";
const KEY = process.env.FENNEC_KEY ?? "";
const started = Date.now();
const log = (m: string) => console.log(`${((Date.now() - started) / 1000).toFixed(1).padStart(7)} s  ${m}`);
function check(ok: boolean, what: string): asserts ok {
  if (!ok) throw new Error(`FAILED: ${what}`);
  log(`ok  ${what}`);
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));
const call = async (method: string, path: string, body?: unknown) => {
  const r = await fetch(`${URL_}${path}`, { method, headers: { Authorization: `Bearer ${KEY}`, "Content-Type": "application/json" }, body: body === undefined ? undefined : JSON.stringify(body) });
  return { status: r.status, body: (await r.json()) as Record<string, unknown> };
};
async function until<T>(what: string, seconds: number, f: () => Promise<T | null | false | undefined>): Promise<T> {
  const end = Date.now() + seconds * 1000;
  for (;;) {
    const v = await f();
    if (v) return v;
    if (Date.now() > end) throw new Error(`FAILED: timed out waiting for ${what}`);
    await sleep(3000);
  }
}
const py = new URL("../../fennec-trainer/.venv/bin/python", import.meta.url).pathname;
const modal = (code: string, ...args: string[]) => execFileSync(py, ["-c", code, ...args], { encoding: "utf8" }).trim();

// The active profile's token, from ~/.modal.toml.
const toml = readFileSync(`${homedir()}/.modal.toml`, "utf8");
const profile = toml.split(/^\[/m).find((p) => /active\s*=\s*true/.test(p)) ?? toml;
const field = (k: string) => new RegExp(`${k}\\s*=\\s*"([^"]+)"`).exec(profile)?.[1] ?? "";
const tokenId = field("token_id");
const tokenSecret = field("token_secret");
if (!KEY || !tokenId || !tokenSecret) throw new Error("set FENNEC_KEY, and log in to Modal (~/.modal.toml)");

const health = async () => ((await (await fetch(`${URL_}/health`)).json()) as { modal: string }).modal;

// Settings is reachable before any session: the app's link opens the page.
if ((await call("GET", "/session")).status === 200) {
  await call("DELETE", "/session");
  await until("an earlier session to go", 900, async () => (await call("GET", "/session")).status === 404);
}
const before = await health();
log(`health before: modal ${before}${before === "connected" ? " (a token from an earlier proof; pasting it again replaces it)" : ""}`);
const link = (await call("POST", "/session/web-link")).body as { url: string };
const convex = new ConvexHttpClient("http://127.0.0.1:3210");
const token = await convex.action(api.auth.signIn, { link: new URL(link.url).hash.replace("#link=", "") });
await convex.action(api.settings.connectModal, { token, tokenId, tokenSecret });
log("token pasted into Settings; deploying");
const deployed = await until("the deploy", 1200, async () => {
  const m = (await convex.query(api.settings.get, { token })).modal;
  return m && (m.state === "deployed" || m.state === "failed") ? m : null;
});
check(deployed.state === "deployed", `deployed as ${deployed.appName}: training code ${deployed.trainerVersion ?? "?"}${deployed.error ? `, error ${deployed.error}` : ""}`);
const settings = JSON.stringify(await convex.query(api.settings.get, { token }));
check(!settings.includes(tokenSecret) && !settings.includes(tokenId) && settings.includes(tokenId.slice(-4)), "Settings shows the token ID's last 4 characters only");
check((await health()) === "connected", "health: modal connected");
const app = deployed.appName;
const apps = JSON.parse(modal("import json,subprocess,sys;print(subprocess.run([sys.executable,'-m','modal','app','list','--json'],capture_output=True,text=True).stdout)")) as Record<string, string>[];
check(apps.some((a) => a.description === app && a.state === "deployed"), `Modal lists the app ${app} as deployed`);

const NAMES = ["Zorvex", "Quillmar", "Brintaloo", "Kesswick", "Thoravin", "Mallorquin", "Vexbridge", "Oonagh"];
const VERBS = ["called", "emailed", "visited", "thanked", "invited", "warned", "paid", "met"];
const PLACES = ["at the harbor", "before lunch", "on Tuesday", "near the station", "after the meeting", "in Glenmorrow"];

// Train through it: Go, then Cancel once the trainer runs it; delete; the session's volume goes.
const takes = Array.from({ length: 48 }, (_, i) => {
  const samples = new Int16Array(16000).map((_, k) => Math.round(Math.sin((k * (i + 3)) / 7) * 3000));
  const head = Buffer.alloc(44);
  head.write("RIFF", 0);
  head.writeUInt32LE(36 + samples.byteLength, 4);
  head.write("WAVEfmt ", 8);
  head.writeUInt32LE(16, 16);
  head.writeUInt16LE(1, 20);
  head.writeUInt16LE(1, 22);
  head.writeUInt32LE(16000, 24);
  head.writeUInt32LE(32000, 28);
  head.writeUInt16LE(2, 32);
  head.writeUInt16LE(16, 34);
  head.write("data", 36);
  head.writeUInt32LE(samples.byteLength, 40);
  const audio = Buffer.concat([head, Buffer.from(samples.buffer)]);
  // Varied sentences: the trainer leaves out training texts too like a held-out one, and needs every slice.
  const text = `${NAMES[i % 8]} ${VERBS[(i * 3) % 8]} ${NAMES[(i * 5 + 1) % 8]} ${PLACES[i % 6]}.`;
  return { id: `p${i}`, text, audio, sha256: createHash("sha256").update(audio).digest("hex") };
});
const opened = await call("POST", "/session", {
  format: 1,
  language: "en",
  takes: takes.map((t, i) => ({ id: t.id, created_at: "2026-11-25T10:00:00Z", duration_seconds: 1, text: t.text, text_version: `v${i}`, state: "approved", to_check: null, reviewed: false, transcriptions: [{ model: "m", text: t.text }], audio: { bytes: t.audio.length, sha256: t.sha256 } })),
});
const sessionId = opened.body.id as string;
for (const t of takes) {
  const up = (await call("POST", `/session/takes/${t.id}/upload`)).body as { url: string; headers: Record<string, string> };
  await fetch(up.url, { method: "PUT", headers: up.headers, body: new Uint8Array(t.audio) });
  await call("POST", `/session/takes/${t.id}/uploaded`, { sha256: t.sha256, bytes: t.audio.length });
}
const [runId] = await convex.mutation(api.training.go, { token, bases: ["whisper-large-v3-turbo"] });
const run = async () => (await convex.query(api.training.overview, { token }))?.runs.find((r) => r.id === runId);
const submitted = await until("the trainer to have the run", 600, async () => {
  const r = await run();
  return r && r.state !== "starting" && r.state !== "waiting" ? r : null;
});
const fixed = (await convex.query(api.training.overview, { token }))?.fixed;
check(true, `the deployed trainer took the takes (split: ${fixed?.takes ?? 0} takes, ${fixed?.heldout ?? 0} held out) and the run: ${submitted.state}`);
await convex.mutation(api.training.cancelRun, { token, runId });
const ended = await until("the cancel", 600, async () => {
  const r = await run();
  return r && ["cancelled", "failed", "succeeded", "no_improvement"].includes(r.state) ? r : null;
});
check(ended.state === "cancelled", `cancelled through the trainer: ${ended.gpuSeconds} GPU seconds, $${(ended.costCents / 100).toFixed(2)}`);
await call("DELETE", "/session");
await until("the session's trainer copy to be deleted", 600, async () => {
  const s = await convex.query(api.web.session, { token });
  return s === null || (s.id === sessionId && s.deleting?.trainer);
});
const volume = modal("import modal,sys\ntry:\n  modal.Volume.from_name(sys.argv[1]).hydrate(); print('exists')\nexcept modal.exception.NotFoundError: print('gone')", `${app}-${sessionId}`);
check(volume === "gone", "the session's volume on Modal is gone");

// Remove: stops the app and deletes its Dict and volumes; the token is forgotten.
await until("the session's row to go (its upload links expire)", 600, async () => (await call("GET", "/session")).status === 404);
await convex.mutation(api.settings.removeModal, { token });
await until("the removal", 600, async () => (await convex.query(api.settings.get, { token })).modal === null);
check((await health()) === "missing", "removed: health says missing, Settings has no token");
const left = modal(
  "import json,subprocess,sys\nv=json.loads(subprocess.run([sys.executable,'-m','modal','volume','list','--json'],capture_output=True,text=True).stdout)\na=json.loads(subprocess.run([sys.executable,'-m','modal','app','list','--json'],capture_output=True,text=True).stdout)\nprint(sum(1 for x in v if str(x.get('name','')).startswith(sys.argv[1]+'-')), [x.get('state') for x in a if x.get('description')==sys.argv[1]])",
  app,
);
check(left.startsWith("0 ") && !left.includes("deployed"), `nothing of ${app} left on Modal (volumes, app states): ${left}`);
log(`PASSED in ${((Date.now() - started) / 1000).toFixed(0)} s`);
