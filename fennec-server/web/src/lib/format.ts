// How the page writes dates, times, money and sizes (the style guide's Words: 0:12, 1.8 s, 4.9%, 3.1 GB).

const long = new Intl.DateTimeFormat("en-GB", { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
const medium = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
const short = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short" });

/** "Sat 28 Nov, 14:02" */
export const dateLong = (ms: number) => long.format(ms);
/** "25 Nov, 14:20" */
export const dateMedium = (ms: number) => medium.format(ms);
/** "26 Nov" */
export const dateShort = (ms: number) => short.format(ms);

/** "3,214" */
export const count = (n: number) => n.toLocaleString("en-US");

/** A clock for audio: "0:06", "1:02:03". */
export function clock(seconds: number): string {
  const s = Math.max(0, Math.floor(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const ss = String(s % 60).padStart(2, "0");
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${ss}` : `${m}:${ss}`;
}

/** A length of time: "58 min", "2 h 30 min", "1 h". */
export function hours(seconds: number): string {
  const total = Math.max(1, Math.round(seconds / 60));
  const h = Math.floor(total / 60);
  const m = total % 60;
  if (h === 0) return `${m} min`;
  return m === 0 ? `${h} h` : `${h} h ${m} min`;
}

/** Dollars: "$5" when whole, else "$13.40". */
export const money = (cents: number) => (cents % 100 === 0 ? `$${count(cents / 100)}` : `$${(cents / 100).toFixed(2)}`);

/** "3.1 GB", "640 MB" */
export function bytes(n: number): string {
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`;
  if (n >= 1e6) return `${Math.round(n / 1e6)} MB`;
  return `${Math.max(1, Math.round(n / 1e3))} KB`;
}

/** Words wrong as a share: "11.2%". */
export const percent = (fraction: number) => `${(fraction * 100).toFixed(1)}%`;

/** "1 word", "3 words" */
export const words = (n: number) => `${n} ${n === 1 ? "word" : "words"}`;

/** A server message as a sentence. */
export const sentence = (m: string) => (m === "" ? m : m[0].toUpperCase() + m.slice(1) + (/[.?!]$/.test(m) ? "" : "."));
