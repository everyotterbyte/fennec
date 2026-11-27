// Before the page's tests: the fake trainer on the port .env points the server at, and a key for the
// tests (FENNEC_KEY, or a new one made with the init container). The key is kept in a file outside the
// repository, since a test replaces it.
import { execFileSync, spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export default async function setup() {
  const env: Record<string, string | undefined> = Object.fromEntries(
    readFileSync(new URL("../.env", import.meta.url), "utf8")
      .split("\n")
      .filter((l) => l.includes("="))
      .map((l) => [l.slice(0, l.indexOf("=")), l.slice(l.indexOf("=") + 1)]),
  );
  const secret = env.FENNEC_TRAINER_SECRET ?? "";
  if (!secret) throw new Error("set up .env with the fake trainer first (README.md, End-to-end check)");
  const fake = spawn(process.execPath, [new URL("../scripts/fake-trainer.ts", import.meta.url).pathname], { env: { ...process.env, FAKE_TRAINER_SECRET: secret }, stdio: "ignore" });
  const headers = { Authorization: `Bearer ${secret}` };
  for (let i = 0; ; i++) {
    const ok = await fetch("http://127.0.0.1:8787/v1/health", { headers }).then((r) => r.ok, () => false);
    if (ok) break;
    if (i > 50) throw new Error("the fake trainer did not start");
    await new Promise((r) => setTimeout(r, 200));
  }
  await fetch("http://127.0.0.1:8787/v1/_control", { method: "POST", headers, body: JSON.stringify({ stepMs: 250, steps: 24 }) });

  const key =
    process.env.FENNEC_KEY ??
    execFileSync("docker", ["compose", "run", "--rm", "-T", "init", "key"], { encoding: "utf8", stdio: ["ignore", "pipe", "ignore"] })
      .trim()
      .split("\n")
      .at(-1) ??
    "";
  const dir = mkdtempSync(join(tmpdir(), "fennec-pw-"));
  process.env.FENNEC_KEY_FILE = join(dir, "key");
  writeFileSync(process.env.FENNEC_KEY_FILE, key, { mode: 0o600 });

  return () => {
    fake.kill();
    rmSync(dir, { recursive: true, force: true });
  };
}
