import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { sha256Hex } from "../convex/lib";
import { arrivedSession, setup, type T, user } from "./helpers";

beforeEach(() => {
  vi.useFakeTimers();
});
/** Training through the app deployed from Settings, not a trainer set in .env. */
const bare = () => {
  const f = setup();
  vi.stubEnv("TRAINER_URL", "");
  return f;
};
afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

const TOKEN_ID = "ak-AbCdEfGhIjKlMnOpQrStUv";
const TOKEN_SECRET = "as-ZyXwVuTsRqPoNmLkJiHgFe";
const health = async (t: T) => ((await (await t.fetch("/api/v1/health")).json()) as { modal: string }).modal;
const connect = (t: T, token: string) => t.action(api.settings.connectModal, { token, tokenId: TOKEN_ID, tokenSecret: TOKEN_SECRET });

test("without a token: health says missing, Go is refused, review works (R8)", async () => {
  const { t, objects } = bare();
  const a = await user(t, "a");
  await arrivedSession(t, a, objects);
  expect(await health(t)).toBe("missing");
  expect((await t.query(api.settings.get, { token: a.token })).trainer).toBe(false);
  await expect(t.mutation(api.training.go, { token: a.token, bases: ["whisper-large-v3-turbo"] })).rejects.toThrow(/Modal token/);
  const [take] = (await t.query(api.web.takes, { token: a.token, filter: "all", paginationOpts: { numItems: 1, cursor: null } })).page;
  await t.mutation(api.web.answer, { token: a.token, takeIds: [take.id], answer: "approve" });
});

test("a token deploys the shipped trainer under a name of this server's own; the token is never returned", async () => {
  const { t, deployer } = bare();
  const a = await user(t, "a");
  await connect(t, a.token);
  expect((await t.query(api.settings.get, { token: a.token })).modal?.state).toBe("deploying");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const s = await t.query(api.settings.get, { token: a.token });
  expect(s.modal).toMatchObject({ state: "deployed", tokenIdEnding: "StUv", trainerVersion: "0.1.0+abc123", error: null });
  expect(s.modal?.appName).toMatch(/^fennec-[0-9a-f]{10}$/);
  expect(JSON.stringify(s)).not.toContain(TOKEN_SECRET);
  expect(JSON.stringify(s)).not.toContain(TOKEN_ID);
  expect(await health(t)).toBe("connected");
  expect(deployer.bodies[0]).toMatchObject({ action: "deploy", app: s.modal?.appName, token_id: TOKEN_ID, token_secret: TOKEN_SECRET });
  expect(deployer.bodies[0].trainer_secret.length).toBeGreaterThanOrEqual(32);
  // Go reaches the deployed trainer with its secret.
  const row = await t.run((ctx) => ctx.db.query("modal").first());
  expect(row?.trainerUrl).toBe(`https://ws--${s.modal?.appName}-web.modal.run`);

  // A new trainer version ships: init's check deploys again, the same app.
  deployer.version = "0.2.0+def456";
  expect(await t.action(internal.settings.ensureDeployed, {})).toMatch(/1 deploy/);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect((await t.query(api.settings.get, { token: a.token })).modal).toMatchObject({ state: "deployed", trainerVersion: "0.2.0+def456", appName: s.modal?.appName });
  expect(await t.action(internal.settings.ensureDeployed, {})).toMatch(/0 deploy/);
});

test("a failed deploy is tried three times, then shows its error; the token can be replaced", async () => {
  const { t, deployer } = bare();
  const a = await user(t, "a");
  deployer.fail = "Token rejected";
  await connect(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(deployer.bodies).toHaveLength(3);
  expect((await t.query(api.settings.get, { token: a.token })).modal).toMatchObject({ state: "failed", error: "Token rejected" });
  expect(await health(t)).toBe("missing");
  deployer.fail = null;
  await connect(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect((await t.query(api.settings.get, { token: a.token })).modal?.state).toBe("deployed");
  await expect(t.action(api.settings.connectModal, { token: a.token, tokenId: "nope", tokenSecret: TOKEN_SECRET })).rejects.toThrow(/ak-/);
});

test("remove is refused while a session has takes on Modal, then removes the app and forgets the token", async () => {
  const { t, objects, deployer } = bare();
  const a = await user(t, "a");
  await connect(t, a.token);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  await arrivedSession(t, a, objects);
  await t.mutation(api.training.go, { token: a.token, bases: ["whisper-large-v3-turbo"] });
  await t.finishAllScheduledFunctions(vi.runAllTimers, 1000);
  await expect(t.mutation(api.settings.removeModal, { token: a.token })).rejects.toThrow(/finish or delete it first/);
  await expect(connect(t, a.token)).rejects.toThrow(/finish or delete it first/);
  await a.call("DELETE", "/session");
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  await t.mutation(api.settings.removeModal, { token: a.token });
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(deployer.bodies.at(-1)).toMatchObject({ action: "remove" });
  expect((await t.query(api.settings.get, { token: a.token })).modal).toBeNull();
  expect(await t.run((ctx) => ctx.db.query("modal").collect())).toEqual([]);
  expect(await health(t)).toBe("missing");
});

test("Replace the key: the new key works once shown; the old key, every sign-in and unused link stop", async () => {
  const { t } = bare();
  const a = await user(t, "a");
  const link = (await a.call("POST", "/session/web-link")).body as { url: string }; // no session yet: the page opens on Settings
  expect(link.url).toMatch(/#link=fl_/);
  await t.run(async (ctx) => {
    await ctx.db.insert("webLinks", { userId: a.userId, hash: "f".repeat(64), expiresAt: Date.now() + 60_000 });
  });
  const key = await t.action(api.settings.replaceKey, { token: a.token });
  expect(key).toMatch(/^fk_[A-Za-z0-9_-]{43}$/);
  expect((await t.fetch("/api/v1/session", { headers: { Authorization: `Bearer ${a.key}` } })).status).toBe(401);
  expect((await t.fetch("/api/v1/session", { headers: { Authorization: `Bearer ${key}` } })).status).toBe(404);
  await expect(t.query(api.settings.get, { token: a.token })).rejects.toThrow(/sign in again/);
  expect(await t.run((ctx) => ctx.db.query("webLinks").collect())).toEqual([]);
});

test("monthly limit and reading preferences", async () => {
  const { t } = bare();
  const a = await user(t, "a");
  await t.mutation(api.settings.setMonthlyLimit, { token: a.token, cents: 5000 });
  await t.mutation(api.settings.setPrefs, { token: a.token, textSize: "l", slowPlayback: true });
  expect(await t.query(api.settings.get, { token: a.token })).toMatchObject({ monthlyLimitCents: 5000, textSize: "l", slowPlayback: true, spentThisMonthCents: 0, expiryDays: 3 });
  await expect(t.mutation(api.settings.setMonthlyLimit, { token: a.token, cents: -1 })).rejects.toThrow(/whole cents/);
  await expect(t.mutation(api.settings.setMonthlyLimit, { token: a.token, cents: 1.5 })).rejects.toThrow(/whole cents/);
});

test("a key replacement and a web link check the sign-in or key in the transaction that writes them", async () => {
  const { t } = bare();
  const a = await user(t, "a");
  const signIn = await sha256Hex(a.token);
  // Two replacements that both got past their check before either wrote: only the first writes a key.
  await t.mutation(internal.auth.setKey, { hash: "1".repeat(64), ending: "AAAA", signInHash: signIn });
  await expect(t.mutation(internal.auth.setKey, { hash: "2".repeat(64), ending: "BBBB", signInHash: signIn })).rejects.toThrow(/sign in again/);
  expect((await t.run((ctx) => ctx.db.query("keys").collect())).map((k) => k.hash)).toEqual(["1".repeat(64)]);
  // A web link asked for with the old key, written after the replacement, is refused.
  await expect(t.mutation(internal.auth.addWebLink, { userId: a.userId, keyHash: await sha256Hex(a.key), hash: "f".repeat(64) })).rejects.toThrow(/valid key/);
  expect(await t.run((ctx) => ctx.db.query("webLinks").collect())).toEqual([]);
  // init's key command (no sign-in) still replaces it.
  await t.mutation(internal.auth.setKey, { hash: "3".repeat(64) });
});

test("one Modal operation at a time; a failed removal keeps the token to try again; a stale step changes nothing", async () => {
  const { t, deployer } = bare();
  const a = await user(t, "a");
  await connect(t, a.token);
  // The deploy is still going: Remove and Replace wait for it.
  await expect(t.mutation(api.settings.removeModal, { token: a.token })).rejects.toThrow(/being deployed/);
  await expect(connect(t, a.token)).rejects.toThrow(/being deployed/);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const deployed = await t.run((ctx) => ctx.db.query("modal").first());
  expect(deployed?.state).toBe("deployed");

  // The deployer is down for the removal: tried three times, then the token stays.
  deployer.fail = "the deployer cannot be reached";
  await t.mutation(api.settings.removeModal, { token: a.token });
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(deployer.bodies.filter((b) => b.action === "remove")).toHaveLength(3);
  expect((await t.query(api.settings.get, { token: a.token })).modal).toMatchObject({ state: "remove_failed", error: "the deployer cannot be reached" });
  expect((await t.run((ctx) => ctx.db.query("modal").first()))?.tokenSecret).toBe(TOKEN_SECRET);
  expect(await health(t)).toBe("missing"); // nothing trains on it meanwhile

  // A step of an earlier operation (the deploy's) changes nothing now.
  await t.mutation(internal.settings.update, { userId: a.userId, op: deployed?.op ?? 0, patch: {}, forget: true });
  await t.mutation(internal.settings.jobFailed, { userId: a.userId, op: deployed?.op ?? 0, error: "late" });
  expect((await t.run((ctx) => ctx.db.query("modal").first()))?.state).toBe("remove_failed");

  // Remove again, with the deployer back: the app goes, then the token.
  deployer.fail = null;
  await t.mutation(api.settings.removeModal, { token: a.token });
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await t.run((ctx) => ctx.db.query("modal").collect())).toEqual([]);
});
