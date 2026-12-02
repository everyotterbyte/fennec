import { afterEach, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { behind, serverRelease } from "../convex/updates";
import { setup, user } from "./helpers";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

/** GitHub's latest release, a server release with its compose.yaml. */
const LATEST = { tag_name: "server-v0.2.1", assets: [{ name: "compose.yaml" }] };

const github = (answer: () => Response) => {
  const asked: string[] = [];
  vi.stubGlobal("fetch", (input: string | URL | Request) => {
    asked.push(String(input instanceof Request ? input.url : input));
    return Promise.resolve().then(answer);
  });
  return asked;
};

test("the latest release counts only as a server release with its compose.yaml", () => {
  expect(serverRelease(LATEST)).toBe("0.2.1");
  expect(serverRelease({ tag_name: "server-v0.3.0", assets: [] })).toBeNull();
  expect(serverRelease({ tag_name: "mac-v1.0.0", assets: [{ name: "compose.yaml" }] })).toBeNull();
  expect(serverRelease({ tag_name: "server-vx", assets: [{ name: "compose.yaml" }] })).toBeNull();
});

test("0.1 or more behind blocks; a patch behind or a development build doesn't", () => {
  expect(behind("0.1.0", "0.2.0")).toBe(true);
  expect(behind("0.9.3", "1.0.0")).toBe(true);
  expect(behind("0.1.0", "0.1.5")).toBe(false);
  expect(behind("0.2.0", "0.1.9")).toBe(false);
  expect(behind("dev", "9.9.9")).toBe(false);
});

test("the check stores the newest release, and the page stops while this server is a minor version behind", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  vi.stubEnv("SERVER_VERSION", "0.1.0");
  expect(await t.query(api.updates.status, { token: a.token })).toEqual({ current: "0.1.0", newest: null, blocked: false });
  const asked = github(() => Response.json(LATEST));
  await t.action(internal.updates.check, {});
  expect(asked).toEqual(["https://api.github.com/repos/everyotterbyte/fennec/releases/latest"]);
  expect(await t.query(api.updates.status, { token: a.token })).toEqual({ current: "0.1.0", newest: "0.2.1", blocked: true });
  vi.stubEnv("SERVER_VERSION", "0.2.0");
  expect((await t.query(api.updates.status, { token: a.token })).blocked).toBe(false);
});

test("a failed check keeps the last answer; a development build never asks; the status needs a sign-in", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  vi.stubEnv("SERVER_VERSION", "0.1.0");
  github(() => Response.json(LATEST));
  await t.action(internal.updates.check, {});
  github(() => new Response("", { status: 503 }));
  expect(await t.action(internal.updates.check, {})).toMatch(/503/);
  github(() => {
    throw new TypeError("fetch failed");
  });
  expect(await t.action(internal.updates.check, {})).toMatch(/could not reach/);
  expect((await t.query(api.updates.status, { token: a.token })).newest).toBe("0.2.1");
  vi.stubEnv("SERVER_VERSION", "dev");
  const asked = github(() => Response.json(LATEST));
  await t.action(internal.updates.check, {});
  expect(asked).toEqual([]);
  await expect(t.query(api.updates.status, { token: "fw_nobody_web_0123456789abcdef" })).rejects.toThrow(/sign in/);
});

test("a latest release that isn't a server release clears the answer, so nothing stays blocked", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  vi.stubEnv("SERVER_VERSION", "0.1.0");
  github(() => Response.json(LATEST));
  await t.action(internal.updates.check, {});
  expect((await t.query(api.updates.status, { token: a.token })).blocked).toBe(true);
  github(() => Response.json({ tag_name: "mac-v0.9.0", assets: [] }));
  await t.action(internal.updates.check, {});
  expect(await t.query(api.updates.status, { token: a.token })).toEqual({ current: "0.1.0", newest: null, blocked: false });
});
