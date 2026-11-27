// The review page's own logic (web/src/lib): its keys, the marks on the text and on what each model
// heard, and the rows that never move under the user.
import { describe, expect, test } from "vitest";
import { review } from "../convex/flags";
import { command, type Ctx, type KeyLike } from "../web/src/lib/keys";
import { heardPieces, replaceMark, shiftMarks, textPieces } from "../web/src/lib/marks";
import { keepInPlace, nextToLookAt } from "../web/src/lib/rows";

const key = (k: string, over: Partial<KeyLike> = {}): KeyLike => ({ key: k, code: "", metaKey: false, ctrlKey: false, altKey: false, shiftKey: false, repeat: false, ...over });
const run = (e: KeyLike, ctx: Ctx = "table") => command(e, ctx)?.do ?? null;

describe("keys", () => {
  test("walking, playing, answering, as the wireframes' README and REVIEW.md say", () => {
    expect(run(key("ArrowDown"))).toBe("next");
    expect(run(key("j"))).toBe("next");
    expect(run(key("ArrowUp", { shiftKey: true }))).toBe("extendPrev");
    expect(run(key(" "))).toBe("play");
    expect(run(key("ArrowLeft"))).toBe("back");
    expect(run(key("Enter"))).toBe("edit");
    expect(run(key("Enter", { metaKey: true }))).toBe("approve");
    expect(run(key("Backspace", { metaKey: true }))).toBe("leaveOut");
    expect(run(key("l", { metaKey: true }))).toBeNull(); // ⌘L stays the browser's (REVIEW.md 8)
    expect(run(key("z", { metaKey: true }))).toBe("undo");
    expect(run(key("z", { metaKey: true, shiftKey: true }))).toBeNull();
    expect(run(key("/"))).toBe("search");
    expect(run(key("?", { shiftKey: true }))).toBe("keys");
    expect(run(key("s"))).toBe("slow");
    expect(run(key("End"))).toBe("last");
    expect(run(key("Backspace"))).toBeNull(); // a bare key never answers
  });

  test("keys that change data ignore key repeat; walking repeats", () => {
    for (const e of [key("Enter", { metaKey: true }), key("Backspace", { metaKey: true }), key("z", { metaKey: true }), key("Enter")]) {
      expect(run({ ...e, repeat: true })).toBeNull();
    }
    expect(run(key("ArrowDown", { repeat: true }))).toBe("next");
  });

  test("no key acts in the search field; a button keeps Space and Return; a slider or checkbox its arrows", () => {
    expect(run(key("ArrowDown"), "field")).toBeNull();
    expect(run(key("Enter", { metaKey: true }), "field")).toBeNull();
    expect(run(key(" "), "control")).toBeNull();
    expect(run(key("Enter"), "control")).toBeNull();
    expect(run(key("ArrowDown"), "control")).toBe("next");
    expect(run(key("Enter", { metaKey: true }), "control")).toBe("approve");
    expect(run(key("ArrowLeft"), "widget")).toBeNull();
    expect(run(key("Enter", { metaKey: true }), "widget")).toBe("approve");
  });

  test("in the text: its own Save, Save and approve and Revert, and ⌥ keys by their physical key", () => {
    expect(run(key("Enter", { metaKey: true }), "editor")).toBe("saveApprove");
    expect(run(key("s", { metaKey: true }), "editor")).toBe("save");
    expect(run(key("Escape"), "editor")).toBe("cancel");
    expect(run(key("Escape", { repeat: true }), "editor")).toBeNull(); // holding Esc reverts, and stays
    expect(command(key("ArrowDown", { altKey: true }), "editor")).toEqual({ do: "mark", step: 1 });
    expect(command(key("ArrowUp", { altKey: true }), "editor")).toEqual({ do: "mark", step: -1 });
    expect(run(key(" "), "editor")).toBeNull(); // Space types a space
    expect(run(key("Backspace", { metaKey: true }), "editor")).toBeNull(); // the field's own: never Leave out
    expect(run(key("z", { metaKey: true }), "editor")).toBeNull(); // the field's own undo
    expect(run(key(" ", { altKey: true, code: "Space" }), "editor")).toBe("play"); // ⌥Space types a no-break space
    expect(command(key("¡", { altKey: true, code: "Digit1" }), "editor")).toEqual({ do: "copy", model: 1 });
    expect(run(key("¡", { altKey: true, code: "Digit1", repeat: true }), "editor")).toBeNull();
    expect(run(key("ArrowDown"), "editor")).toBeNull();
    expect(run(key("Enter"), "editor")).toBeNull(); // Return types a new line
  });
});

describe("marks", () => {
  const text = "Please book the physio for Thursday at ten.";
  const r = review(text, ["Please book the physio for Tuesday at ten.", "Please book the fizzy oh for Tuesday at ten."]);

  test("the text is cut at its disputed words", () => {
    const pieces = textPieces(text, r.disputed);
    expect(pieces.map((p) => (p.kind === "text" ? p.text : p.kind === "word" ? `[${p.text}]` : "^")).join("")).toBe("Please book the [physio] for [Thursday] at ten.");
    // Marks that no longer fit the text (it changed) are dropped, not drawn in the wrong place.
    expect(textPieces("Short.", r.disputed)).toEqual([{ kind: "text", text: "Short." }]);
  });

  test("a place where most models heard more words is a mark of its own", () => {
    const t = "Remind me to call the neurologist Monday morning.";
    const d = review(t, ["Remind me to call the neurologist on Monday morning.", "remind me to call the neurologist on monday morning"]).disputed;
    expect(d).toHaveLength(1);
    expect(textPieces(t, d).map((p) => p.kind)).toEqual(["text", "place", "text"]);
    expect(replaceMark(t, d[0], "on").text).toBe("Remind me to call the neurologist on Monday morning.");
  });

  test("picking what the models heard replaces the word and selects it", () => {
    const thursday = r.disputed[1];
    const out = replaceMark(text, thursday, "Tuesday");
    expect(out.text).toBe("Please book the physio for Tuesday at ten.");
    expect(out.text.slice(out.start, out.end)).toBe("Tuesday");
  });

  test("marks stay while the text is edited: before and after the edit they move with their words; on it they go", () => {
    const [physio, thursday] = r.disputed;
    const later = shiftMarks(text, "Please book the physio for Thursday at ten sharp.", r.disputed);
    expect(later).toEqual(r.disputed);
    const earlier = shiftMarks(text, "Please do book the physio for Thursday at ten.", r.disputed);
    expect(earlier.map((d) => "Please do book the physio for Thursday at ten.".slice(d.start, d.end))).toEqual(["physio", "Thursday"]);
    expect(shiftMarks(text, "Please book the physio for Tuesday at ten.", r.disputed)).toEqual([physio]);
    expect(shiftMarks(text, "Please book the physios for Thursday at ten.", r.disputed).map((d) => d.word)).toEqual([thursday.word]);
  });

  test("what a model heard: same words with its punctuation, wrong, extra and missing runs; words wrong as the server counts", () => {
    const { pieces, wordsWrong } = heardPieces("Please book the fizzy oh for Tuesday at ten.", text);
    expect(pieces).toEqual([
      { kind: "same", text: "Please book the " },
      { kind: "wrong", heard: "fizzy oh", said: "physio" },
      { kind: "same", text: " for " },
      { kind: "wrong", heard: "Tuesday", said: "Thursday" },
      { kind: "same", text: " at ten." },
    ]);
    expect(wordsWrong).toBe(r.wordsWrong[1]);
    expect(heardPieces("Remind me to call the neurologist on Monday.", "Remind me to call the neurologist Monday.").pieces).toContainEqual({ kind: "extra", heard: "on" });
    expect(heardPieces("Remind me to call Monday.", "Remind me to call the neurologist Monday.").pieces).toContainEqual({ kind: "missing", said: "the neurologist" });
    expect(heardPieces("", "Two words").pieces).toEqual([{ kind: "missing", said: "Two words" }]);
  });
});

describe("rows", () => {
  test("a row answered here stays where it was when the filter no longer lists it", () => {
    expect(keepInPlace(["a", "b", "c", "d"], ["a", "c", "d"], new Set(["b"]))).toEqual(["a", "b", "c", "d"]);
    expect(keepInPlace(["a", "b", "c"], ["b", "c"], new Set(["a"]))).toEqual(["a", "b", "c"]);
    // Not answered here (withdrawn in the app, say): it goes.
    expect(keepInPlace(["a", "b", "c"], ["a", "c"], new Set())).toEqual(["a", "c"]);
    // Rows that come back (undo) take the server's place; new pages add to the end.
    expect(keepInPlace(["a", "b"], ["a", "b", "c", "d"], new Set(["b"]))).toEqual(["a", "b", "c", "d"]);
    expect(keepInPlace(["a", "b", "c"], [], new Set(["a", "b", "c"]))).toEqual(["a", "b", "c"]);
  });

  test("the next take not looked at, after the one answered", () => {
    const rows = [{ lookedAt: false }, { lookedAt: true }, { lookedAt: true }, { lookedAt: false }];
    expect(nextToLookAt(rows, 0)).toBe(3);
    expect(nextToLookAt(rows, 3)).toBe(-1);
  });
});
