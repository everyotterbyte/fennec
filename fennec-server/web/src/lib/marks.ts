// Marks on the take's text and on what each model heard (the style guide's Suggestion text and Error
// marks). The word alignment is the server's (convex/flags.ts), so the page's words wrong are its.
import { align, type Disputed, words } from "../../../convex/flags";

/** The take's text cut at its disputed words (REVIEW.md 5): plain runs, marked words, and places. */
export type TextPiece = { kind: "text"; text: string } | { kind: "word"; text: string; mark: number } | { kind: "place"; mark: number };

export function textPieces(text: string, disputed: Disputed[]): TextPiece[] {
  const out: TextPiece[] = [];
  let at = 0;
  const marks = disputed.map((d, i) => ({ ...d, i })).sort((a, b) => a.start - b.start || a.end - b.end);
  for (const d of marks) {
    if (d.start < at || d.end > text.length) continue; // stale marks for a text that changed
    if (d.start > at) out.push({ kind: "text", text: text.slice(at, d.start) });
    out.push(d.start === d.end ? { kind: "place", mark: d.i } : { kind: "word", text: text.slice(d.start, d.end), mark: d.i });
    at = d.end;
  }
  if (at < text.length) out.push({ kind: "text", text: text.slice(at) });
  return out;
}

/**
 * The marks of `base` on an edit of it, `text`: a mark before or after the part that changed moves with
 * its words; one touching it goes (that word was edited). So the marks stay while the user types.
 */
export function shiftMarks(base: string, text: string, disputed: Disputed[]): Disputed[] {
  if (base === text) return disputed;
  const most = Math.min(base.length, text.length);
  let head = 0;
  while (head < most && base[head] === text[head]) head++;
  let tail = 0;
  while (tail < most - head && base[base.length - 1 - tail] === text[text.length - 1 - tail]) tail++;
  const delta = text.length - base.length;
  return disputed.flatMap((d) => (d.end < head ? [d] : d.start > base.length - tail ? [{ ...d, start: d.start + delta, end: d.end + delta }] : []));
}

/** The text with a disputed word replaced by what a model heard, or the words a model heard put in a place. */
export function replaceMark(text: string, d: Pick<Disputed, "start" | "end">, heard: string): { text: string; start: number; end: number } {
  if (d.start !== d.end) return { text: text.slice(0, d.start) + heard + text.slice(d.end), start: d.start, end: d.start + heard.length };
  const before = d.start > 0 && !/\s/.test(text[d.start - 1]) ? " " : "";
  const after = d.start < text.length && !/\s/.test(text[d.start]) ? " " : "";
  const insert = before + heard + after;
  return { text: text.slice(0, d.start) + insert + text.slice(d.start), start: d.start + before.length, end: d.start + before.length + heard.length };
}

/**
 * What one model heard, marked against the text: words it heard as written, and runs where it differs.
 * A run is wrong (it heard other words: struck, then the text's words in bold), extra (it heard words
 * the text lacks: struck in a dashed outline) or missing (it heard nothing for words of the text: bold in
 * a dashed outline). The model's own spacing and punctuation are kept.
 */
export type HeardPiece =
  | { kind: "same"; text: string }
  | { kind: "wrong"; heard: string; said: string }
  | { kind: "extra"; heard: string }
  | { kind: "missing"; said: string };

export function heardPieces(heard: string, text: string): { pieces: HeardPiece[]; wordsWrong: number } {
  const tw = words(text);
  const hw = words(heard);
  const a = align(
    tw.map((w) => w.norm),
    hw.map((w) => w.norm),
  );
  // The alignment in order: extra words before each word of the text, then that word.
  type Op = { h: number | null; t: number | null; same: boolean };
  const ops: Op[] = [];
  for (let p = 0; p <= tw.length; p++) {
    for (const h of a.extra[p]) ops.push({ h, t: null, same: false });
    if (p === tw.length) break;
    const at = a.at[p];
    if (at.heard.length === 0) ops.push({ h: null, t: p, same: false });
    else ops.push({ h: at.heard[0], t: p, same: at.same });
  }
  const pieces: HeardPiece[] = [];
  let cursor = 0; // in `heard`
  const same = (text: string) => {
    const last = pieces.at(-1);
    if (last?.kind === "same") last.text += text;
    else pieces.push({ kind: "same", text });
  };
  const gap = (upTo: number) => {
    if (upTo > cursor) same(heard.slice(cursor, upTo));
    cursor = Math.max(cursor, upTo);
  };
  for (let i = 0; i < ops.length; ) {
    const op = ops[i];
    if (op.same && op.h !== null) {
      gap(hw[op.h].start);
      gap(hw[op.h].end);
      i++;
      continue;
    }
    let j = i;
    while (j < ops.length && !ops[j].same) j++;
    const run = ops.slice(i, j);
    const hs = run.flatMap((o) => (o.h === null ? [] : [o.h]));
    const ts = run.flatMap((o) => (o.t === null ? [] : [o.t]));
    const said = ts.map((t) => tw[t].text).join(" ");
    if (hs.length > 0) {
      gap(hw[hs[0]].start);
      const h = heard.slice(hw[hs[0]].start, hw[hs[hs.length - 1]].end);
      cursor = hw[hs[hs.length - 1]].end;
      pieces.push(ts.length > 0 ? { kind: "wrong", heard: h, said } : { kind: "extra", heard: h });
    } else {
      // Nothing heard: the text's words go where the next heard word starts.
      const next = ops.slice(j).find((o) => o.h !== null);
      gap(next && next.h !== null ? hw[next.h].start : heard.length);
      pieces.push({ kind: "missing", said });
      if (next) same(" ");
    }
    i = j;
  }
  gap(heard.length);
  return { pieces, wordsWrong: a.distance };
}
