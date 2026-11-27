// What the tests share: a backend (convex-test) with a fake file store and a fake trainer behind fetch.
import { convexTest } from "convex-test";
import { vi } from "vitest";
import { api } from "../convex/_generated/api";
import { sha256Hex } from "../convex/lib";
import schema from "../convex/schema";
import { type FakeTrainer, fakeTrainer } from "../scripts/fake-trainer";

const modules = import.meta.glob("../convex/**/*.ts");

export const STORE = "http://store:3900";
export const TRAINER = "http://trainer.test";
export const TRAINER_SECRET = "s".repeat(32);
export const DEPLOYER = "http://deployer:8000";
export const DEPLOYER_SECRET = "d".repeat(64);

/** The file store (object key -> bytes) and the trainer (scripts/fake-trainer.ts, as server.py answers). */
export function fakes() {
  const objects = new Map<string, Uint8Array>();
  const trainer = fakeTrainer(TRAINER_SECRET, { stepMs: 1000, steps: 10 });
  const calls: string[] = [];
  const store = { down: false }; // when true, the file store refuses deletes (503)
  // The deployer container (docker/deployer.py): jobs finish at once, or fail when told to.
  // What it deploys answers at https://ws--<app>-web.modal.run with the secret it was given.
  const deployer = {
    version: "0.1.0+abc123",
    fail: null as string | null,
    jobs: new Map<string, Record<string, unknown>>(),
    bodies: [] as Record<string, string>[],
    trainer: null as FakeTrainer | null,
  };

  vi.stubGlobal("fetch", async (input: string | URL | Request, init?: RequestInit) => {
    const req = new Request(input, init);
    const url = new URL(req.url);
    if (url.origin === STORE) {
      const key = decodeURIComponent(url.pathname.replace(/^\/audio\/?/, ""));
      if (req.method === "GET" && key === "") {
        const prefix = url.searchParams.get("prefix") ?? "";
        const keys = [...objects.keys()].filter((k) => k.startsWith(prefix));
        return new Response(`<ListBucketResult>${keys.map((k) => `<Key>${k}</Key>`).join("")}</ListBucketResult>`);
      }
      if (req.method === "GET") {
        const o = objects.get(key);
        return o ? new Response(o as Uint8Array<ArrayBuffer>, { headers: { "content-length": String(o.byteLength) } }) : new Response("", { status: 404 });
      }
      if (req.method === "DELETE") {
        if (store.down) return new Response("", { status: 503 });
        objects.delete(key);
        return new Response(null, { status: 204 });
      }
    }
    if (url.origin === DEPLOYER) {
      if (req.headers.get("authorization") !== `Bearer ${DEPLOYER_SECRET}`) return new Response("{}", { status: 401 });
      if (url.pathname === "/version") return Response.json({ version: deployer.version });
      if (req.method === "POST" && url.pathname === "/jobs") {
        const body = (await req.json()) as Record<string, string>;
        deployer.bodies.push(body);
        if (body.action === "deploy" && !deployer.fail) deployer.trainer = fakeTrainer(body.trainer_secret, { stepMs: 1000, steps: 10 });
        const job = String(deployer.jobs.size + 1).padStart(32, "0");
        deployer.jobs.set(job, deployer.fail ? { state: "failed", error: deployer.fail } : body.action === "deploy" ? { state: "done", url: `https://ws--${body.app}-web.modal.run`, version: deployer.version } : { state: "done" });
        return Response.json({ job }, { status: 202 });
      }
      const job = deployer.jobs.get(url.pathname.split("/")[2] ?? "");
      return job ? Response.json(job) : Response.json({ error: "not_found" }, { status: 404 });
    }
    const deployed = url.hostname.endsWith(".modal.run") ? deployer.trainer : null;
    if (url.origin === TRAINER || deployed) {
      calls.push(`${req.method} ${url.pathname}`);
      const r = await (deployed ?? trainer).handle(req);
      if (r === "drop") throw new TypeError("fetch failed: the connection closed");
      return r;
    }
    throw new Error(`unexpected fetch ${req.method} ${req.url}`);
  });
  return { objects, trainer, calls, deployer, store };
}

export function setup() {
  vi.stubEnv("S3_ENDPOINT", STORE);
  vi.stubEnv("S3_PUBLIC_ENDPOINT", "http://127.0.0.1:3900");
  vi.stubEnv("S3_BUCKET", "audio");
  vi.stubEnv("S3_REGION", "garage");
  vi.stubEnv("S3_ACCESS_KEY_ID", "GK0123456789abcdef01234567");
  vi.stubEnv("S3_SECRET_ACCESS_KEY", "b".repeat(64));
  vi.stubEnv("WEB_URL", "http://127.0.0.1:8770");
  vi.stubEnv("TRAINER_URL", TRAINER);
  vi.stubEnv("TRAINER_SECRET", TRAINER_SECRET);
  vi.stubEnv("DEPLOYER_URL", DEPLOYER);
  vi.stubEnv("DEPLOYER_SECRET", DEPLOYER_SECRET);
  return { t: convexTest(schema, modules), ...fakes() };
}

export type T = ReturnType<typeof setup>["t"];

/** A user with an API key and a web sign-in token. */
export async function user(t: T, name: string, limitCents = 2000) {
  const key = `fk_${name}_key_0123456789abcdef`;
  const token = `fw_${name}_web_0123456789abcdef`;
  const keyHash = await sha256Hex(key);
  const tokenHash = await sha256Hex(token);
  const userId = await t.run(async (ctx) => {
    const id = await ctx.db.insert("users", { monthlyLimitCents: limitCents });
    await ctx.db.insert("keys", { userId: id, hash: keyHash });
    await ctx.db.insert("webSignIns", { userId: id, hash: tokenHash, expiresAt: Date.now() + 3_600_000 });
    return id;
  });
  const call = async (method: string, path: string, body?: unknown) => {
    const r = await t.fetch(`/api/v1${path}`, {
      method,
      headers: { Authorization: `Bearer ${key}` },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    return { status: r.status, body: (await r.json()) as Record<string, unknown> & { error?: { code: string } } };
  };
  return { userId: userId, key, token, call };
}

/** A short 16 kHz mono 16-bit PCM WAV, different for each seed. */
export async function wav(seed: number, samples = 100): Promise<{ bytes: Uint8Array; sha256: string }> {
  const bytes = new Uint8Array(44 + samples * 2);
  const dv = new DataView(bytes.buffer);
  const tag = (o: number, t: string) => {
    for (let i = 0; i < t.length; i++) bytes[o + i] = t.charCodeAt(i);
  };
  tag(0, "RIFF");
  dv.setUint32(4, 36 + samples * 2, true);
  tag(8, "WAVE");
  tag(12, "fmt ");
  dv.setUint32(16, 16, true);
  dv.setUint16(20, 1, true); // PCM
  dv.setUint16(22, 1, true);
  dv.setUint32(24, 16000, true);
  dv.setUint32(28, 32000, true);
  dv.setUint16(32, 2, true);
  dv.setUint16(34, 16, true);
  tag(36, "data");
  dv.setUint32(40, samples * 2, true);
  for (let i = 0; i < samples; i++) dv.setInt16(44 + i * 2, ((i * seed * 37) % 2000) - 1000, true);
  return { bytes, sha256: await sha256Hex(bytes) };
}

export async function manifest(n: number, over: Record<string, unknown> = {}) {
  const takes = [];
  for (let i = 0; i < n; i++) {
    const a = await wav(i + 1);
    takes.push({
      id: `take-${i}`,
      created_at: "2026-11-20T10:00:00Z",
      duration_seconds: 2.5,
      text: `text ${i}`,
      text_version: `v${i}`,
      state: i === 0 ? "to_review" : "approved",
      to_check: i === 0 ? "rewrote" : null,
      reviewed: false,
      transcriptions: [{ model: "m", text: `heard ${i}` }],
      audio: { bytes: a.bytes.byteLength, sha256: a.sha256 },
      ...over,
    });
  }
  return { format: 1, language: "en", takes };
}

/** A session whose takes all arrived, with their audio in the fake store. */
export async function arrivedSession(t: T, u: Awaited<ReturnType<typeof user>>, objects: Map<string, Uint8Array>, n = 4) {
  const r = await u.call("POST", "/session", await manifest(n));
  const sessionId = r.body.id as string;
  for (let i = 0; i < n; i++) {
    const a = await wav(i + 1);
    objects.set(`${u.userId}/${sessionId}/take-${i}.wav`, a.bytes);
    const up = await u.call("POST", `/session/takes/take-${i}/uploaded`, { sha256: a.sha256, bytes: a.bytes.byteLength });
    if (up.status !== 200) throw new Error(`upload ${i}: ${up.status}`);
  }
  return sessionId;
}

/** Save on the page, from an editor opened on the take's text as it is now. */
export async function save(t: T, token: string, takeId: string, text: string, approve = false) {
  const from = (await t.query(api.web.take, { token, takeId })).text;
  await t.mutation(api.web.saveText, { token, takeId, text, from, approve });
}
