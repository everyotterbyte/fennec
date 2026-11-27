import { ConvexError } from "convex/values";
import { sentence } from "./format";

/** The server's error code and message (convex/lib.ts `fail`), or a generic one. Never carries take text. */
export function problem(e: unknown): { code: string; message: string } {
  if (e instanceof ConvexError && typeof e.data === "object" && e.data !== null) {
    const d = e.data as { code?: unknown; message?: unknown };
    if (typeof d.code === "string" && typeof d.message === "string") return { code: d.code, message: sentence(d.message) };
  }
  return { code: "unknown", message: "The server didn’t answer. Try again." };
}

/** The page's sign-in is over: open it from Fennec again. */
export const signedOut = (e: unknown) => ["signed_out", "link_invalid"].includes(problem(e).code);
