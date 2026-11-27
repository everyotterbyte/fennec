// Flags (R12..R14), computed from what the app sent, with no speech model on the server. Pure
// functions, kept in this one module so the rules can be tuned on real data (tests/flags.test.ts).
//
// Second look: the corrected text is aligned word by word with each model's transcript. A word of
// the text is disputed when at most half of the models heard it as written; a place between words is
// disputed when more than half of the models heard words there that the text does not have. The
// score is the number of disputed words and places. That covers both cases R12 names: a text that
// differs from what every model heard, and a text kept as one model had it while the others heard
// something else. A take is flagged from SECOND_LOOK_FROM up, or for a single word when every model
// (two or more) heard the same other thing there: one wrong word in a text nobody fixed is the case
// most worth a look. There is no quota.
//
// Other language: the text, or at least half of the models' transcripts, are mostly written in a
// script the session's language does not use (Cyrillic text in an English session).

export const SECOND_LOOK_FROM = 2;

export type Word = { text: string; norm: string; start: number; end: number };

const WORD = /[\p{L}\p{N}]+(?:['’][\p{L}\p{N}]+)*/gu;

/** The words of a text, with their character offsets and a form for comparing (case and apostrophes folded). */
export function words(text: string): Word[] {
  return [...text.matchAll(WORD)].map((m) => ({
    text: m[0],
    norm: m[0].toLowerCase().replace(/’/g, "'"),
    start: m.index,
    end: m.index + m[0].length,
  }));
}

/**
 * A word-level alignment of `heard` to `text` (Levenshtein, substitutions preferred). For each word of
 * the text: the words heard in its place ([] when the model left it out) and whether they are the same
 * word; for each place before word i (i = text length is the end): the words heard there in addition.
 */
export function align(text: string[], heard: string[]) {
  const n = text.length;
  const m = heard.length;
  const d: number[][] = Array.from({ length: n + 1 }, (_, i) => Array.from({ length: m + 1 }, (_, j) => (i === 0 ? j : j === 0 ? i : 0)));
  for (let i = 1; i <= n; i++) {
    for (let j = 1; j <= m; j++) {
      d[i][j] = Math.min(d[i - 1][j - 1] + (text[i - 1] === heard[j - 1] ? 0 : 1), d[i - 1][j] + 1, d[i][j - 1] + 1);
    }
  }
  const at: { heard: number[]; same: boolean }[] = text.map(() => ({ heard: [], same: false }));
  const extra: number[][] = Array.from({ length: n + 1 }, () => []);
  let i = n;
  let j = m;
  while (i > 0 || j > 0) {
    if (i > 0 && j > 0 && d[i][j] === d[i - 1][j - 1] + (text[i - 1] === heard[j - 1] ? 0 : 1)) {
      at[i - 1] = { heard: [j - 1], same: text[i - 1] === heard[j - 1] };
      i--;
      j--;
    } else if (i > 0 && d[i][j] === d[i - 1][j] + 1) {
      at[i - 1] = { heard: [], same: false };
      i--;
    } else {
      extra[i].unshift(j - 1);
      j--;
    }
  }
  return { distance: d[n][m], at, extra };
}

export type Heard = { text: string; models: number };
/** A disputed word (`start` < `end`, its offsets in the text) or place (`start` = `end`). */
export type Disputed = { start: number; end: number; word: string; heard: Heard[] };

export type Review = {
  score: number;
  disputed: Disputed[];
  /** Per transcription, in the order sent: how many words it got wrong against the text. */
  wordsWrong: number[];
};

function tally(into: Map<string, Heard>, said: string) {
  const key = said.toLowerCase();
  const h = into.get(key);
  if (h) h.models++;
  else into.set(key, { text: said, models: 1 });
}

/** The second-look score of a text against what the models heard, the disputed words, and words wrong per model. */
export function review(text: string, transcripts: string[]): Review {
  const tw = words(text);
  const norms = tw.map((w) => w.norm);
  const models = transcripts.map((t) => words(t));
  const aligned = models.map((h) => align(norms, h.map((w) => w.norm)));
  const disputed: Disputed[] = [];
  const half = models.length / 2;
  // Extra words next to a word a model heard differently belong to that word ("Brent a loo" for
  // "Brintaloo"), the word before first; other extra words belong to the place between words.
  const owner = (k: number, p: number) => {
    const at = aligned[k].at;
    return p > 0 && !at[p - 1].same ? p - 1 : p < at.length && !at[p].same ? p : -1;
  };
  const extraAt = (k: number, p: number) => (owner(k, p) === -1 ? aligned[k].extra[p] : []);
  const heardFor = (k: number, p: number) => [
    ...(owner(k, p) === p ? aligned[k].extra[p] : []),
    ...aligned[k].at[p].heard,
    ...(owner(k, p + 1) === p ? aligned[k].extra[p + 1] : []),
  ];
  for (let p = 0; p <= tw.length; p++) {
    // The place before word p: words more than half of the models heard there and the text lacks.
    if (models.length > 0) {
      const there = new Map<string, Heard>();
      models.forEach((m, k) => {
        const extra = extraAt(k, p);
        if (extra.length > 0) tally(there, extra.map((x) => m[x].text).join(" "));
      });
      const count = [...there.values()].reduce((s, h) => s + h.models, 0);
      if (count > half) {
        const at = p < tw.length ? tw[p].start : text.length;
        disputed.push({ start: at, end: at, word: "", heard: [...there.values()].sort((a, b) => b.models - a.models) });
      }
    }
    if (p === tw.length) break;
    const agree = aligned.filter((a) => a.at[p].same).length;
    if (models.length === 0 || agree > half) continue;
    const others = new Map<string, Heard>();
    models.forEach((m, k) => {
      if (!aligned[k].at[p].same) tally(others, heardFor(k, p).map((x) => m[x].text).join(" "));
    });
    disputed.push({ start: tw[p].start, end: tw[p].end, word: tw[p].text, heard: [...others.values()].sort((a, b) => b.models - a.models) });
  }
  return { score: disputed.length, disputed, wordsWrong: aligned.map((a) => a.distance) };
}

/** Whether a take gets a second look (the rule in this module's header). */
export function secondLook(r: Review): boolean {
  if (r.score >= SECOND_LOOK_FROM) return true;
  const models = r.wordsWrong.length;
  return models >= 2 && r.disputed.some((d) => d.heard.length === 1 && d.heard[0].models === models);
}

// ---- other language -------------------------------------------------------------------------------

const SCRIPTS = ["Latin", "Cyrillic", "Greek", "Arabic", "Hebrew", "Han", "Hiragana", "Katakana", "Hangul", "Devanagari", "Thai", "Georgian", "Armenian"] as const;
type Script = (typeof SCRIPTS)[number];
const SCRIPT_RE = Object.fromEntries(SCRIPTS.map((s) => [s, new RegExp(`\\p{Script=${s}}`, "u")])) as Record<Script, RegExp>;

const LANGUAGE_SCRIPTS: Record<string, Script[]> = {
  bg: ["Cyrillic"], ru: ["Cyrillic"], uk: ["Cyrillic"], be: ["Cyrillic"], mk: ["Cyrillic"], kk: ["Cyrillic"], mn: ["Cyrillic"],
  sr: ["Cyrillic", "Latin"],
  el: ["Greek"],
  ar: ["Arabic"], fa: ["Arabic"], ur: ["Arabic"],
  he: ["Hebrew"], yi: ["Hebrew"],
  zh: ["Han"], ja: ["Han", "Hiragana", "Katakana"], ko: ["Hangul", "Han"],
  hi: ["Devanagari"], mr: ["Devanagari"], ne: ["Devanagari"],
  th: ["Thai"], ka: ["Georgian"], hy: ["Armenian"],
};

/** The script most of a text's letters are written in, or null for fewer than 3 letters. */
export function scriptOf(text: string): Script | null {
  const counts = new Map<Script, number>();
  let letters = 0;
  for (const ch of text) {
    if (!/\p{L}/u.test(ch)) continue;
    letters++;
    const s = SCRIPTS.find((x) => SCRIPT_RE[x].test(ch));
    if (s) counts.set(s, (counts.get(s) ?? 0) + 1);
  }
  if (letters < 3) return null;
  let best: Script | null = null;
  for (const [s, c] of counts) if (!best || c > (counts.get(best) ?? 0)) best = s;
  return best;
}

/** True when the text, or at least half of the transcripts that say anything, are not in the language's script. */
export function otherLanguage(language: string, text: string, transcripts: string[]): boolean {
  const expected = LANGUAGE_SCRIPTS[language.split("-")[0]] ?? ["Latin"];
  const foreign = (t: string) => {
    const s = scriptOf(t);
    return s !== null && !expected.includes(s);
  };
  if (foreign(text)) return true;
  const said = transcripts.filter((t) => scriptOf(t) !== null);
  return said.length > 0 && said.filter(foreign).length * 2 >= said.length;
}
