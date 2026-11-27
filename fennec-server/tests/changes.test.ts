import { afterEach, expect, test, vi } from "vitest";
import { api } from "../convex/_generated/api";
import { save, setup, type T, user } from "./helpers";
import { manifest } from "./helpers";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

type Change = { id: string; take_id: string; base_text_version: string; kind: string; text?: string; use?: string; text_change_id?: string | null };

async function start(t: T) {
  const a = await user(t, "a");
  await a.call("POST", "/session", await manifest(3)); // take-0 to_review (rewrote), take-1 and take-2 approved
  const takes = (await t.query(api.web.takes, { token: a.token, filter: "all", paginationOpts: { numItems: 10, cursor: null } })).page;
  const id = (appId: string) => takes.find((x) => x.appId === appId)?.id ?? "";
  const answers = { approved: "approve", left_out: "leave_out", to_review: "to_review" } as const;
  const edit = async (appId: string, e: { text?: string; state?: "to_review" | "approved" | "left_out" }) => {
    if (e.text !== undefined) await save(t, a.token, id(appId), e.text);
    if (e.state !== undefined) await t.mutation(api.web.answer, { token: a.token, takeIds: [id(appId)], answer: answers[e.state] });
  };
  const pull = async (after = "0") => (await a.call("GET", `/session/changes?after=${after}`)).body as { changes: Change[]; cursor: string };
  const decline = (id: string, text: string, textVersion: string) =>
    a.call("POST", "/session/changes/confirm", { confirmed: [{ id, outcome: "declined", text, text_version: textVersion }] });
  const confirm = (ids: string[]) => a.call("POST", "/session/changes/confirm", { confirmed: ids.map((id) => ({ id, outcome: "applied" })) });
  return { a, id, edit, pull, confirm, decline };
}

test("a change is recorded against the text version the app sent; only the newest is returned", async () => {
  const { t } = setup();
  const { edit, pull } = await start(t);
  await edit("take-1", { text: "first try" });
  await edit("take-1", { text: "second try" });
  const { changes } = await pull();
  expect(changes).toHaveLength(1);
  expect(changes[0]).toMatchObject({ take_id: "take-1", kind: "text", text: "second try", base_text_version: "v1" });
});

test("going back to what the app has removes the change", async () => {
  const { t } = setup();
  const { a, edit, pull } = await start(t);
  await edit("take-1", { text: "changed" });
  await edit("take-1", { text: "text 1" });
  await edit("take-2", { state: "left_out" });
  await edit("take-2", { state: "approved" });
  const { changes } = await pull();
  // take-2 was approved already, but approving it on the web is the user's review (R14).
  expect(changes.map((c) => c.kind)).toEqual(["reviewed"]);
  expect((await a.call("GET", "/session")).body.changes_unconfirmed).toBe(1);
});

test("answering To check on the web: approved is use + reviewed, left out is use", async () => {
  const { t } = setup();
  const { edit, pull } = await start(t);
  await edit("take-0", { state: "approved" });
  expect((await pull()).changes.map((c) => [c.kind, c.use])).toEqual([
    ["use", "training"],
    ["reviewed", undefined],
  ]);
  await edit("take-0", { state: "left_out" });
  expect((await pull()).changes.map((c) => [c.kind, c.use])).toEqual([
    ["reviewed", undefined],
    ["use", "left_out"],
  ]);
});

test("pulls in pieces after a cursor, oldest first", async () => {
  const { t } = setup();
  const { edit, pull } = await start(t);
  await edit("take-1", { text: "one" });
  await edit("take-2", { text: "two" });
  const first = await pull();
  expect(first.changes.map((c) => c.take_id)).toEqual(["take-1", "take-2"]);
  const rest = await pull(String(Number(first.cursor) - 1));
  expect(rest.changes.map((c) => c.take_id)).toEqual(["take-2"]);
  expect((await pull(first.cursor)).changes).toEqual([]);
});

test("confirming is idempotent; an unknown ID confirms nothing", async () => {
  const { t } = setup();
  const { a, edit, pull, confirm } = await start(t);
  await edit("take-1", { text: "fixed" });
  await edit("take-2", { text: "fixed too" });
  const [c1, c2] = (await pull()).changes;
  const bad = await confirm([c1.id, "jd7000000000000000000000000000ab"]);
  expect(bad.status).toBe(404);
  expect((await pull()).changes).toHaveLength(2);
  expect((await confirm([c1.id])).status).toBe(200);
  expect((await confirm([c1.id])).status).toBe(200);
  expect((await pull()).changes.map((c) => c.id)).toEqual([c2.id]);
  expect((await a.call("GET", "/session")).body.changes_unconfirmed).toBe(1);
  expect((await a.call("POST", "/session/changes/confirm", { confirmed: [] })).status).toBe(400);
  expect((await a.call("POST", "/session/changes/confirm", { confirmed: [{ id: "x", outcome: "applied" }], format: 2 })).body.error?.code).toBe("format");
});

test("after the app saves a text, later changes are recorded against that change", async () => {
  const { t } = setup();
  const { edit, pull, confirm } = await start(t);
  await edit("take-1", { text: "web 1" });
  const [c1] = (await pull()).changes;
  await confirm([c1.id]);
  await edit("take-1", { text: "web 2" });
  const [c2] = (await pull()).changes;
  expect(c2).toMatchObject({ kind: "text", text: "web 2", base_text_version: c1.id });
});

test("a change replaced before the app confirmed it still moves the app's text on", async () => {
  const { t } = setup();
  const { edit, pull, confirm } = await start(t);
  await edit("take-1", { text: "web 1" });
  const [old] = (await pull()).changes; // the app pulls "web 1" and saves it...
  await edit("take-1", { text: "web 2" }); // ...while the web changes it again
  await confirm([old.id]);
  const changes = (await pull()).changes;
  expect(changes).toHaveLength(1);
  expect(changes[0]).toMatchObject({ text: "web 2", base_text_version: old.id });
  // And when the newer text is reverted to what the app now has, nothing is left to pull.
  await edit("take-1", { text: "web 1" });
  expect((await pull()).changes).toEqual([]);
});

test("the web cannot edit a finished session; text is limited", async () => {
  const { t } = setup();
  const { a, edit } = await start(t);
  await expect(edit("take-1", { text: "x".repeat(20_001) })).rejects.toThrow(/too long/);
  await edit("take-1", { text: "not collected yet" }); // so Finish waits for the app
  expect((await a.call("POST", "/session/finish")).body.state).toBe("finished");
  await expect(edit("take-1", { text: "late" })).rejects.toThrow(/session is finished/);
});

test("after is optional: changes from the start", async () => {
  const { t } = setup();
  const { a, edit } = await start(t);
  await edit("take-1", { text: "fixed" });
  expect(((await a.call("GET", "/session/changes")).body.changes as Change[]).map((c) => c.take_id)).toEqual(["take-1"]);
});

test("a reviewed change names the text change whose text was approved, or null for the app's own text", async () => {
  const { t } = setup();
  const { a, id, pull, confirm } = await start(t);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("take-2")], answer: "approve" });
  expect((await pull()).changes).toMatchObject([{ kind: "reviewed", text_change_id: null, base_text_version: "v2" }]);
  await save(t, a.token, id("take-1"), "fixed and approved", true);
  const one = (await pull()).changes.filter((c) => c.take_id === "take-1");
  const text = one.find((c) => c.kind === "text");
  expect(one.find((c) => c.kind === "reviewed")).toMatchObject({ text_change_id: text?.id, base_text_version: "v1" });
  // Saving another text without approving it ends the approval of the old one.
  await save(t, a.token, id("take-1"), "fixed again");
  expect((await pull()).changes.filter((c) => c.take_id === "take-1").map((c) => c.kind)).toEqual(["text"]);
  // Once the app applied the text, a new approval is of the app's own text.
  const [fixed] = (await pull()).changes.filter((c) => c.take_id === "take-1");
  await confirm([fixed.id]);
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("take-1")], answer: "approve" });
  expect((await pull()).changes.filter((c) => c.take_id === "take-1")).toMatchObject([{ kind: "reviewed", text_change_id: null, base_text_version: fixed.id }]);
});

test("declined: the app kept its own text; the server takes it, drops the change, and the take is to be looked at again", async () => {
  const { t } = setup();
  const { a, id, pull, decline } = await start(t);
  await save(t, a.token, id("take-0"), "the web's text", true);
  expect((await t.query(api.web.session, { token: a.token }))?.counts.left).toBe(0);
  const text = (await pull()).changes.find((c) => c.kind === "text");
  if (!text) throw new Error("no text change");
  expect((await decline(text.id, "the app's newer text", "app-v9")).status).toBe(200);
  const take = await t.query(api.web.take, { token: a.token, takeId: id("take-0") });
  expect(take).toMatchObject({ text: "the app's newer text", lookedAt: false, editedHere: false, inPile: true });
  expect((await t.query(api.web.session, { token: a.token }))?.counts.left).toBe(1);
  // The approval was of the web's text: it goes too. The use stays, now against the app's version.
  expect((await pull()).changes).toMatchObject([{ kind: "use", use: "training", base_text_version: "app-v9" }]);
  expect((await decline(text.id, "the app's newer text", "app-v9")).status).toBe(200); // repeating is a no-op
  // A later web edit is recorded against the app's version.
  await save(t, a.token, id("take-0"), "web again");
  expect((await pull()).changes.find((c) => c.kind === "text")).toMatchObject({ text: "web again", base_text_version: "app-v9" });
});

test("declined after a newer web edit: that edit stays, against the app's version", async () => {
  const { t } = setup();
  const { a, id, pull, decline } = await start(t);
  await save(t, a.token, id("take-1"), "web 1");
  const [old] = (await pull()).changes;
  await save(t, a.token, id("take-1"), "web 2");
  await decline(old.id, "app text", "app-v2");
  expect((await t.query(api.web.take, { token: a.token, takeId: id("take-1") })).text).toBe("web 2");
  expect((await pull()).changes).toMatchObject([{ kind: "text", text: "web 2", base_text_version: "app-v2" }]);
});

test("the confirm body is checked strictly", async () => {
  const { t } = setup();
  const { a, edit, pull } = await start(t);
  await edit("take-1", { text: "fixed" });
  const [c] = (await pull()).changes;
  const bad = async (confirmed: unknown) => (await a.call("POST", "/session/changes/confirm", { confirmed })).body.error?.code;
  expect(await bad([{ id: c.id }])).toBe("invalid");
  expect(await bad([{ id: c.id, outcome: "maybe" }])).toBe("invalid");
  expect(await bad([{ id: c.id, outcome: "declined", text: "x" }])).toBe("invalid");
  expect(await bad([{ id: c.id, outcome: "applied", text: "x" }])).toBe("invalid");
  expect(await bad([{ id: c.id, outcome: "declined", text: "x", text_version: "" }])).toBe("invalid");
  expect((await a.call("POST", "/session/changes/confirm", { change_ids: [c.id] })).body.error?.code).toBe("invalid");
});

test("a saved text is never empty", async () => {
  const { t } = setup();
  const { edit } = await start(t);
  await expect(edit("take-1", { text: "  \n\u200b " })).rejects.toThrow(/empty/);
});

test("approving a newer text after the app saved an earlier approval is a new reviewed change", async () => {
  const { t } = setup();
  const { a, id, pull, confirm } = await start(t);
  await save(t, a.token, id("take-1"), "text A", true);
  await confirm((await pull()).changes.filter((c) => c.take_id === "take-1").map((c) => c.id)); // the app saved A, approved
  expect((await pull()).changes).toEqual([]);
  await save(t, a.token, id("take-1"), "text B", true);
  const b = (await pull()).changes.filter((c) => c.take_id === "take-1");
  const text = b.find((c) => c.kind === "text");
  expect(text).toMatchObject({ text: "text B" });
  expect(b.find((c) => c.kind === "reviewed")).toMatchObject({ text_change_id: text?.id });
  await confirm(b.map((c) => c.id));
  expect((await pull()).changes).toEqual([]);
  // Approving it once more needs nothing new; approving the app's own text after a fresh manifest review neither.
  await t.mutation(api.web.answer, { token: a.token, takeIds: [id("take-1")], answer: "approve" });
  expect((await pull()).changes).toEqual([]);
});

test("a save from an editor opened before the text changed is refused and changes nothing", async () => {
  const { t } = setup();
  const { a, id, pull, decline } = await start(t);
  const saveFrom = (text: string, from: string) => t.mutation(api.web.saveText, { token: a.token, takeId: id("take-1"), text, from, approve: false });
  await saveFrom("web 1", "text 1");
  const [c] = (await pull()).changes;
  // An editor opens on "web 1"; meanwhile the app keeps its own newer text.
  await decline(c.id, "the app's text", "app-v2");
  await expect(saveFrom("stale draft", "web 1")).rejects.toThrow(/changed while you were editing/);
  expect((await t.query(api.web.take, { token: a.token, takeId: id("take-1") })).text).toBe("the app's text");
  expect((await pull()).changes.filter((x) => x.kind === "text")).toEqual([]);
  // Two tabs opened on the same text: the second save is refused, the first one's text stays.
  await saveFrom("tab one", "the app's text");
  await expect(saveFrom("tab two", "the app's text")).rejects.toThrow(/changed/);
  expect((await t.query(api.web.take, { token: a.token, takeId: id("take-1") })).text).toBe("tab one");
  // Saving again from the newer text, as the page does once it showed it, replaces it.
  await saveFrom("tab two", "tab one");
  expect((await pull()).changes.find((x) => x.kind === "text")).toMatchObject({ text: "tab two", base_text_version: "app-v2" });
});
