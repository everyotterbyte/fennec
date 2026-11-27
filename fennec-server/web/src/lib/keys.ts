// The review's keys (planning/server/wireframes/README.md, Keys for review, as amended by REVIEW.md):
// which command a key press is, given where the focus is. Pure, so it is tested without a browser.
//
// - "table": the table or the page itself has the focus: every key below.
// - "control": a button or link: every key but Space and Return, which still press it.
// - "widget": a slider, checkbox or radio: only the ⌘ keys, so its arrows still work.
// - "field": a text field such as search: nothing ("No key acts while the search field has the focus").
// - "editor": the take's text, which is always editable: typing types, Space is a space and ⌘Z is the
//   field's own. It has its own Save, Save and approve and Revert (Esc), and the stated exception of
//   playback, the marked words and copy-from-model, ⌥ keys that never type into the field (REVIEW.md 11).
//
// Keys that change data need ⌘ and ignore key repeat (REVIEW.md 7). Leave out is ⌘⌫ (REVIEW.md 8).

export type Ctx = "table" | "control" | "widget" | "field" | "editor";

export type Command =
  | { do: "next" | "prev" | "extendNext" | "extendPrev" | "pageDown" | "pageUp" | "first" | "last" }
  | { do: "play" | "back" | "forward" | "slow" }
  | { do: "edit" | "approve" | "leaveOut" | "undo" }
  | { do: "search" | "keys" | "escape" }
  | { do: "save" | "saveApprove" | "cancel" }
  | { do: "mark"; step: 1 | -1 }
  | { do: "copy"; model: number };

export type KeyLike = Pick<KeyboardEvent, "key" | "code" | "metaKey" | "ctrlKey" | "altKey" | "shiftKey" | "repeat">;

const changesData = new Set(["approve", "leaveOut", "undo", "save", "saveApprove", "cancel", "copy", "edit"]);

export function command(e: KeyLike, ctx: Ctx): Command | null {
  const c = raw(e, ctx);
  if (c && e.repeat && changesData.has(c.do)) return null;
  return c;
}

function raw(e: KeyLike, ctx: Ctx): Command | null {
  const mod = e.metaKey || e.ctrlKey;
  if (ctx === "field") return null;
  if (ctx === "editor") {
    if (e.key === "Escape") return { do: "cancel" };
    if (mod && !e.altKey && e.key === "Enter") return { do: "saveApprove" };
    if (mod && !e.altKey && !e.shiftKey && e.key.toLowerCase() === "s") return { do: "save" };
    // ⌥ keys by their physical key: on a Mac ⌥1 types "¡" and ⌥Space a no-break space.
    if (e.altKey && !mod && e.code === "Space") return { do: "play" };
    if (e.altKey && !mod && (e.key === "ArrowDown" || e.key === "ArrowUp")) return { do: "mark", step: e.key === "ArrowDown" ? 1 : -1 };
    const digit = /^Digit([1-9])$/.exec(e.code);
    if (e.altKey && !mod && digit) return { do: "copy", model: Number(digit[1]) };
    return null;
  }
  if (mod && !e.altKey && !e.shiftKey) {
    if (e.key === "Enter") return { do: "approve" };
    if (e.key === "Backspace") return { do: "leaveOut" };
    if (e.key.toLowerCase() === "z") return { do: "undo" };
    return null;
  }
  if (ctx === "widget" || mod || e.altKey) return null;
  if (ctx === "control" && (e.key === " " || e.key === "Enter")) return null;
  switch (e.key) {
    case "ArrowDown":
      return { do: e.shiftKey ? "extendNext" : "next" };
    case "ArrowUp":
      return { do: e.shiftKey ? "extendPrev" : "prev" };
    case "j":
      return { do: "next" };
    case "k":
      return { do: "prev" };
    case "J":
      return { do: "extendNext" };
    case "K":
      return { do: "extendPrev" };
    case " ":
      return { do: "play" };
    case "ArrowLeft":
      return { do: "back" };
    case "ArrowRight":
      return { do: "forward" };
    case "Enter":
      return e.shiftKey ? null : { do: "edit" };
    case "/":
      return { do: "search" };
    case "?":
      return { do: "keys" };
    case "s":
      return { do: "slow" };
    case "PageDown":
      return { do: "pageDown" };
    case "PageUp":
      return { do: "pageUp" };
    case "Home":
      return { do: "first" };
    case "End":
      return { do: "last" };
    case "Escape":
      return { do: "escape" };
    default:
      return null;
  }
}

/** Where the focus is, for `command`. */
export function contextOf(target: EventTarget | null): Ctx {
  if (!(target instanceof Element)) return "table";
  if (target.closest("[data-editor]")) return "editor";
  if (target.closest("input, textarea, select, [contenteditable='true']")) return "field";
  if (target.closest("[role=slider], [role=checkbox], [role=radio], [role=switch]")) return "widget";
  if (target.closest("button, a")) return "control"; // a sort button in the table's header too
  return "table";
}
