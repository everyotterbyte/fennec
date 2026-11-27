// Strict checks of what the app sends (contract 1). Unknown fields, wrong types and out-of-range
// values are refused with 400, never guessed at. Messages name the field, never its content.
import { fail, MAX_AUDIO_BYTES, MAX_TEXT } from "./lib";

export const APP_ID = /^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$/; // the trainer's rule for IDs
const SHA = /^[0-9a-f]{64}$/;
const VERSION = /^[^]{1,128}$/u; // any non-empty string, up to 128 characters
const CLIENT_ID = /^[\x21-\x7e]{1,128}$/;
const LANGUAGE = /^[a-z]{2,3}(-[A-Z]{2})?$/;
const TIME = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,9})?Z$/;
export const MAX_TAKES = 20_000;
const MAX_TRANSCRIPTIONS = 16;

export type ManifestTake = {
  appId: string;
  createdAt: string;
  durationSeconds: number;
  text: string;
  textVersion: string;
  state: "approved" | "to_review";
  toCheck: null | "rewrote" | "recovered";
  reviewed: boolean;
  transcriptions: { model: string; text: string }[];
  audioBytes: number;
  audioSha256: string;
};

type Obj = Record<string, unknown>;
const bad = (field: string): never => fail(400, "invalid", `invalid or missing ${field}`);

export function object(x: unknown, field: string, keys: string[], optional: string[] = []): Obj {
  if (typeof x !== "object" || x === null || Array.isArray(x)) return bad(field);
  const o = x as Obj;
  for (const k of Object.keys(o)) if (!keys.includes(k) && !optional.includes(k)) bad(`${field}: unknown field ${k.slice(0, 40)}`);
  for (const k of keys) if (!(k in o)) bad(`${field}.${k}`);
  return o;
}

export function string(x: unknown, field: string, max: number, pattern?: RegExp): string {
  if (typeof x !== "string" || x.length > max || (pattern && !pattern.test(x))) return bad(field);
  return x;
}

const time = (x: unknown, field: string) => {
  const s = string(x, field, 40, TIME);
  if (isNaN(Date.parse(s))) bad(field);
  return s;
};

export const sha256 = (x: unknown, field: string) => string(x, field, 64, SHA);

export function format(o: Obj, required: boolean): void {
  if (!("format" in o) && !required) return;
  if (o.format !== 1) fail(400, "format", "unknown format; this server speaks format 1");
}

export function integer(x: unknown, field: string, min: number, max: number): number {
  if (typeof x !== "number" || !Number.isInteger(x) || x < min || x > max) return bad(field);
  return x;
}

function take(x: unknown, i: number): ManifestTake {
  const f = `takes[${i}]`;
  const o = object(x, f, ["id", "created_at", "duration_seconds", "text", "text_version", "state", "to_check", "reviewed", "transcriptions", "audio"]);
  const state = o.state === "approved" || o.state === "to_review" ? o.state : bad(`${f}.state`);
  const toCheck = o.to_check === null || o.to_check === "rewrote" || o.to_check === "recovered" ? o.to_check : bad(`${f}.to_check`);
  // To check in the app is exactly to_review here, with its reason.
  if ((state === "to_review") !== (toCheck !== null)) bad(`${f}.to_check`);
  if (typeof o.reviewed !== "boolean") bad(`${f}.reviewed`);
  const d = o.duration_seconds;
  if (typeof d !== "number" || !Number.isFinite(d) || d <= 0 || d > 3600) bad(`${f}.duration_seconds`);
  if (!Array.isArray(o.transcriptions) || o.transcriptions.length > MAX_TRANSCRIPTIONS) bad(`${f}.transcriptions`);
  const transcriptions = (o.transcriptions as unknown[]).map((t, j) => {
    const to = object(t, `${f}.transcriptions[${j}]`, ["model", "text"]);
    return { model: string(to.model, `${f}.transcriptions[${j}].model`, 200, /^\S/), text: string(to.text, `${f}.transcriptions[${j}].text`, MAX_TEXT) };
  });
  const audio = object(o.audio, `${f}.audio`, ["bytes", "sha256"]);
  return {
    appId: string(o.id, `${f}.id`, 40, APP_ID),
    createdAt: time(o.created_at, `${f}.created_at`),
    durationSeconds: d as number,
    text: string(o.text, `${f}.text`, MAX_TEXT),
    textVersion: string(o.text_version, `${f}.text_version`, 128, VERSION),
    state,
    toCheck,
    reviewed: o.reviewed as boolean,
    transcriptions,
    audioBytes: integer(audio.bytes, `${f}.audio.bytes`, 44, MAX_AUDIO_BYTES),
    audioSha256: sha256(audio.sha256, `${f}.audio.sha256`),
  };
}

/** The session manifest of POST /session. */
export function parseManifest(x: unknown): { language: string; clientId: string | null; takes: ManifestTake[] } {
  if (typeof x === "object" && x !== null) format(x as Obj, true); // an unknown format first, before its fields
  const o = object(x, "manifest", ["format", "language", "takes"], ["client_id"]);
  const clientId = "client_id" in o ? string(o.client_id, "client_id", 128, CLIENT_ID) : null;
  const language = string(o.language, "language", 6, LANGUAGE);
  if (!Array.isArray(o.takes) || o.takes.length === 0 || o.takes.length > MAX_TAKES) bad(`takes (1 to ${MAX_TAKES})`);
  const takes = (o.takes as unknown[]).map(take);
  const ids = new Set(takes.map((t) => t.appId));
  if (ids.size !== takes.length) fail(400, "invalid", "two takes share an id");
  return { language, clientId, takes };
}

export type Confirmation = { id: string; outcome: "applied" } | { id: string; outcome: "declined"; text: string; textVersion: string };

/** The body of POST /session/changes/confirm: 1 to 1000 changes, each applied or declined with the app's text. */
export function parseConfirmations(x: unknown): Confirmation[] {
  const b = object(x, "body", ["confirmed"], ["format"]);
  format(b, false);
  if (!Array.isArray(b.confirmed) || b.confirmed.length === 0 || b.confirmed.length > 1000) bad("confirmed (1 to 1000)");
  return (b.confirmed as unknown[]).map((c, i): Confirmation => {
    const f = `confirmed[${i}]`;
    const o = object(c, f, ["id", "outcome"], ["text", "text_version"]);
    const id = string(o.id, `${f}.id`, 64, /^[a-z0-9]+$/);
    if (o.outcome === "applied" && !("text" in o) && !("text_version" in o)) return { id, outcome: "applied" };
    if (o.outcome !== "declined") return bad(`${f}.outcome`);
    return { id, outcome: "declined", text: string(o.text, `${f}.text`, MAX_TEXT), textVersion: string(o.text_version, `${f}.text_version`, 128, VERSION) };
  });
}
