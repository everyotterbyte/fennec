import { afterEach, expect, test, vi } from "vitest";
import { api, internal } from "../convex/_generated/api";
import { behind, newestRelease } from "../convex/updates";
import { setup, user } from "./helpers";

afterEach(() => {
  vi.unstubAllGlobals();
  vi.unstubAllEnvs();
});

/** GitHub's releases list: the Mac app's, drafts and pre-releases among the server's. */
const RELEASES = [
  { tag_name: "mac-v0.9.0", draft: false, prerelease: false },
  { tag_name: "mac-updates", draft: false, prerelease: true },
  { tag_name: "server-v0.1.0", draft: false, prerelease: false },
  { tag_name: "server-v0.2.1", draft: false, prerelease: false },
  { tag_name: "server-v0.10.0", draft: true, prerelease: false },
  { tag_name: "server-v0.3.0", draft: false, prerelease: true },
];

const github = (answer: () => Response) => {
  const asked: string[] = [];
  vi.stubGlobal("fetch", (input: string | URL | Request) => {
    asked.push(String(input instanceof Request ? input.url : input));
    return Promise.resolve().then(answer);
  });
  return asked;
};

test("the newest release is the highest published server-v version", () => {
  expect(newestRelease(RELEASES)).toBe("0.2.1");
  expect(newestRelease([{ tag_name: "server-v0.9.0" }, { tag_name: "server-v0.10.0" }])).toBe("0.10.0");
  expect(newestRelease([{ tag_name: "mac-v1.0.0" }, { tag_name: "server-vx" }])).toBeNull();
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
  const asked = github(() => Response.json(RELEASES));
  await t.action(internal.updates.check, {});
  expect(asked).toEqual(["https://api.github.com/repos/everyotterbyte/fennec/releases?per_page=100"]);
  expect(await t.query(api.updates.status, { token: a.token })).toEqual({ current: "0.1.0", newest: "0.2.1", blocked: true });
  vi.stubEnv("SERVER_VERSION", "0.2.0");
  expect((await t.query(api.updates.status, { token: a.token })).blocked).toBe(false);
});

test("a failed check keeps the last answer; a development build never asks; the status needs a sign-in", async () => {
  const { t } = setup();
  const a = await user(t, "a");
  vi.stubEnv("SERVER_VERSION", "0.1.0");
  github(() => Response.json(RELEASES));
  await t.action(internal.updates.check, {});
  github(() => new Response("", { status: 503 }));
  expect(await t.action(internal.updates.check, {})).toMatch(/503/);
  github(() => {
    throw new TypeError("fetch failed");
  });
  expect(await t.action(internal.updates.check, {})).toMatch(/could not reach/);
  expect((await t.query(api.updates.status, { token: a.token })).newest).toBe("0.2.1");
  vi.stubEnv("SERVER_VERSION", "dev");
  const asked = github(() => Response.json(RELEASES));
  await t.action(internal.updates.check, {});
  expect(asked).toEqual([]);
  await expect(t.query(api.updates.status, { token: "fw_nobody_web_0123456789abcdef" })).rejects.toThrow(/sign in/);
});
