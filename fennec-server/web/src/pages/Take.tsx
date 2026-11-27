// The take beside the table (review.html, REVIEW.md 3, 5, 6, 10, 11, and the owner's review of
// 2026-11-26): when and how long, its flags and state on one quiet line, the To check question, the
// player, the text (always editable, its disputed words marked, what the models heard there on a click),
// each model's full reading with its words wrong behind a disclosure, and the buttons with their keys.
import type { FunctionReturnType } from "convex/server";
import { Popover, Slider } from "radix-ui";
import { Fragment, type ReactNode, useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import type { api } from "../../../convex/_generated/api";
import type { Disputed } from "../../../convex/flags";
import { Btn, Glyph, Info, KeyCap } from "../components/ui";
import { clock, dateLong, words } from "../lib/format";
import { heardPieces, replaceMark, shiftMarks, textPieces } from "../lib/marks";
import type { Player } from "../lib/player";

export type Row = FunctionReturnType<typeof api.web.takes>["page"][number];
export type Detail = FunctionReturnType<typeof api.web.take>;
// `from`: the take's text when editing began, sent with the save; `newer`: it changed meanwhile, so the
// take's text as it is now is shown above the draft, and a save replaces that.
// A text typed here and not saved yet, kept per take until it is saved or reverted. `from`: the take's
// text when typing began, sent with the save; `newer`: it changed meanwhile, so the take's text as it is
// now is shown above the draft, and a save replaces that.
export type Draft = { text: string; from: string; newer?: boolean };

export const STATE = {
  to_review: { glyph: "circle", tone: "sec", word: "To review" },
  approved: { glyph: "done", tone: "success", word: "Approved" },
  left_out: { glyph: "leftout", tone: "sec", word: "Left out" },
} as const;

export function StateWord({ state }: { state: Row["state"] }) {
  const s = STATE[state];
  return (
    <>
      <Glyph name={s.glyph} tone={s.tone} />
      <span className="state-word">{s.word}</span>
    </>
  );
}

export const visible = (text: string) => /[^\s\p{Cf}]/u.test(text);

const SECOND_LOOK = "Your text is the one most different from what the models heard, or the models disagreed and it was kept as it was. Often your text is right; models mishear. Play it to be sure.";
const OTHER_LANGUAGE = (language: string) =>
  `The text, or what the models heard, isn’t ${language === "en" || language.startsWith("en-") ? "English" : "in this session’s language"}. These takes start as left out. Approve puts one back for training.`;

type Props = {
  row: Row;
  detail: Detail | undefined;
  language: string;
  draft: Draft | undefined;
  readOnly: boolean;
  player: Player;
  narrow: boolean;
  onClose: () => void;
  onText: (text: string) => void;
  onCopy: (model: number) => void;
  onSave: (approve: boolean) => void;
  onRevert: () => void;
  onAnswer: (answer: "approve" | "leave_out") => void;
  editorRef: React.RefObject<HTMLTextAreaElement | null>;
  /** Set by the text: goes to the next (1) or previous (-1) marked word and shows what the models heard. */
  markStep: React.RefObject<((step: 1 | -1) => void) | null>;
  slow: boolean;
  onSlow: () => void;
};

export function Take(p: Props) {
  const { row, detail, draft, readOnly, player } = p;
  const text = detail?.text ?? row.text; // the take's text as the server has it
  const value = draft?.text ?? text;
  const [typing, setTyping] = useState(false); // the text has the focus: playback is ⌥Space
  const isPlaying = player.takeId === row.id && player.playing;
  const position = player.takeId === row.id ? player.position : 0;
  const toCheck = row.toCheck !== null && !row.lookedAt;
  const marks = detail ? shiftMarks(detail.text, value, detail.disputed) : [];
  const playKey = typing ? "⌥Space" : "Space";

  return (
    <section className="detail" aria-label="Take">
      <div className="dbody">
        {p.narrow && (
          <div className="row" style={{ marginBottom: 8 }}>
            <Btn compact k="Esc" onClick={p.onClose}>
              Back to the list
            </Btn>
          </div>
        )}
        <div className="dmeta">
          <span className="num">
            {dateLong(Date.parse(row.createdAt))} · {clock(row.durationSeconds)}
          </span>
          <Flags row={row} language={p.language} />
          <span className="spacer" />
          <span className="state">
            <StateWord state={row.state} />
          </span>
        </div>
        {toCheck && <Question reason={row.toCheck} models={detail?.models.length} />}
        <div className="player">
          {row.arrived ? (
            <Btn compact k={playKey} shortcut={typing ? "Alt+Space" : "Space"} onClick={() => void player.toggle(row.id)}>
              {isPlaying ? "Pause" : "Play"}
            </Btn>
          ) : (
            <span className="status meta">
              <Glyph name="dashed" tone="sec" />
              Not here yet
            </span>
          )}
          <Slider.Root
            className="slider"
            value={[position]}
            min={0}
            max={row.durationSeconds}
            step={0.1}
            disabled={!row.arrived}
            onValueChange={([v]) => void player.seekTo(row.id, v)}
          >
            <Slider.Track className="rail">
              <Slider.Range className="range" />
            </Slider.Track>
            <Slider.Thumb className="thumb" aria-label="Position" aria-valuetext={`${clock(position)} of ${clock(row.durationSeconds)}`} />
          </Slider.Root>
          <span className="time">
            {clock(position)} / {clock(row.durationSeconds)}
          </span>
          <button type="button" className={`toggle${p.slow ? " on" : ""}`} aria-pressed={p.slow} aria-keyshortcuts="S" title="Play at 0.75× S" onClick={p.onSlow}>
            {p.slow && <Glyph name="check" />}
            0.75×
            <KeyCap k="S" small />
          </button>
        </div>
        <div className="saidhead">
          <h2 id="said-label">What you said</h2>
          <Info label="About the text">
            <p>The text Fennec has for this take, which training learns from. Type to correct it.</p>
            {marks.length > 0 && <p>Marked words are where most models heard something else. Click one, or press ⌥↓, to see what they heard.</p>}
          </Info>
        </div>
        {draft?.newer && (
          <div className="card warn" role="group" aria-labelledby="newer-label">
            <h3 id="newer-label">Changed while you were editing</h3>
            <Said text={text} marks={[]} />
          </div>
        )}
        {readOnly ? (
          <Said text={text} marks={marks} />
        ) : (
          <TextBox value={value} marks={marks} row={row} player={player} onText={p.onText} editorRef={p.editorRef} markStep={p.markStep} onFocusChange={setTyping} />
        )}
        <Heard detail={detail} text={value} editable={!readOnly} onCopy={p.onCopy} />
      </div>
      <div className="dfoot">
        <Buttons {...p} toCheck={toCheck} />
      </div>
    </section>
  );
}

function Flags({ row, language }: { row: Row; language: string }) {
  const chips: ReactNode[] = [];
  if (row.secondLook)
    chips.push(
      <span className="flag" key="s">
        <Glyph name="eye" />
        Second look
        <Info label="About Second look">
          <p>{SECOND_LOOK}</p>
        </Info>
      </span>,
    );
  if (row.otherLanguage)
    chips.push(
      <span className="flag" key="o">
        <Glyph name="globe" />
        Other language
        <Info label="About Other language">
          <p>{OTHER_LANGUAGE(language)}</p>
        </Info>
      </span>,
    );
  if (row.reviewedBefore)
    chips.push(
      <span className="flag plain" key="r">
        <Glyph name="history" />
        Reviewed before
      </span>,
    );
  if (row.lookedAt)
    chips.push(
      <span className="flag plain" key="l">
        <Glyph name="seen" />
        Looked at
      </span>,
    );
  return chips.length > 0 ? <>{chips}</> : null;
}

function Question({ reason, models }: { reason: Row["toCheck"]; models: number | undefined }) {
  const rewrote = reason === "rewrote";
  return (
    <div className="card warn qcard" role="group" aria-labelledby="q-title">
      <div className="q">
        <Glyph name="warning" tone="warning" />
        <h2 id="q-title">{rewrote ? "Is this what you said?" : "This recording was never reviewed"}</h2>
        <Info label="About To check">
          <p>
            {rewrote
              ? "Heavy corrections are normal and are what Fennec learns from. This is only for when you wrote something different from what you said. Until you answer, it is held out of training and scoring."
              : "Fennec closed before you saw the text. Approve it if the text is right, or edit it first."}
          </p>
        </Info>
      </div>
      <p>{rewrote ? `${models ? `All ${models}` : "The"} models heard something very different from your text.` : "Fennec closed before you saw the text. The audio is safe."}</p>
    </div>
  );
}

function Said({ text, marks }: { text: string; marks: Disputed[] }) {
  return (
    <div className="said" aria-labelledby="said-label" role="group">
      {textPieces(text, marks).map((piece, i) =>
        piece.kind === "text" ? (
          <span key={i}>{piece.text}</span>
        ) : piece.kind === "word" ? (
          <span key={i} className="mark">
            {piece.text}
            <span className="sr"> (marked)</span>
          </span>
        ) : (
          <span key={i} className="mark place">
            <span className="sr">(a word may be missing here)</span>
          </span>
        ),
      )}
    </div>
  );
}

/**
 * The take's text, always editable (owner's review of the page, 2026-11-26): a textarea over a copy of
 * the text in which the disputed words are marked, so the marks show through and move with the words
 * as the user types (REVIEW.md 5). Clicking a marked word, or ⌥↓ ⌥↑, shows what the models heard there:
 * each a button that puts it in place of the word, and Play near it.
 */
function TextBox({
  value,
  marks,
  row,
  player,
  onText,
  editorRef,
  markStep,
  onFocusChange,
}: {
  value: string;
  marks: Disputed[];
  row: Row;
  player: Player;
  onText: (text: string) => void;
  editorRef: React.RefObject<HTMLTextAreaElement | null>;
  markStep: React.RefObject<((step: 1 | -1) => void) | null>;
  onFocusChange: (focused: boolean) => void;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState<{ mark: number; keys: boolean } | null>(null);
  const d = open !== null ? marks.at(open.mark) : undefined;
  const anchor = useRef({ getBoundingClientRect: () => new DOMRect() });
  anchor.current.getBoundingClientRect = () => box.current?.querySelector(`[data-mark="${open?.mark}"]`)?.getBoundingClientRect() ?? new DOMRect();

  // The field is as tall as its text, so it never scrolls inside and the marks stay under their words.
  const fit = useCallback(() => {
    const el = editorRef.current;
    if (!el) return;
    el.style.height = "auto";
    el.style.height = `${el.scrollHeight + el.offsetHeight - el.clientHeight}px`;
  }, [editorRef]);
  useLayoutEffect(fit, [fit, value]);
  useEffect(() => {
    let width = 0; // only a new width rewraps the text; fitting changes the height, never the width
    const o = new ResizeObserver(([e]) => {
      if (e.contentRect.width === width) return;
      width = e.contentRect.width;
      fit();
    });
    if (box.current) o.observe(box.current);
    return () => o.disconnect();
  }, [fit]);
  // Another take: no word is open, and a focused field starts at the end of the text.
  const shownId = useRef(row.id);
  useLayoutEffect(() => {
    if (shownId.current === row.id) return;
    shownId.current = row.id;
    setOpen(null);
    const el = editorRef.current;
    if (el && document.activeElement === el) el.setSelectionRange(el.value.length, el.value.length);
  }, [row.id, editorRef]);

  const order = marks.map((m, i) => ({ ...m, i })).sort((a, b) => a.start - b.start || a.end - b.end);
  markStep.current = (step) => {
    const el = editorRef.current;
    if (!el || order.length === 0) return;
    const at = open !== null ? order.findIndex((m) => m.i === open.mark) : -1;
    const next =
      at >= 0
        ? order[(at + step + order.length) % order.length]
        : step > 0
          ? (order.find((m) => m.start >= el.selectionEnd) ?? order[0])
          : (order.findLast((m) => m.end <= el.selectionStart) ?? order[order.length - 1]);
    el.setSelectionRange(next.start, next.end); // after Esc, typing replaces it
    setOpen({ mark: next.i, keys: true });
  };
  // By the keys, the word's choices have the focus, also when ⌥↓ ⌥↑ go on from one word to the next.
  useEffect(() => {
    if (!open?.keys) return;
    const f = requestAnimationFrame(() => document.querySelector<HTMLButtonElement>(".wordpop button")?.focus());
    return () => cancelAnimationFrame(f);
  }, [open]);

  const markAt = (pos: number) => marks.findIndex((m) => pos >= m.start && pos <= m.end);
  const use = (m: Disputed, heard: string) => {
    const el = editorRef.current;
    if (!el) return;
    const r = replaceMark(value, m, heard);
    el.focus();
    el.setSelectionRange(m.start, m.end);
    // Through the editing commands, so ⌘Z in the field takes it back; nothing newer keeps the field's undo.
    // eslint-disable-next-line @typescript-eslint/no-deprecated
    if (!document.execCommand("insertText", false, r.text.slice(m.start, r.text.length - (value.length - m.end)))) onText(r.text);
    el.setSelectionRange(r.start, r.end);
    setOpen(null);
  };
  const before = (at: number) => value.slice(0, at).trim().split(/\s+/).at(-1) ?? "";
  const what = d ? (d.start === d.end ? (d.start === 0 ? "at the start" : `after “${before(d.start)}”`) : `“${value.slice(d.start, d.end)}”`) : "";

  return (
    <Popover.Root open={d !== undefined} onOpenChange={(o) => !o && setOpen(null)}>
      <Popover.Anchor virtualRef={anchor} />
      <div className="said editbox" ref={box}>
        <div className="mirror" aria-hidden="true">
          {textPieces(value, marks).map((piece, i) =>
            piece.kind === "text" ? (
              <span key={i}>{piece.text}</span>
            ) : (
              <span key={i} data-mark={piece.mark} className={`mark${piece.kind === "place" ? " place" : ""}${open?.mark === piece.mark ? " open" : ""}`}>
                {piece.kind === "word" ? piece.text : ""}
              </span>
            ),
          )}
        </div>
        <textarea
          ref={editorRef}
          data-editor
          aria-labelledby="said-label"
          aria-describedby={marks.length > 0 ? "said-marks" : undefined}
          value={value}
          spellCheck
          rows={1}
          onChange={(e) => {
            setOpen(null);
            onText(e.target.value);
          }}
          onClick={(e) => {
            const el = e.currentTarget;
            const i = el.selectionStart === el.selectionEnd ? markAt(el.selectionStart) : -1;
            setOpen(i >= 0 ? { mark: i, keys: false } : null);
          }}
          onFocus={() => onFocusChange(true)}
          onBlur={() => onFocusChange(false)}
        />
        {marks.length > 0 && (
          <span id="said-marks" className="sr">
            {marks.length} marked {marks.length === 1 ? "place" : "places"}, where most models heard something else. ⌥↓ goes to each.
          </span>
        )}
      </div>
      <Popover.Portal>
        <Popover.Content
          className="popover wordpop"
          side="bottom"
          align="start"
          sideOffset={8}
          collisionPadding={16}
          aria-label={`What the models heard ${d?.start === d?.end ? "" : "for "}${what}`}
          // Opened by a click, the focus stays in the text, so typing goes on; by ⌥↓, it comes here.
          onOpenAutoFocus={(e) => !open?.keys && e.preventDefault()}
          onCloseAutoFocus={(e) => e.preventDefault()}
          onEscapeKeyDown={() => {
            const el = editorRef.current;
            if (!open?.keys || !el || !d) return;
            el.focus();
            el.setSelectionRange(d.start, d.end);
          }}
          onKeyDown={(e) => {
            if (!["ArrowRight", "ArrowLeft", "ArrowDown", "ArrowUp"].includes(e.key)) return;
            e.preventDefault();
            // ⌥↓ ⌥↑ go on to the next or previous marked word; plain arrows from choice to choice.
            if (e.altKey && (e.key === "ArrowDown" || e.key === "ArrowUp")) return markStep.current?.(e.key === "ArrowDown" ? 1 : -1);
            const all = [...e.currentTarget.querySelectorAll("button")];
            const at = all.indexOf(document.activeElement as HTMLButtonElement);
            all.at((at + (e.key === "ArrowRight" || e.key === "ArrowDown" ? 1 : -1)) % all.length)?.focus();
          }}
        >
          {d && (
            <div className="row wrap">
              {d.heard.map((h) => {
                if (h.text === "" && d.start === d.end) return null;
                const label = h.text === "" ? "nothing" : h.text;
                return (
                  <button key={h.text} type="button" className="btn compact alt" onClick={() => use(d, h.text)}>
                    <span className="sr">Use </span>
                    {label}
                    <span className="src">
                      · {h.models} {h.models === 1 ? "model" : "models"}
                    </span>
                  </button>
                );
              })}
              {row.arrived && (
                <button type="button" className="btn compact" onClick={() => void player.seekTo(row.id, (d.start / Math.max(1, value.length)) * row.durationSeconds - 1, true)}>
                  <Glyph name="play" />
                  Play near it
                </button>
              )}
            </div>
          )}
        </Popover.Content>
      </Popover.Portal>
    </Popover.Root>
  );
}

const HEARD_OPEN = "fennec-heard-open";
const remembered = () => {
  try {
    return localStorage.getItem(HEARD_OPEN) === "1";
  } catch {
    return false;
  }
};

/** Each model's full reading, against the text: a disclosure, closed until opened, remembered. */
function Heard({ detail, text, editable, onCopy }: { detail: Detail | undefined; text: string; editable: boolean; onCopy: (model: number) => void }) {
  const [open, setOpen] = useState(remembered);
  if (!detail || detail.models.length === 0) return null;
  const plain = detail.otherLanguage;
  const flip = () => {
    setOpen(!open);
    try {
      localStorage.setItem(HEARD_OPEN, open ? "0" : "1");
    } catch {
      // not kept: it opens closed next time
    }
  };
  return (
    <>
      <div className="heardhead">
        <h2>
          <button type="button" className="disclose" aria-expanded={open} aria-controls="heard" onClick={flip}>
            <Glyph name={open ? "shown" : "shut"} />
            What each model heard
          </button>
        </h2>
        <Info label="About what each model heard">
          <p>Each speech model’s full reading, against your text: struck words are what it heard, bold words are yours.</p>
          {editable && <p>⌥1 to ⌥9 start from what that model heard; ⌘Z takes it back.</p>}
        </Info>
        {open && <span className="meta">Words wrong</span>}
      </div>
      {open && (
        <div className="heard" id="heard">
          {detail.models.map((m, i) => {
            const r = plain ? null : heardPieces(m.text, text);
            return (
              <Fragment key={i}>
                <div className="m">
                  {editable && i < 9 && <KeyCap k={`⌥${i + 1}`} small />}
                  {editable && i < 9 ? (
                    <button type="button" className="link" style={{ color: "inherit", textDecoration: "none", fontWeight: 600, fontSize: 14, textAlign: "left" }} onClick={() => onCopy(i + 1)} aria-keyshortcuts={`Alt+${i + 1}`} aria-label={`Start from what ${m.model} heard`}>
                      {m.model}
                    </button>
                  ) : (
                    <span>{m.model}</span>
                  )}
                </div>
                <div>{r ? <Pieces pieces={r.pieces} /> : m.text}</div>
                <div className="w">{r ? words(r.wordsWrong) : <span aria-label="not counted">—</span>}</div>
              </Fragment>
            );
          })}
        </div>
      )}
    </>
  );
}

function Pieces({ pieces }: { pieces: ReturnType<typeof heardPieces>["pieces"] }) {
  return (
    <>
      {pieces.map((x, i) =>
        x.kind === "same" ? (
          <span key={i}>{x.text}</span>
        ) : x.kind === "wrong" ? (
          <span key={i}>
            <s>
              <span className="sr">heard </span>
              {x.heard}
            </s>{" "}
            <b>
              <span className="sr">for </span>
              {x.said}
            </b>
          </span>
        ) : x.kind === "extra" ? (
          <span key={i} className="xtra">
            <span className="sr">extra </span>
            {x.heard}
          </span>
        ) : (
          <span key={i} className="miss">
            <span className="sr">missing </span>
            {x.said}
          </span>
        ),
      )}
    </>
  );
}

function Buttons(p: Props & { toCheck: boolean }) {
  const { row, draft, readOnly } = p;
  if (readOnly) return <span className="meta">Finished: the takes can’t be changed.</span>;
  const ok = !draft || visible(draft.text);
  return (
    <>
      {draft && (
        <>
          <Btn k="⌘S" shortcut="Meta+S" disabled={!ok} onClick={() => p.onSave(false)}>
            Save
          </Btn>
          <Btn k="Esc" onClick={p.onRevert}>
            Revert
          </Btn>
        </>
      )}
      <span className="spacer" />
      <Btn k="⌘⌫" shortcut="Meta+Backspace" disabled={row.state === "left_out"} onClick={() => p.onAnswer("leave_out")}>
        {p.toCheck ? "Leave it out" : "Leave out"}
      </Btn>
      {/* Approving saves what was typed: one step (REVIEW.md 3, 11). */}
      <Btn kind="primary" k="⌘↩" shortcut="Meta+Enter" disabled={!ok} onClick={() => p.onSave(true)}>
        {draft ? "Save and approve" : p.toCheck ? "Yes, it’s right" : row.state === "approved" ? "It’s right" : "Approve"}
      </Btn>
    </>
  );
}

/** Many rows chosen with ⇧↓ ⇧↑: the buttons name their scope (REVIEW.md 7). */
export function Many({ n, onAnswer, readOnly }: { n: number; onAnswer: (a: "approve" | "leave_out") => void; readOnly: boolean }) {
  return (
    <section className="detail" aria-label="Takes chosen">
      <div className="dbody">
        <h2>{n} takes chosen</h2>
      </div>
      <div className="dfoot">
        <span className="spacer" />
        {!readOnly && (
          <>
            <Btn k="⌘⌫" shortcut="Meta+Backspace" onClick={() => onAnswer("leave_out")}>
              Leave out {n}
            </Btn>
            <Btn kind="primary" k="⌘↩" shortcut="Meta+Enter" onClick={() => onAnswer("approve")}>
              Approve {n}
            </Btn>
          </>
        )}
      </div>
    </section>
  );
}

/** The end of the pile (REVIEW.md 4): Undo, and a way back to All. */
export function EndOfPile({ onUndo, onAll }: { onUndo: () => void; onAll: () => void }) {
  return (
    <section className="detail" aria-label="Take">
      <div className="dbody">
        <div className="empty" style={{ padding: 0 }}>
          <h2>Nothing left to look at</h2>
          <div className="row">
            <Btn k="⌘Z" shortcut="Meta+Z" onClick={onUndo}>
              Undo
            </Btn>
            <Btn kind="primary" onClick={onAll}>
              Show all
            </Btn>
          </div>
        </div>
      </div>
    </section>
  );
}
