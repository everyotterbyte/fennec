import { expect, test } from "vitest";
import { align, otherLanguage, review, scriptOf, SECOND_LOOK_FROM, secondLook, words } from "../convex/flags";

test("words keep their offsets and fold case and apostrophes for comparing", () => {
  expect(words("Don’t stop, Mr. O'Neil!")).toEqual([
    { text: "Don’t", norm: "don't", start: 0, end: 5 },
    { text: "stop", norm: "stop", start: 6, end: 10 },
    { text: "Mr", norm: "mr", start: 12, end: 14 },
    { text: "O'Neil", norm: "o'neil", start: 16, end: 22 },
  ]);
  expect(words("Утре в 10")).toEqual([
    { text: "Утре", norm: "утре", start: 0, end: 4 },
    { text: "в", norm: "в", start: 5, end: 6 },
    { text: "10", norm: "10", start: 7, end: 9 },
  ]);
});

test("align: substitutions, missing words and extra words", () => {
  const a = align(["book", "the", "physio"], ["book", "a", "fizzy", "oh"]);
  expect(a.distance).toBe(3);
  expect(a.at.map((x) => x.same)).toEqual([true, false, false]);
  const b = align(["call", "me"], ["please", "call", "me", "now"]);
  expect(b.distance).toBe(2);
  expect(b.extra[0]).toEqual([0]);
  expect(b.extra[2]).toEqual([3]);
  expect(b.at.every((x) => x.same)).toBe(true);
  expect(align([], ["hello"]).extra[0]).toEqual([0]);
});

test("a text every model heard the same way has nothing disputed", () => {
  const r = review("Please book the physio for Thursday at ten.", ["please book the physio for thursday at ten", "Please book the physio for Thursday at ten"]);
  expect(r).toEqual({ score: 0, disputed: [], wordsWrong: [0, 0] });
});

test("a word every model heard differently is disputed, with what they heard and how many", () => {
  const text = "Please book the physio for Thursday at ten.";
  const r = review(text, [
    "Please book the physio for Tuesday at ten.",
    "Please book the physio for Tuesday at 10.",
    "Please book the fizzy oh for Tuesday at ten.",
    "Please book the physio for Tuesday at ten.",
  ]);
  const thursday = r.disputed.find((d) => d.word === "Thursday");
  expect(thursday).toEqual({ start: text.indexOf("Thursday"), end: text.indexOf("Thursday") + 8, word: "Thursday", heard: [{ text: "Tuesday", models: 4 }] });
  // One model of four mishearing "physio" or "ten" is not a dispute.
  expect(r.disputed.map((d) => d.word)).toEqual(["Thursday"]);
  expect(r.score).toBe(1);
  expect(r.wordsWrong).toEqual([1, 2, 3, 1]); // "fizzy oh" for "physio" is two words wrong
});

test("a text kept as one model had it while the others heard otherwise is disputed", () => {
  const r = review("Meet Brintaloo at the harbour", ["Meet Brintaloo at the harbour", "Meet Brent a loo at the harbour", "Meet Brindle at the harbor"]);
  expect(r.disputed.map((d) => [d.word, d.heard.map((h) => h.text).sort()])).toEqual([["Brintaloo", ["Brent a loo", "Brindle"]]]);
  expect(r.score).toBe(1); // one disputed word: below SECOND_LOOK_FROM
  const two = review("Meet Brintaloo in Glenmorrow", ["Meet Brintaloo in Glenmorrow", "Meet Brent a loo in Glen Morrow", "Meet Brindle in Glenn Morrow"]);
  expect(two.score).toBe(SECOND_LOOK_FROM);
});

test("one wrong word gets a second look only when every model heard the same other word", () => {
  // Nobody fixed "glue": all three models heard "blue".
  const all = ["The keys are in the blue drawer.", "The keys are in the blue drawer.", "the keys are in the blue drawer"];
  expect(secondLook(review("The keys are in the glue drawer.", all))).toBe(true);
  // The models disagree with each other about the one word: not enough on its own.
  expect(secondLook(review("Meet Brintaloo at the harbour", ["Meet Brintaloo at the harbour", "Meet Brent a loo at the harbour", "Meet Brindle at the harbor"]))).toBe(false);
  // A single model is no agreement.
  expect(secondLook(review("The keys are in the glue drawer.", ["The keys are in the blue drawer."]))).toBe(false);
  expect(secondLook(review("Meet Brintaloo in Glenmorrow", ["Meet Brintaloo in Glenmorrow", "Meet Brent a loo in Glen Morrow", "Meet Brindle in Glenn Morrow"]))).toBe(true);
});

test("words most models heard that the text lacks are a disputed place, between words", () => {
  const text = "call me later";
  const r = review(text, ["please call me later", "please call me later", "call me later"]);
  expect(r.disputed).toEqual([{ start: 0, end: 0, word: "", heard: [{ text: "please", models: 2 }] }]);
  const end = review("call me", ["call me now", "call me now"]);
  expect(end.disputed).toEqual([{ start: 7, end: 7, word: "", heard: [{ text: "now", models: 2 }] }]);
});

test("with two models, any disagreement with the text counts; with none, nothing does", () => {
  expect(review("a b c", ["a x c", "a b c"]).score).toBe(1);
  expect(review("a b c", []).score).toBe(0);
  expect(review("", ["something was said"]).score).toBe(1);
});

test("script detection: the script most letters are in, nothing for under 3 letters", () => {
  expect(scriptOf("Добро утро, как си")).toBe("Cyrillic");
  expect(scriptOf("Call Иван at noon tomorrow")).toBe("Latin");
  expect(scriptOf("12:30 ok")).toBeNull();
  expect(scriptOf("東京へ行きます")).toBe("Hiragana");
});

test("other language: the text, or at least half of the transcripts, in a script the language doesn't use", () => {
  expect(otherLanguage("en", "Добро утро, как си днес", ["dobro utro kak si dnes"])).toBe(true);
  expect(otherLanguage("en", "dobro utro", ["Добро утро", "Добро утро", "dobro utro"])).toBe(true);
  expect(otherLanguage("en", "good morning", ["Добро утро", "good morning", "good morning"])).toBe(false);
  expect(otherLanguage("en-GB", "Call Иван at noon", ["call Ivan at noon"])).toBe(false);
  expect(otherLanguage("bg", "Добро утро", ["Добро утро"])).toBe(false);
  expect(otherLanguage("bg", "Good morning everyone", ["Добро утро"])).toBe(true);
  expect(otherLanguage("sr", "Dobro jutro", ["Добро јутро"])).toBe(false);
  expect(otherLanguage("en", "ok", ["да"])).toBe(false); // too short to tell
});
