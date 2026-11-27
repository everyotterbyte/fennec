// Playwright drives the real page against the running Docker setup with the fake trainer (README.md,
// Test the page). It never runs in CI. One worker: the tests share the one user and its session.
import { defineConfig } from "@playwright/test";

export default defineConfig({
  testDir: "playwright",
  workers: 1,
  fullyParallel: false,
  timeout: 180_000,
  expect: { timeout: 15_000 },
  reporter: [["list"]],
  globalSetup: "./playwright/setup.ts",
  use: {
    baseURL: process.env.WEB_URL ?? "http://127.0.0.1:8770",
    browserName: "chromium",
    viewport: { width: 1440, height: 900 },
    trace: "off",
    // One video per test, in test-results/ (ignored by git). perf.spec.ts turns it off: recording would skew what it measures.
    video: "on",
    actionTimeout: 20_000,
  },
});
