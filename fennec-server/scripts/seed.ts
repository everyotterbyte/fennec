// Seeds a session to look at the page with, and for its Playwright tests: plays the Mac app's side of
// contract 1 against the running setup. The takes are the wireframes' sample (planning/server/
// wireframes/review.html), repeated with new dates to any size; the first `audio` takes get a short
// tone as their recording, the rest stay "not here yet" unless `audio` covers them.
//
//   FENNEC_KEY=fk_… node scripts/seed.ts [takes] [audio]   prints a one-time link to open the page
//
// It deletes the user's current session first. Prints counts only, and the link when run by hand.
import { createHash, randomUUID } from "node:crypto";

const MODELS = ["MAI-Transcribe 2", "Voxtral Mini Transcribe 3", "Universal-3.5 Pro", "Scribe v2"];

// text, what the four models heard (as written when absent), To check reason.
type Sample = { text: string; heard?: string[]; check?: "rewrote" | "recovered" };
const SAMPLE: Sample[] = [
  {
    text: "Order more of the thickened water from the pharmacy, the lemon one.",
    heard: ["Order more of the thick and water from the farm sea, the lemon one.", "Order more of the thick and water from the farmacy the lemon one.", "Order more of the thick and water from the pharmacy. The lemon one.", "order more of the thick and water from the farm see the lemon one"],
    check: "rewrote",
  },
  {
    text: "I need the blue folder with the insurance letters, it's on the top shelf.",
    heard: ["I need the blue folder with the insurance letters, it's on the top shelf.", "I need a blue folder with insurance letters, it's on top shelf.", "I need the blue folder with the insurance letters it's on the top shelf", "I need the blue fold with the insurance letters, it's on the top shell."],
    check: "recovered",
  },
  {
    text: "Please book the physio for Thursday at ten.",
    heard: ["Please book the physio for Tuesday at ten.", "Please book the physio for Tuesday at 10.", "Please book the fizzy oh for Tuesday at ten.", "Please book the physio for Tuesday at ten."],
  },
  {
    text: "The lift is broken again so I'm walking from home today.",
    heard: ["The lift is broken again, so I'm working from home today.", "The lift is broken again so I'm working from home today.", "The lift is broken again, so I'm walking from home today.", "The lift is broken again so I'm working from home to day."],
  },
  {
    text: "Remind me to call the neurologist Monday morning.",
    heard: ["Remind me to call the neurologist on Monday morning.", "Remind me to call the neurologist on Monday morning.", "Remind me to call the neurologist on Monday morning", "Remind me to call the neurologists on Monday morning."],
  },
  {
    text: "Can you send me the photos from the garden party?",
    heard: ["Can you send me the photos from Gordon's party?", "Can you send me the photos from the garden party?", "Can you send me the photos from Gordon's party?", "Can you send me the photos from the Gordon party?"],
  },
  { text: "Ask Dr Okafor if I can take the new tablets with food.", heard: ["Ask doctor for if I can take the new tablets with food.", "Ask Doctor Okafor if I can take the new tablets with food.", "Ask doctor of for if I can take the new tablet with food.", "Ask doctor Okay for if I can take the new tablets with food."], check: "rewrote" },
  { text: "Book a taxi for Friday at 2 pm to the hospital entrance.", heard: ["Book a taxi for fry day at 2 pm to the hospital entrance.", "Book a taxi for Friday at 2pm to the hospital entrance.", "Book a taxi for fry day at two PM to the hospital entrance.", "Book a taxi for Friday at 2 p.m. to the hospital entrance."] },
  { text: "Thanks, that works for me. See you at three." },
  { text: "Утре ще се обадя на лекаря за резултатите.", heard: ["Ultra she said the bad your knuckle lacquer the results.", "Utre shte se obadya na lekarya za rezultatite.", "Oh tray she say about you now like are the result at a.", "Utre, shte se obadya na lekarya za rezultatite."] },
  { text: "Could you move the standup to half past nine tomorrow?" },
  { text: "I've attached the draft. The figures in section two still need checking." },
  { text: "My carer starts at eight on weekdays and ten at weekends." },
  { text: "Sorry, that was the television." },
  { text: "Please don't call after nine in the evening, I'm usually asleep by then." },
  { text: "Search for accessible hotels in Edinburgh near Waverley station." },
  { text: "Мамо, ще закъснея малко, не ме чакайте за вечеря.", heard: ["Mamo, shte zakasneya malko, ne me chakayte za vecherya.", "Mamma she the cows near mal co", "Mamo shte zakasneya malko ne me chakayte za vecherya", "Mama, she za cause near malko."] },
  { text: "Can we push the review to next week? I'm not up to it today." },
  { text: "Add oat milk, bananas and the soft bread to the shopping list." },
  { text: "Let me know when you've landed." },
  { text: "The new cushion helps a lot, thank you for finding it." },
  { text: "Can you check whether the bus on route 23 has a ramp that works?" },
  { text: "We'll need a ramp for the back door before the visit.", heard: ["Will need a ramp for the back door before the visit.", "We'll need a ramp for the back door before the visit.", "We need a ramp for the back door before the visit.", "Will need a ramp for the back door for the visit."] },
  { text: "Sorry I missed your call, I was at hydrotherapy.", heard: ["Sorry I missed your call, I was at hydro therapy.", "Sorry, I missed your call. I was at hydrotherapy.", "Sorry I missed your call I was at a hydrotherapy.", "Sorry I missed your call, I was at hydro therapy."] },
  { text: "Благодаря, получих пакета днес.", heard: ["Blagodarya, poluchih paketa dnes.", "Blah go dare ya", "Blagodarya poluchih paketa dnes", "Bla go Daria"] },
];

/** A 16 kHz mono 16-bit WAV: a soft tone that rises with each word, so the player has something to play. */
export function tone(seconds: number, seed: number): Buffer {
  const n = Math.round(seconds * 16000);
  const b = Buffer.alloc(44 + n * 2);
  b.write("RIFF", 0);
  b.writeUInt32LE(36 + n * 2, 4);
  b.write("WAVEfmt ", 8);
  b.writeUInt32LE(16, 16);
  b.writeUInt16LE(1, 20);
  b.writeUInt16LE(1, 22);
  b.writeUInt32LE(16000, 24);
  b.writeUInt32LE(32000, 28);
  b.writeUInt16LE(2, 32);
  b.writeUInt16LE(16, 34);
  b.write("data", 36);
  b.writeUInt32LE(n * 2, 40);
  for (let i = 0; i < n; i++) {
    const t = i / 16000;
    const f = 220 + ((Math.floor(t * 3) + seed) % 6) * 40;
    b.writeInt16LE(Math.round(Math.sin(2 * Math.PI * f * t) * 3000 * Math.min(1, (n - i) / 800, i / 800)), 44 + i * 2);
  }
  return b;
}

const sha256 = (b: Buffer) => createHash("sha256").update(b).digest("hex");

export type Seeded = { sessionId: string; takes: { id: string; text: string }[] };

export async function seed({ url, key, takes: n, audio }: { url: string; key: string; takes: number; audio: number }): Promise<Seeded> {
  const call = async (method: string, path: string, body?: unknown) => {
    const r = await fetch(`${url}/api/v1${path}`, { method, headers: { Authorization: `Bearer ${key}`, "Content-Type": "application/json" }, body: body === undefined ? undefined : JSON.stringify(body) });
    return { status: r.status, body: (await r.json()) as Record<string, unknown> };
  };
  if ((await call("GET", "/session")).status === 200) await call("DELETE", "/session");
  const now = Date.UTC(2026, 10, 25, 9, 0);
  const made = Array.from({ length: n }, (_, i) => {
    const s = SAMPLE[i % SAMPLE.length];
    const round = Math.floor(i / SAMPLE.length);
    const seconds = Math.round((1.6 + (s.text.length / 14) * (1 + (i % 3) * 0.1)) * 10) / 10;
    const heard = s.heard ?? [s.text, s.text.replace(/[,.?!]/g, ""), s.text.toLowerCase(), s.text];
    const audioBytes = tone(i < audio ? seconds : 0.1, i);
    return {
      wav: i < audio ? audioBytes : null,
      take: {
        id: `seed-${String(i).padStart(5, "0")}`,
        created_at: new Date(now - i * 47 * 60_000 - round * 13_000).toISOString().replace(/\.\d+Z$/, "Z"),
        duration_seconds: seconds,
        text: s.text,
        text_version: `final-${i}`,
        state: s.check ? "to_review" : "approved",
        to_check: s.check ?? null,
        reviewed: i % 17 === 5 && !s.check,
        transcriptions: heard.map((text, k) => ({ model: MODELS[k], text })),
        audio: { bytes: audioBytes.length, sha256: sha256(audioBytes) },
      },
    };
  });
  // A wav that is never uploaded only needs a checksum; real ones are uploaded below.
  const created = await call("POST", "/session", { format: 1, language: "en", client_id: randomUUID(), takes: made.map((m) => m.take) });
  if (created.status !== 201) throw new Error(`POST /session answered ${created.status}: ${JSON.stringify(created.body)}`);
  for (const m of made) {
    if (!m.wav) continue;
    const up = (await call("POST", `/session/takes/${m.take.id}/upload`)).body as { url: string; method: string; headers: Record<string, string> };
    const put = await fetch(up.url, { method: up.method, headers: up.headers, body: new Uint8Array(m.wav) });
    if (!put.ok) throw new Error(`upload ${m.take.id}: ${put.status}`);
    const done = await call("POST", `/session/takes/${m.take.id}/uploaded`, { sha256: m.take.audio.sha256, bytes: m.take.audio.bytes });
    if (done.status !== 200) throw new Error(`uploaded ${m.take.id}: ${done.status}`);
  }
  return { sessionId: created.body.id as string, takes: made.map((m) => ({ id: m.take.id, text: m.take.text })) };
}

/** The one-time link that opens the page signed in (valid 60 s). */
export async function webLink(url: string, key: string): Promise<string> {
  const r = await fetch(`${url}/api/v1/session/web-link`, { method: "POST", headers: { Authorization: `Bearer ${key}` } });
  return ((await r.json()) as { url: string }).url;
}

if (import.meta.url === `file://${process.argv[1]}`) {
  const url = process.env.FENNEC_URL ?? "http://127.0.0.1:3211";
  const key = process.env.FENNEC_KEY ?? "";
  if (!key) throw new Error("set FENNEC_KEY");
  const n = Number(process.argv[2] ?? 300);
  const audio = Number(process.argv[3] ?? n);
  const t = Date.now();
  const s = await seed({ url, key, takes: n, audio });
  console.log(`seeded ${s.takes.length} takes (${Math.min(audio, n)} with audio) in ${((Date.now() - t) / 1000).toFixed(1)} s`);
  console.log(await webLink(url, key));
}
