import { afterEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { arrivedSession, manifest, save, setup, user, wav } from "./helpers";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
  vi.useRealTimers();
});

describe("access", () => {
  test("health needs no key; everything else needs a valid one", async () => {
    const { t } = setup();
    const h = await t.fetch("/api/v1/health");
    expect(await h.json()).toEqual({ format: 1, server_version: "0.1.0", modal: "connected" });
    expect((await t.fetch("/api/v1/session")).status).toBe(401);
    const wrong = await t.fetch("/api/v1/session", { headers: { Authorization: "Bearer fk_not_a_real_key_0123456789" } });
    expect(wrong.status).toBe(401);
    expect((await (await user(t, "a")).call("GET", "/session")).status).toBe(404);
  });

  test("a key reaches only its own user's session, models and changes", async () => {
    const { t, objects } = setup();
    const a = await user(t, "a");
    const b = await user(t, "b");
    await arrivedSession(t, a, objects);
    expect((await b.call("GET", "/session")).status).toBe(404);
    expect((await b.call("POST", "/session/takes/take-1/upload")).status).toBe(404);
    // A web edit by A makes a change; B can neither see nor confirm it.
    const takes = await t.query(api.web.takes, { token: a.token, filter: "all", sort: "date", order: "asc", paginationOpts: { numItems: 10, cursor: null } });
    await save(t, a.token, takes.page[1].id, "fixed");
    const changes = (await a.call("GET", "/session/changes")).body.changes as { id: string }[];
    expect(changes).toHaveLength(1);
    expect((await b.call("POST", "/session/changes/confirm", { confirmed: [{ id: changes[0].id, outcome: "applied" }] })).status).toBe(404);
    // B's web sign-in cannot edit A's take either.
    await b.call("POST", "/session", await manifest(1));
    await expect(save(t, b.token, takes.page[1].id, "x")).rejects.toThrow(/no such take/);
    await expect(t.mutation(api.web.answer, { token: b.token, takeIds: [takes.page[1].id], answer: "approve" })).rejects.toThrow(/no such take/);
    await expect(t.query(api.web.take, { token: b.token, takeId: takes.page[1].id })).rejects.toThrow(/no such take/);
    await expect(t.action(api.web.audioUrl, { token: b.token, takeId: takes.page[1].id })).rejects.toThrow(/no such take/);
    // The table by A's session ID lists nothing for B.
    const sessionA = (await t.query(api.web.session, { token: a.token }))?.id;
    if (!sessionA) throw new Error("no session");
    const byId = await t.query(api.web.takes, { token: b.token, sessionId: sessionA, filter: "all", paginationOpts: { numItems: 10, cursor: null } });
    expect(byId.page).toEqual([]);
    expect((await t.query(api.web.takes, { token: a.token, sessionId: sessionA, filter: "all", paginationOpts: { numItems: 10, cursor: null } })).page).toHaveLength(4);
  });

  test("the web link signs in once, within 60 seconds", async () => {
    vi.useFakeTimers();
    const { t, objects } = setup();
    const a = await user(t, "a");
    await arrivedSession(t, a, objects);
    const link = (await a.call("POST", "/session/web-link")).body as { url: string; expires_at: string };
    expect(link.url).toMatch(/^http:\/\/127\.0\.0\.1:8770\/#link=fl_/);
    const secret = link.url.split("#link=")[1];
    const token = await t.action(api.auth.signIn, { link: secret });
    expect((await t.query(api.web.session, { token }))?.arriving.arrived).toBe(4);
    await expect(t.action(api.auth.signIn, { link: secret })).rejects.toThrow(/used or is too old/);
    const late = ((await a.call("POST", "/session/web-link")).body.url as string).split("#link=")[1];
    vi.advanceTimersByTime(61_000);
    await expect(t.action(api.auth.signIn, { link: late })).rejects.toThrow(/used or is too old/);
    await expect(t.query(api.web.session, { token: "fw_made_up_token_0123456789" })).rejects.toThrow(/sign in again/);
  });
});

describe("session manifest", () => {
  test("refuses what it does not understand", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    const bad = async (body: unknown) => (await a.call("POST", "/session", body)).body.error?.code;
    expect(await bad({ ...(await manifest(1)), format: 2 })).toBe("format");
    expect(await bad({ ...(await manifest(1)), extra: 1 })).toBe("invalid");
    expect(await bad(await manifest(1, { state: "left_out" }))).toBe("invalid");
    expect(await bad(await manifest(1, { state: "approved", to_check: "rewrote" }))).toBe("invalid");
    expect(await bad(await manifest(2, { id: "same" }))).toBe("invalid");
    expect(await bad(await manifest(1, { id: "../escape" }))).toBe("invalid");
    expect(await bad(await manifest(1, { audio: { bytes: 10, sha256: "nothex" } }))).toBe("invalid");
    expect(await bad(await manifest(1, { created_at: "yesterday" }))).toBe("invalid");
    expect(await bad(await manifest(1, { text: "x".repeat(20_001) }))).toBe("invalid");
    const notJson = await t.fetch("/api/v1/session", { method: "POST", headers: { Authorization: `Bearer ${a.key}` }, body: "{" });
    expect(notJson.status).toBe(400);
    expect((await a.call("GET", "/session")).status).toBe(404); // nothing was created
  });

  test("one open session per user, with counts", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    const r = await a.call("POST", "/session", await manifest(3));
    expect(r.status).toBe(201);
    expect(r.body.takes).toEqual({ sent: 3, arrived: 0, to_review: 1, approved: 2, left_out: 0, left_to_look_at: 1 });
    expect(r.body.client_id).toBeNull();
    expect((await a.call("POST", "/session", await manifest(1))).status).toBe(409);
  });

  test("a retry with the open session's client_id answers that session instead of 409", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    const m = { ...(await manifest(3)), client_id: "attempt-7f3a" };
    const first = await a.call("POST", "/session", m);
    expect(first.status).toBe(201);
    expect(first.body.client_id).toBe("attempt-7f3a");
    const again = await a.call("POST", "/session", m); // the first reply was lost
    expect(again.status).toBe(200);
    expect(again.body.id).toBe(first.body.id);
    expect((again.body.takes as { sent: number }).sent).toBe(3);
    expect((await a.call("GET", "/session")).body.client_id).toBe("attempt-7f3a");
    expect((await a.call("POST", "/session", { ...m, client_id: "another" })).status).toBe(409);
    expect((await a.call("POST", "/session", { ...(await manifest(1)), client_id: "" })).body.error?.code).toBe("invalid");
  });

  test("a retry while the first attempt still stores its takes is told to ask again; no call sees the half-stored session", async () => {
    vi.useFakeTimers();
    const { t } = setup();
    const a = await user(t, "a");
    const m = { ...(await manifest(3)), client_id: "attempt-1" };
    // The first attempt opened the session and is still storing its chunks of takes.
    const { sessionId } = await t.mutation(internal.app.createSession, { userId: a.userId, language: "en", clientId: "attempt-1", takesSent: 3 });
    const retry = await a.call("POST", "/session", m);
    expect(retry.status).toBe(409);
    expect(retry.body.error?.code).toBe("importing");
    expect((await a.call("GET", "/session")).status).toBe(404);
    expect((await a.call("POST", "/session", { ...m, client_id: "attempt-2" })).body.error?.code).toBe("session_exists");
    expect(await t.query(api.web.session, { token: a.token })).toBeNull();
    // The first attempt fails and abandons it: the retry then opens a session of its own, whole.
    await t.mutation(internal.app.abandon, { userId: a.userId, sessionId });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const again = await a.call("POST", "/session", m);
    expect(again.status).toBe(201);
    expect(again.body.id).not.toBe(sessionId);
    expect((await a.call("GET", "/session")).body).toMatchObject({ id: again.body.id, client_id: "attempt-1", takes: { sent: 3 } });
  });

  test("an import whose request was lost is deleted after 15 minutes", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    const { t } = setup();
    const a = await user(t, "a");
    await t.mutation(internal.app.createSession, { userId: a.userId, language: "en", clientId: "attempt-1", takesSent: 3 });
    await t.mutation(internal.deletion.sweep, {});
    expect((await t.run((ctx) => ctx.db.query("sessions").first()))?.state).toBe("open");
    vi.advanceTimersByTime(15 * 60_000);
    await t.mutation(internal.deletion.sweep, {});
    expect((await t.run((ctx) => ctx.db.query("sessions").first()))?.state).toBe("deleting");
    expect((await a.call("POST", "/session", await manifest(1))).status).toBe(201);
    vi.useFakeTimers();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("text_version is any non-empty string", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    expect((await a.call("POST", "/session", await manifest(1, { text_version: "" }))).body.error?.code).toBe("invalid");
    expect((await a.call("POST", "/session", await manifest(1, { text_version: "final 3 · ü" }))).status).toBe(201);
  });
});

describe("withdraw", () => {
  test("DELETE a take: its record, changes and audio go, the counts follow, Go no longer waits for it", async () => {
    const { t, objects } = setup();
    const a = await user(t, "a");
    const sid = (await a.call("POST", "/session", await manifest(3))).body.id as string;
    for (const i of [1, 2]) {
      const w = await wav(i + 1);
      objects.set(`${a.userId}/${sid}/take-${i}.wav`, w.bytes);
      await a.call("POST", `/session/takes/take-${i}/uploaded`, { sha256: w.sha256, bytes: w.bytes.byteLength });
    }
    objects.set(`${a.userId}/${sid}/take-0.wav`, new Uint8Array(10)); // a late upload of the take withdrawn
    const takes = await t.query(api.web.takes, { token: a.token, filter: "all", paginationOpts: { numItems: 10, cursor: null } });
    const take0 = takes.page.find((x) => x.appId === "take-0")?.id ?? "";
    await save(t, a.token, take0, "fixed");
    expect((await t.query(api.training.overview, { token: a.token }))?.blocked?.code).toBe("not_arrived");
    const r = await a.call("DELETE", "/session/takes/take-0");
    expect(r.status).toBe(200);
    expect(r.body.takes).toEqual({ sent: 2, arrived: 2, to_review: 0, approved: 2, left_out: 0, left_to_look_at: 0 });
    expect(r.body.changes_unconfirmed).toBe(0);
    expect(objects.has(`${a.userId}/${sid}/take-0.wav`)).toBe(false);
    expect((await t.query(api.training.overview, { token: a.token }))?.blocked).toBeNull();
    expect((await t.query(api.web.session, { token: a.token }))?.lookedAt).toEqual({ done: 0, of: 0 });
    await expect(t.query(api.web.take, { token: a.token, takeId: take0 })).rejects.toThrow(/no such take/);
    expect((await a.call("DELETE", "/session/takes/take-0")).status).toBe(404);
    expect((await a.call("GET", "/session/changes")).body.changes).toEqual([]);
  });

  test("refused once the takes are fixed for training", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    const sid = (await a.call("POST", "/session", await manifest(2))).body.id as string;
    await t.run(async (ctx) => {
      const id = ctx.db.normalizeId("sessions", sid);
      if (id) await ctx.db.patch(id, { dataset: "frozen" });
    });
    expect((await a.call("DELETE", "/session/takes/take-1")).body.error?.code).toBe("dataset_frozen");
  });
});

describe("upload", () => {
  test("a short-lived signed link with the take's checksum", async () => {
    const { t } = setup();
    const a = await user(t, "a");
    await a.call("POST", "/session", await manifest(2));
    const up = (await a.call("POST", "/session/takes/take-1/upload")).body as { url: string; method: string; headers: Record<string, string> };
    expect(up.method).toBe("PUT");
    expect(up.url).toMatch(/^http:\/\/127\.0\.0\.1:3900\/audio\/.+\/take-1\.wav\?X-Amz-Expires=300&/);
    expect(up.url).toContain("X-Amz-SignedHeaders=host%3Bx-amz-checksum-sha256");
    const sha = (await wav(2)).sha256;
    expect(Buffer.from(up.headers["x-amz-checksum-sha256"], "base64").toString("hex")).toBe(sha);
    expect((await a.call("POST", "/session/takes/nope/upload")).status).toBe(404);
  });

  test("uploaded checks the stored bytes; a bad file is deleted and asked for again", async () => {
    const { t, objects } = setup();
    const a = await user(t, "a");
    const sid = (await a.call("POST", "/session", await manifest(2))).body.id as string;
    const good = await wav(2);
    const body = { sha256: good.sha256, bytes: good.bytes.byteLength };
    expect((await a.call("POST", "/session/takes/take-1/uploaded", body)).body.error?.code).toBe("not_uploaded");
    expect((await a.call("POST", "/session/takes/take-1/uploaded", { ...body, bytes: 5 })).body.error?.code).toBe("mismatch");
    const key = `${a.userId}/${sid}/take-1.wav`;
    objects.set(key, new Uint8Array(100));
    expect((await a.call("POST", "/session/takes/take-1/uploaded", body)).body.error?.code).toBe("checksum_mismatch");
    expect(objects.has(key)).toBe(false);
    objects.set(key, good.bytes);
    const ok = await a.call("POST", "/session/takes/take-1/uploaded", body);
    expect((ok.body.takes as { arrived: number }).arrived).toBe(1);
    expect((await a.call("POST", "/session/takes/take-1/uploaded", body)).status).toBe(200); // again: same answer
    expect((await a.call("POST", "/session/takes/take-1/upload")).body.error?.code).toBe("arrived");
  });

  test("parallel uploads: links write the session about once a minute, and their end is still covered", async () => {
    vi.useFakeTimers({ toFake: ["Date"] });
    const { t } = setup();
    const a = await user(t, "a");
    await a.call("POST", "/session", await manifest(4));
    const session = async () => {
      const s = await t.run(async (ctx) => await ctx.db.query("sessions").first());
      if (!s) throw new Error("no session");
      return s;
    };
    await a.call("POST", "/session/takes/take-1/upload");
    const first = await session();
    vi.advanceTimersByTime(30_000);
    const links = await Promise.all([1, 2, 3].map((i) => a.call("POST", `/session/takes/take-${i}/upload`)));
    expect(links.map((r) => r.status)).toEqual([200, 200, 200]);
    const after = await session();
    // No write: the recorded end already covers these links.
    expect(after.uploadLinksUntil).toBe(first.uploadLinksUntil);
    expect(after.lastActivityAt).toBe(first.lastActivityAt);
    for (const r of links) expect(Date.parse(r.body.expires_at as string)).toBeLessThanOrEqual(after.uploadLinksUntil ?? 0);
    vi.advanceTimersByTime(31_000);
    await a.call("POST", "/session/takes/take-1/upload");
    expect((await session()).uploadLinksUntil).toBeGreaterThan(first.uploadLinksUntil ?? 0);
  });
});
