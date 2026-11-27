// Review (review.html with REVIEW.md 1–13), the heart of the page: the Left to look at pile, a dense
// table that pages from the server and renders only the rows in view, the take beside it, and every
// action from the keyboard (lib/keys.ts).
import { useVirtualizer } from "@tanstack/react-virtual";
import { useAction, useMutation, usePaginatedQuery, useQuery } from "convex/react";
import { Popover } from "radix-ui";
import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { api } from "../../../convex/_generated/api";
import type { Prefs, Session } from "../App";
import { Bar, Btn, Glyph, Info, KeyCap, Modal } from "../components/ui";
import { problem } from "../lib/errors";
import { clock, count, dateMedium } from "../lib/format";
import { command, contextOf } from "../lib/keys";
import { usePlayer } from "../lib/player";
import { keepInPlace, nextToLookAt } from "../lib/rows";
import { type Draft, EndOfPile, Many, type Row, StateWord, Take, visible } from "./Take";

type Filter = "left" | "all" | "approved" | "left_out" | "to_review";
type Sort = "flags" | "state" | "length" | "date";
type Order = "asc" | "desc";
type Ranges = { from?: number; to?: number; minSeconds?: number; maxSeconds?: number };
type ViewState = { filter: Filter; sort: Sort; order: Order; secondLook: boolean; otherLanguage: boolean; ranges: Ranges };

const ROW = 32;
const HEAD = 36;
const defaultOrder = (sort: Sort): Order => (sort === "length" ? "asc" : "desc");

function useNarrow() {
  const q = "(max-width: 1099px)";
  const [narrow, setNarrow] = useState(() => matchMedia(q).matches);
  useEffect(() => {
    const m = matchMedia(q);
    const on = () => setNarrow(m.matches);
    m.addEventListener("change", on);
    return () => m.removeEventListener("change", on);
  }, []);
  return narrow;
}

function useDebounced<T>(value: T, ms: number): T {
  const [v, setV] = useState(value);
  useEffect(() => {
    const t = setTimeout(() => setV(value), ms);
    return () => clearTimeout(t);
  }, [value, ms]);
  return v;
}

type Last = { what: string; quote?: string };

// Texts typed and not saved, by take: kept while the tab is open, also across a visit to Train or
// Session, so a typed text is never lost without a word, and never saved without the user saying so.
// Leaving or reloading the page asks first.
const unsaved = new Map<string, Draft>();
addEventListener("beforeunload", (e) => {
  if (unsaved.size > 0) e.preventDefault();
});
const quote = (text: string) => (text.length > 40 ? `${text.slice(0, 40).trimEnd()}…` : text);

export function Review({ token, session, prefs }: { token: string; session: Session; prefs: Prefs }) {
  const saved = session.view;
  const [view, setView] = useState<ViewState>(() => ({
    filter: saved?.filter ?? "left",
    sort: saved?.sort ?? "flags",
    order: saved?.order ?? defaultOrder(saved?.sort ?? "flags"),
    secondLook: saved?.secondLook ?? false,
    otherLanguage: saved?.otherLanguage ?? false,
    ranges: {},
  }));
  const [search, setSearch] = useState(saved?.search ?? "");
  const needle = useDebounced(search.trim(), 250);
  const searching = needle !== "";
  const readOnly = session.state !== "open";

  const args = {
    token,
    filter: view.filter,
    sort: view.sort,
    order: view.order,
    ...(view.secondLook ? { secondLook: true } : {}),
    ...(view.otherLanguage ? { otherLanguage: true } : {}),
    ...view.ranges,
  };
  const paged = usePaginatedQuery(api.web.takes, searching ? "skip" : { ...args, sessionId: session.id }, { initialNumItems: 100 });
  // Search reads the session a page at a time on the server, then follows the rows it found.
  const searchA = useAction(api.web.search);
  const searchKey = JSON.stringify([args, needle]);
  const [hits, setHits] = useState<{ key: string; ids: string[]; more: boolean } | null>(null);
  useEffect(() => {
    if (!searching) return;
    let live = true;
    searchA({ ...args, text: needle })
      .then((r) => live && setHits({ key: searchKey, ids: r.ids, more: r.more }))
      .catch((e: unknown) => live && setError(problem(e).message));
    return () => {
      live = false;
    };
  }, [searchKey]); // the key covers the arguments
  const hitRows = useQuery(api.web.rows, searching && hits?.key === searchKey ? { token, ids: hits.ids } : "skip");
  const found = searching && hits?.key === searchKey && hitRows ? { rows: hitRows, more: hits.more } : undefined;
  const server: Row[] = useMemo(() => (searching ? (found?.rows ?? []) : paged.results), [searching, found, paged.results]);
  const loading = searching ? found === undefined : paged.status === "LoadingFirstPage";

  // Rows never move under the user: what was answered here stays until the view changes.
  const viewKey = JSON.stringify([args, needle]);
  const known = useRef(new Map<string, Row>());
  const kept = useRef(new Set<string>());
  const patched = useRef(new Map<string, Partial<Row>>());
  const shown = useRef<{ key: string; ids: string[] }>({ key: viewKey, ids: [] });
  if (shown.current.key !== viewKey) {
    shown.current = { key: viewKey, ids: [] };
    kept.current = new Set();
    patched.current = new Map();
  }
  const [bump, setBump] = useState(0); // a local answer changed `kept` or `patched`
  const rows = useMemo(() => {
    for (const r of server) known.current.set(r.id, r);
    const present = new Set<string>(server.map((r) => r.id));
    const ids = keepInPlace(shown.current.ids, [...present], kept.current);
    shown.current.ids = ids;
    return ids.flatMap((id) => {
      const r = known.current.get(id);
      if (!r) return [];
      return present.has(id) ? [r] : [{ ...r, ...patched.current.get(id) }];
    });
  }, [server, bump]);
  const index = useMemo(() => new Map<string, number>(rows.map((r, i) => [r.id, i])), [rows]);

  const [curId, setCurId] = useState<string | null>(saved?.takeId ?? null);
  const [sel, setSel] = useState<Set<string>>(new Set());
  const anchor = useRef<string | null>(null);
  const [end, setEnd] = useState(false);
  const [drafts, setDrafts] = useState(() => new Map(unsaved));
  const setDraft = useCallback((id: string, next: (d: Draft | undefined) => Draft | null) => {
    setDrafts((m) => {
      const d = next(m.get(id));
      const out = new Map(m);
      if (d) out.set(id, d);
      else out.delete(id);
      unsaved.clear();
      for (const [k, v] of out) unsaved.set(k, v);
      return out;
    });
  }, []);
  const [open, setOpen] = useState(false); // narrow windows: the take over the table
  const [keys, setKeys] = useState(false);
  const [last, setLast] = useState<Last | null>(null);
  const [error, setError] = useState<string | null>(null);
  const narrow = useNarrow();
  const wasOpen = useRef(open);
  useEffect(() => {
    if (wasOpen.current && !open) grid.current?.focus({ preventScroll: true });
    wasOpen.current = open;
  }, [open]);
  const curIndex = curId !== null ? (index.get(curId) ?? -1) : -1;
  const cur = curIndex >= 0 ? rows[curIndex] : null;

  // The first row when there is no current one (or it left the view).
  useEffect(() => {
    if (curIndex === -1 && rows.length > 0 && !loading) setCurId(rows[0].id);
  }, [curIndex, rows, loading]);

  const detailId = useDebounced(cur?.id ?? null, 60);
  const detail = useQuery(api.web.take, detailId !== null && detailId === cur?.id ? { token, takeId: detailId } : "skip");
  const latest = useRef(detail); // the take as the server has it now, for a save refused after an await
  latest.current = detail;

  const fail = useCallback((message: string) => setError(message), []);
  const player = usePlayer(token, prefs.slowPlayback, fail);
  const { stop } = player;
  useEffect(() => {
    if (player.takeId !== null && player.takeId !== cur?.id) stop();
  }, [cur?.id, player.takeId, stop]);

  const answerM = useMutation(api.web.answer);
  const saveM = useMutation(api.web.saveText);
  const undoM = useMutation(api.web.undo);
  const setViewM = useMutation(api.web.setView);
  const setPrefs = useMutation(api.settings.setPrefs);
  const reopen = useMutation(api.web.reopen);

  // Keep the place with the session, so the page reopens on it (README, Short sittings).
  const place = useDebounced(JSON.stringify({ takeId: cur?.id, sort: view.sort, order: view.order, filter: view.filter, secondLook: view.secondLook, otherLanguage: view.otherLanguage, search: needle }), 800);
  const placed = useRef(place);
  useEffect(() => {
    if (place === placed.current) return;
    placed.current = place;
    const v = JSON.parse(place) as { takeId?: string; sort: Sort; order: Order; filter: Filter; secondLook: boolean; otherLanguage: boolean; search: string };
    setViewM({ token, view: { ...v, search: v.search === "" ? undefined : v.search } }).catch(() => undefined);
  }, [place, setViewM, token]);

  const grid = useRef<HTMLDivElement>(null);
  const searchBox = useRef<HTMLInputElement>(null);
  const editor = useRef<HTMLTextAreaElement>(null);
  const markStep = useRef<((step: 1 | -1) => void) | null>(null);
  const focusGrid = () => grid.current?.focus({ preventScroll: true });
  // Answered from the text, the focus stays in the text, which then shows the next take; from the
  // table, it stays in the table.
  const typing = () => editor.current !== null && document.activeElement === editor.current;

  const canLoadMore = !searching && paged.status === "CanLoadMore";
  const virtual = useVirtualizer({
    count: rows.length + (canLoadMore || paged.status === "LoadingMore" ? 1 : 0),
    getScrollElement: () => grid.current,
    estimateSize: () => ROW,
    overscan: 12,
    scrollMargin: HEAD,
    scrollPaddingStart: HEAD,
  });
  const items = virtual.getVirtualItems();
  const lastItem = items.at(-1)?.index ?? 0;
  const { loadMore } = paged;
  useEffect(() => {
    if (canLoadMore && lastItem >= rows.length - 30) loadMore(200);
  }, [canLoadMore, lastItem, rows.length, loadMore]);
  useEffect(() => {
    if (curIndex >= 0) virtual.scrollToIndex(curIndex, { align: "auto" });
  }, [curIndex, virtual]);
  // End goes to the last take, loading the pages before it first.
  const [toEnd, setToEnd] = useState(false);
  useEffect(() => {
    if (!toEnd) return;
    if (paged.status === "CanLoadMore" && !searching) loadMore(1000);
    else if (paged.status === "Exhausted" || searching) {
      setToEnd(false);
      if (rows.length > 0) {
        setSel(new Set());
        setCurId(rows[rows.length - 1].id);
      }
    }
  }, [toEnd, paged.status, searching, loadMore, rows]);

  const move = (to: number, extend = false) => {
    if (rows.length === 0) return;
    const i = Math.max(0, Math.min(rows.length - 1, to));
    const id = rows[i].id;
    setEnd(false);
    if (extend && cur) {
      const from = anchor.current !== null ? (index.get(anchor.current) ?? curIndex) : curIndex;
      if (anchor.current === null) anchor.current = cur.id;
      const [a, b] = from < i ? [from, i] : [i, from];
      setSel(new Set(rows.slice(a, b + 1).map((r) => r.id)));
    } else {
      anchor.current = null;
      setSel(new Set());
    }
    setCurId(id);
    if (canLoadMore && i >= rows.length - 5) loadMore(200);
  };

  const changeView = (next: Partial<ViewState>) => {
    setView((v) => ({ ...v, ...next }));
    setSel(new Set());
    setEnd(false);
  };

  /**
   * A local answer: the rows stay in place and show it at once; the next take not looked at gets the focus.
   * Answers what puts the rows back as they were, for when the server refuses it.
   */
  const keep = (ids: string[], patch: (r: Row) => Partial<Row>) => {
    const was = { key: shown.current.key, rows: ids.map((id) => [id, kept.current.has(id), patched.current.get(id)] as const) };
    for (const id of ids) {
      kept.current.add(id);
      const r = known.current.get(id);
      if (r) patched.current.set(id, { ...patched.current.get(id), ...patch(r) });
    }
    setBump((b) => b + 1);
    return () => {
      if (shown.current.key !== was.key) return; // the view changed: nothing of it is shown any more
      for (const [id, wasKept, before] of was.rows) {
        if (!wasKept) kept.current.delete(id);
        if (before) patched.current.set(id, before);
        else patched.current.delete(id);
      }
      setBump((b) => b + 1);
    };
  };
  const moveOn = (ids: string[]) => {
    const done = new Set(ids);
    const from = Math.max(...ids.map((id) => index.get(id) ?? -1));
    const next = nextToLookAt(
      rows.map((r) => (done.has(r.id) ? { lookedAt: true } : r)),
      from,
    );
    anchor.current = null;
    setSel(new Set());
    if (next >= 0) setCurId(rows[next].id);
    else if (canLoadMore) {
      loadMore(200);
      if (from + 1 < rows.length) setCurId(rows[from + 1].id);
    } else {
      setEnd(true);
      focusGrid();
    }
  };

  const answer = async (kind: "approve" | "leave_out") => {
    if (readOnly) return setError("This session is finished. Reopen it to change takes.");
    const ids = sel.size > 1 ? rows.filter((r) => sel.has(r.id)).map((r) => r.id) : cur ? [cur.id] : [];
    if (ids.length === 0) return;
    const first = known.current.get(ids[0]);
    const was = { cur: curId, sel, anchor: anchor.current, end };
    const restore = keep(ids, () => (kind === "approve" ? { state: "approved", lookedAt: true, inPile: false } : { state: "left_out", lookedAt: true, inPile: false }));
    const fromText = typing();
    moveOn(ids);
    if (!fromText) focusGrid();
    setError(null);
    const word = kind === "approve" ? "Approved" : "Left out";
    setLast(ids.length > 1 ? { what: `${word} ${count(ids.length)} takes` } : { what: word, quote: first ? quote(first.text) : undefined });
    try {
      await answerM({ token, takeIds: ids, answer: kind });
    } catch (e) {
      // Refused: the rows, the focus and the choice go back as they were.
      restore();
      setCurId(was.cur);
      setSel(was.sel);
      anchor.current = was.anchor;
      setEnd(was.end);
      setError(problem(e).message);
      setLast(null);
    }
  };

  const undo = async () => {
    if (readOnly) return setError("This session is finished. Reopen it to change takes.");
    try {
      const ids = await undoM({ token });
      setError(null);
      if (ids === null) return setLast({ what: "Nothing to undo" });
      for (const id of ids) patched.current.delete(id);
      setBump((b) => b + 1);
      setEnd(false);
      setLast({ what: "Undone" });
      const back = ids.find((id) => index.has(id));
      if (back) {
        setSel(new Set());
        setCurId(back);
      }
      focusGrid();
    } catch (e) {
      setError(problem(e).message);
    }
  };

  // Takes whose save is on its way: the take's text is about to change, so what is typed meanwhile
  // stays a draft even when it reads as the text did, and is set against the saved text once it lands.
  const saving = useRef(new Set<string>());
  /** What the user typed in the current take's text: a draft, or none once it is the take's text again. */
  const onText = (text: string) => {
    if (!cur) return;
    const id = cur.id;
    const now = detail?.id === id ? detail.text : cur.text;
    kept.current.add(id); // the row being edited stays, even if a change elsewhere takes it out of the view
    setDraft(id, (d) => (text === now && !saving.current.has(id) ? null : { text, from: d?.from ?? now, newer: d?.newer }));
  };
  /** Esc in the text: back to the take's text, through the editing commands so ⌘Z brings the draft back. */
  const revert = () => {
    if (!cur || !drafts.has(cur.id)) return;
    const el = editor.current;
    if (el) {
      el.focus();
      el.select();
      // eslint-disable-next-line @typescript-eslint/no-deprecated
      if (document.execCommand("insertText", false, detail?.id === cur.id ? detail.text : cur.text)) return;
    }
    setDraft(cur.id, () => null);
  };
  /** Save, or Save and approve (also "It's right" with nothing typed, which only approves). */
  const save = async (approve: boolean) => {
    if (readOnly) return setError("This session is finished. Reopen it to change takes.");
    if (!cur) return;
    const id = cur.id;
    const draft = drafts.get(id);
    if (!draft) return approve ? void answer("approve") : undefined;
    const { text } = draft;
    // Once the newer text is shown above the draft (it follows the server), saving replaces what it shows.
    const shownNow = latest.current?.id === id ? latest.current.text : undefined;
    const from = draft.newer && shownNow !== undefined ? shownNow : draft.from;
    if (!visible(text)) return setError("The text is empty.");
    const fromText = typing();
    const restore = keep([id], (r) => ({ text, lookedAt: true, inPile: false, editedHere: r.editedHere || text !== r.text, ...(approve ? { state: "approved" as const } : {}) }));
    saving.current.add(id);
    try {
      await saveM({ token, takeId: id, text, from, approve });
      saving.current.delete(id);
      setError(null);
      setLast({ what: approve ? "Saved and approved" : "Saved", quote: quote(text) });
      // What was typed while the save went stays a draft, now on the saved text.
      setDraft(id, (d) => (!d || d.text === text ? null : { text: d.text, from: text }));
      if (approve) moveOn([id]);
      if (!fromText) focusGrid();
    } catch (e) {
      saving.current.delete(id);
      restore();
      const p = problem(e);
      const was = latest.current?.id === id ? latest.current.text : undefined;
      if (p.code !== "text_changed") setDraft(id, (d) => (d && d.text !== was ? d : null)); // typed back to the take's text meanwhile
      if (p.code === "text_changed") {
        // The text changed since typing began (Fennec kept its own, another tab saved): the draft stays,
        // with the newer text shown above it; saving again replaces that text.
        setDraft(id, (d) => (d ? { ...d, newer: true } : null));
        return setError("The text changed while you were editing. Save again to replace it with yours, or revert.");
      }
      setError(p.message);
    }
  };
  const copy = (n: number) => {
    const m = detail?.models[n - 1];
    const el = editor.current;
    if (!m || !el) return;
    el.focus();
    el.select();
    // Through the editing commands, so ⌘Z in the field takes it back; nothing newer keeps the field's undo.
    // eslint-disable-next-line @typescript-eslint/no-deprecated
    if (!document.execCommand("insertText", false, m.text)) onText(m.text);
  };

  // The keys (lib/keys.ts), on the whole page while it shows Review.
  const act = useRef<(e: KeyboardEvent) => void>(() => undefined);
  act.current = (e: KeyboardEvent) => {
    if (document.querySelector("[role=dialog]:not(.wordpop), [role=alertdialog]")) return; // a dialog handles its own keys
    // What the models heard for a word: its choices have the arrows, and its Esc closes it, nothing else.
    if (document.querySelector(".wordpop") && (e.key === "Escape" || (e.target instanceof Element && e.target.closest(".wordpop")))) return;
    const ctx = contextOf(e.target);
    const c = command(e, ctx);
    if (!c) {
      // ⌘ keys repeating: swallow them rather than let the browser act.
      if (e.repeat && (e.metaKey || e.ctrlKey) && ["Enter", "Backspace", "z", "Z"].includes(e.key) && ctx !== "field") e.preventDefault();
      return;
    }
    e.preventDefault();
    const page = Math.max(1, Math.floor(((grid.current?.clientHeight ?? 400) - HEAD) / ROW) - 1);
    switch (c.do) {
      case "next":
        return move(curIndex + 1);
      case "prev":
        return move(curIndex - 1);
      case "extendNext":
        return move(curIndex + 1, true);
      case "extendPrev":
        return move(curIndex - 1, true);
      case "pageDown":
        return move(curIndex + page);
      case "pageUp":
        return move(curIndex - page);
      case "first":
        return move(0);
      case "last":
        if (canLoadMore || loading) return setToEnd(true);
        return move(rows.length - 1);
      case "play":
        if (cur?.arrived) void player.toggle(cur.id);
        else if (cur) setError("This take’s recording isn’t here yet.");
        return;
      case "back":
        return player.seek(-2);
      case "forward":
        return player.seek(2);
      case "slow":
        void setPrefs({ token, slowPlayback: !prefs.slowPlayback });
        return;
      case "edit": {
        if (narrow && !open) return setOpen(true);
        if (readOnly) return setError("This session is finished. Reopen it to change takes.");
        const el = editor.current;
        el?.focus();
        el?.setSelectionRange(el.value.length, el.value.length);
        return;
      }
      case "approve":
        // On one take with a text typed, approving saves it too.
        return void (sel.size <= 1 && cur && drafts.has(cur.id) ? save(true) : answer("approve"));
      case "leaveOut":
        return void answer("leave_out");
      case "undo":
        return void undo();
      case "search":
        return searchBox.current?.focus();
      case "keys":
        return setKeys(true);
      case "escape":
        if (narrow && open) setOpen(false);
        else if (sel.size > 0) setSel(new Set());
        return;
      case "save":
        return void save(false);
      case "saveApprove":
        return void save(true);
      case "cancel":
        if (cur && drafts.has(cur.id)) return revert();
        if (narrow && open) return setOpen(false);
        return focusGrid();
      case "mark":
        return markStep.current?.(c.step);
      case "copy":
        return copy(c.model);
    }
  };
  useEffect(() => {
    const on = (e: KeyboardEvent) => act.current(e);
    document.addEventListener("keydown", on);
    return () => document.removeEventListener("keydown", on);
  }, []);

  const pick = (id: string, e: React.MouseEvent) => {
    const i = index.get(id) ?? 0;
    if (e.shiftKey && cur) {
      move(i, true);
    } else if (e.metaKey || e.ctrlKey) {
      const next = new Set(sel.size > 0 ? sel : cur ? [cur.id] : []);
      if (next.has(id)) next.delete(id);
      else next.add(id);
      setSel(next);
      setCurId(id);
    } else {
      move(i);
      if (narrow) setOpen(true);
    }
    focusGrid();
  };
  const playRow = (id: string) => {
    setCurId(id);
    focusGrid();
    void player.toggle(id);
  };

  // The rows' total for "Row 4 of 3,214", when it is known.
  const c = session.counts;
  const extra = rows.length - server.length; // rows kept in place that the filter no longer lists
  const ranged = Object.keys(view.ranges).length > 0;
  const plain = !view.secondLook && !view.otherLanguage && !ranged;
  const total = searching
    ? found && !found.more
      ? rows.length
      : null
    : !canLoadMore && paged.status !== "LoadingMore"
      ? rows.length
      : plain
        ? { left: c.left, all: c.all, approved: c.approved, left_out: c.leftOut, to_review: c.toReview }[view.filter] + extra
        : view.filter === "all" && !ranged && view.secondLook !== view.otherLanguage
          ? (view.secondLook ? c.secondLook : c.otherLanguage) + extra
          : null;

  const segs: [Filter, string, number][] = [
    ["left", "Left to look at", c.left],
    ["all", "All", c.all],
    ["approved", "Approved", c.approved],
    ["left_out", "Left out", c.leftOut],
  ];
  const sortHead = (sort: Sort, label: string, cls = "") => (
    <div role="columnheader" className={cls} aria-sort={view.sort === sort ? (view.order === "desc" ? "descending" : "ascending") : undefined}>
      <button type="button" onClick={() => changeView({ sort, order: view.sort === sort ? (view.order === "desc" ? "asc" : "desc") : defaultOrder(sort) })}>
        {label}
        {view.sort === sort && <Glyph name={view.order === "desc" ? "down" : "up"} />}
      </button>
    </div>
  );

  const showTake = sel.size > 1 ? (
    <Many n={sel.size} onAnswer={(a) => void answer(a)} readOnly={readOnly} />
  ) : end ? (
    <EndOfPile
      onUndo={() => void undo()}
      onAll={() => {
        changeView({ filter: "all" });
        focusGrid();
      }}
    />
  ) : cur ? (
    <Take
      row={cur}
      detail={detail && detail.id === cur.id ? detail : undefined}
      language={session.language}
      draft={drafts.get(cur.id)}
      readOnly={readOnly}
      player={player}
      narrow={narrow}
      onClose={() => setOpen(false)}
      onText={onText}
      onCopy={copy}
      onSave={(a) => void save(a)}
      onRevert={revert}
      onAnswer={(a) => void answer(a)}
      editorRef={editor}
      markStep={markStep}
      slow={prefs.slowPlayback}
      onSlow={() => void setPrefs({ token, slowPlayback: !prefs.slowPlayback })}
    />
  ) : (
    <section className="detail" aria-label="Take" />
  );

  return (
    <div className="review">
      {readOnly && (
        <div className="banner">
          <span className="status">
            <Glyph name="circle" tone="sec" />
            Finished: waiting for Fennec to collect
          </span>
          <Btn compact onClick={() => void reopen({ token }).catch((e: unknown) => setError(problem(e).message))}>
            Reopen
          </Btn>
        </div>
      )}
      {session.arriving.arrived < session.arriving.sent && (
        <div className="banner">
          <Glyph name="spinner" tone="acc" spin />
          <Bar label="Arriving from Fennec" count={`${count(session.arriving.arrived)} of ${count(session.arriving.sent)}`} of={session.arriving.sent} done={session.arriving.arrived} />
          <span className="meta status">
            <Glyph name="dashed" tone="sec" /> Not here yet
          </span>
          <Info label="About takes still arriving">
            <p>Fennec is still sending the recordings. Review works meanwhile; a take whose recording isn’t here yet shows a dashed circle and can’t be played.</p>
          </Info>
        </div>
      )}
      <div className="toolbar" role="toolbar" aria-label="Filter and search">
        <div className="search">
          <Glyph name="search" />
          <input
            ref={searchBox}
            className="field"
            type="search"
            placeholder="Search text"
            aria-label="Search text"
            aria-keyshortcuts="/"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Escape") {
                e.preventDefault();
                if (search !== "") setSearch("");
                else focusGrid();
              } else if (e.key === "Enter" || e.key === "ArrowDown") {
                e.preventDefault();
                focusGrid();
              }
            }}
          />
          {search === "" && <KeyCap k="/" small />}
        </div>
        <div className="seg" role="group" aria-label="Takes">
          {segs.map(([f, label, n]) => (
            <button key={f} type="button" aria-pressed={view.filter === f} onClick={() => changeView({ filter: f })}>
              {label} <span className="count">{count(n)}</span>
            </button>
          ))}
        </div>
        <div className="row" role="group" aria-label="Flags">
          <button type="button" className="toggle" aria-pressed={view.secondLook} onClick={() => changeView({ secondLook: !view.secondLook })}>
            <Glyph name={view.secondLook ? "check" : "eye"} />
            Second look <span className="count">{count(c.secondLook)}</span>
          </button>
          <button type="button" className="toggle" aria-pressed={view.otherLanguage} onClick={() => changeView({ otherLanguage: !view.otherLanguage })}>
            <Glyph name={view.otherLanguage ? "check" : "globe"} />
            Other language <span className="count">{count(c.otherLanguage)}</span>
          </button>
          <RangeFilter ranges={view.ranges} onChange={(ranges) => changeView({ ranges })} />
        </div>
        <div className="pile">
          <Bar label="Looked at" count={`${count(session.lookedAt.done)} of ${count(session.lookedAt.of)}`} of={session.lookedAt.of} done={session.lookedAt.done} />
        </div>
      </div>
      <div className={`split${narrow && open ? " open" : ""}`}>
        <div className="tablewrap">
          <div
            ref={grid}
            className="grid"
            role="grid"
            aria-label="Takes"
            aria-rowcount={total === null ? -1 : total + 1}
            aria-multiselectable="true"
            aria-activedescendant={cur ? `row-${cur.id}` : undefined}
            tabIndex={0}
          >
            <div role="rowgroup">
              <div className="tr th" role="row" aria-rowindex={1}>
                <div role="columnheader">
                  <span className="sr">Play</span>
                </div>
                {sortHead("state", "State")}
                {sortHead("flags", "Flags")}
                <div role="columnheader">
                  <span className="wide-only">Looked at</span>
                  <span className="sr"> </span>
                </div>
                <div role="columnheader">Text</div>
                {sortHead("length", "Length", "r")}
                {sortHead("date", "Date", "r c-date")}
              </div>
            </div>
            <div role="rowgroup" style={{ height: virtual.getTotalSize() - HEAD, position: "relative" }}>
              {items.map((vi) => {
                const r = rows[vi.index] as Row | undefined;
                const style = { position: "absolute", top: 0, left: 0, right: 0, transform: `translateY(${vi.start - HEAD}px)` } as const;
                if (!r)
                  return (
                    <div key="more" className="tr loading" style={style}>
                      Loading…
                    </div>
                  );
                return (
                  <TableRow key={r.id} row={r} index={vi.index} style={style} current={r.id === cur?.id} chosen={sel.size > 1 && sel.has(r.id)} unsaved={drafts.has(r.id)} playing={player.takeId === r.id && player.playing} onPick={pick} onPlay={playRow} />
                );
              })}
            </div>
            {!loading && rows.length === 0 && (
              <div className="empty">
                {view.filter === "left" && !searching && plain ? (
                  <>
                    <h2>Nothing left to look at</h2>
                    <Btn onClick={() => changeView({ filter: "all" })}>Show all</Btn>
                  </>
                ) : (
                  <h2>No takes</h2>
                )}
              </div>
            )}
          </div>
          <div className="gridfoot">
            <div className="last" role="status">
              {last && (
                <>
                  <span className="q">
                    {last.what}
                    {last.quote !== undefined && `: “${last.quote}”`}
                  </span>
                  {!readOnly && (
                    <Btn compact k="⌘Z" shortcut="Meta+Z" onClick={() => void undo()}>
                      Undo
                    </Btn>
                  )}
                </>
              )}
            </div>
            <div className="err" role="alert">
              {error && (
                <>
                  <Glyph name="warning" tone="warning" />
                  {error}
                </>
              )}
            </div>
            <span className="spacer" />
            <span className="num">
              {cur ? `Row ${count(curIndex + 1)}` : ""}
              {cur && total !== null ? ` of ${count(total)}` : ""}
              {!cur && total !== null ? `${count(total)} takes` : ""}
            </span>
            <Btn compact k="?" onClick={() => setKeys(true)}>
              Keys
            </Btn>
          </div>
        </div>
        {showTake}
      </div>
      <KeysDialog open={keys} onOpenChange={setKeys} />
      <span className="sr" aria-live="polite">
        {prefs.slowPlayback ? "Playback at 0.75 times" : ""}
      </span>
    </div>
  );
}

const TableRow = memo(function TableRow({
  row,
  index,
  style,
  current,
  chosen,
  unsaved,
  playing,
  onPick,
  onPlay,
}: {
  row: Row;
  index: number;
  style: React.CSSProperties;
  current: boolean;
  chosen: boolean;
  unsaved: boolean;
  playing: boolean;
  onPick: (id: string, e: React.MouseEvent) => void;
  onPlay: (id: string) => void;
}) {
  const flag = row.toCheck ? (
    <>
      <Glyph name="warning" tone="warning" />
      <span className="wide-only">To check · {row.toCheck === "rewrote" ? "Rewritten" : "Recovered"}</span>
    </>
  ) : row.secondLook ? (
    <>
      <Glyph name="eye" />
      <span className="wide-only">Second look</span>
    </>
  ) : row.otherLanguage ? (
    <>
      <Glyph name="globe" />
      <span className="wide-only">Other language</span>
    </>
  ) : null;
  const looked = row.lookedAt ? (
    <>
      <Glyph name="seen" tone="sec" />
      <span className="wide-only">Looked at</span>
    </>
  ) : row.reviewedBefore ? (
    <>
      <Glyph name="history" tone="sec" />
      <span className="wide-only">Earlier<span className="sr"> (reviewed before)</span></span>
    </>
  ) : null;
  return (
    <div
      id={`row-${row.id}`}
      role="row"
      aria-rowindex={index + 2}
      aria-selected={current || chosen}
      className={`tr${current ? " cur" : ""}${chosen ? " sel" : ""}${row.state === "left_out" ? " out" : ""}`}
      style={style}
      onClick={(e) => onPick(row.id, e)}
    >
      <div role="gridcell">
        {chosen ? (
          <span className="picked">
            <Glyph name="picked" label="Chosen" />
          </span>
        ) : row.arrived ? (
          <button
            type="button"
            className="play"
            tabIndex={-1}
            aria-label={playing ? "Pause" : "Play"}
            onClick={(e) => {
              e.stopPropagation();
              onPlay(row.id);
            }}
          >
            <Glyph name={playing ? "pause" : "play"} />
          </button>
        ) : (
          <span className="notyet">
            <Glyph name="dashed" tone="sec" label="Not here yet" />
          </span>
        )}
      </div>
      <div role="gridcell">
        <StateWord state={row.state} />
      </div>
      <div role="gridcell">{flag}</div>
      <div role="gridcell">{looked}</div>
      <div role="gridcell">
        {(row.editedHere || unsaved) && (
          <span className={`edited g${unsaved ? " unsaved" : ""}`} role="img" aria-label={unsaved ? "Not saved" : "Edited here"} title={unsaved ? "Not saved" : "Edited here"}>
            <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" strokeWidth="1.5" strokeLinejoin="round" aria-hidden="true">
              <path d="M10.6 2.6l2.8 2.8-7.6 7.6-3.4.6.6-3.4z" />
            </svg>
          </span>
        )}
        <span className="txt">{row.text}</span>
      </div>
      <div role="gridcell" className="r">
        {clock(row.durationSeconds)}
      </div>
      <div role="gridcell" className="r secondary c-date">
        {dateMedium(Date.parse(row.createdAt))}
      </div>
    </div>
  );
});

/** Filters by date and by length (REVIEW.md 9). */
function RangeFilter({ ranges, onChange }: { ranges: Ranges; onChange: (r: Ranges) => void }) {
  const on = Object.keys(ranges).length > 0;
  const day = (ms: number | undefined) => (ms === undefined ? "" : new Date(ms - new Date(ms).getTimezoneOffset() * 60_000).toISOString().slice(0, 10));
  const parse = (s: string, endOfDay: boolean) => {
    if (s === "") return undefined;
    const [y, m, d] = s.split("-").map(Number);
    return endOfDay ? new Date(y, m - 1, d, 23, 59, 59, 999).getTime() : new Date(y, m - 1, d).getTime();
  };
  const num = (s: string) => (s === "" || !Number.isFinite(Number(s)) ? undefined : Math.max(0, Number(s)));
  const set = (k: keyof Ranges, v: number | undefined) => {
    const next: Ranges = {};
    for (const key of ["from", "to", "minSeconds", "maxSeconds"] as const) {
      const x = key === k ? v : ranges[key];
      if (x !== undefined) next[key] = x;
    }
    onChange(next);
  };
  return (
    <Popover.Root>
      <Popover.Trigger className={`toggle${on ? " on" : ""}`} aria-label={on ? "Date and length, filtered" : "Date and length"}>
        <Glyph name={on ? "check" : "filter"} />
        Date and length
      </Popover.Trigger>
      <Popover.Portal>
        <Popover.Content className="popover ranges" sideOffset={6} collisionPadding={16} aria-label="Date and length">
          {/* One grid: the labels, then from, "to", until in equal columns, then the unit. */}
          <div className="rgrid">
            <label htmlFor="r-from">Date</label>
            <input id="r-from" className="field" type="date" aria-label="Date, from" value={day(ranges.from)} onChange={(e) => set("from", parse(e.target.value, false))} />
            <span aria-hidden="true">to</span>
            <input id="r-to" className="field" type="date" aria-label="Date, to" value={day(ranges.to)} onChange={(e) => set("to", parse(e.target.value, true))} />
            <span />
            <label htmlFor="r-min">Length</label>
            <input id="r-min" className="field num" type="number" min={0} step={1} aria-label="Length from, in seconds" value={ranges.minSeconds ?? ""} onChange={(e) => set("minSeconds", num(e.target.value))} />
            <span aria-hidden="true">to</span>
            <input id="r-max" className="field num" type="number" min={0} step={1} aria-label="Length to, in seconds" value={ranges.maxSeconds ?? ""} onChange={(e) => set("maxSeconds", num(e.target.value))} />
            <span aria-hidden="true">seconds</span>
          </div>
          <div className="row">
            <span className="spacer" />
            <Btn compact disabled={!on} onClick={() => onChange({})}>
              Clear
            </Btn>
          </div>
        </Popover.Content>
      </Popover.Portal>
    </Popover.Root>
  );
}

function KeysDialog({ open, onOpenChange }: { open: boolean; onOpenChange: (o: boolean) => void }) {
  const r = (k: React.ReactNode, what: string) => (
    <tr>
      <td>{k}</td>
      <td>{what}</td>
    </tr>
  );
  const kc = (k: string) => <KeyCap k={k} />;
  return (
    <Modal open={open} onOpenChange={onOpenChange} title="Keys" className="keys">
      <h3>Going through takes</h3>
      <table>
        <tbody>
          {r(<>{kc("↓")} {kc("↑")}</>, "Next and previous take")}
          {r(<>{kc("⇧↓")} {kc("⇧↑")}</>, "Add to the takes chosen")}
          {r(kc("Space"), "Play or pause")}
          {r(<>{kc("←")} {kc("→")}</>, "Back or forward 2 seconds")}
          {r(kc("S"), "Play at 0.75× or 1×")}
          {r(kc("↩"), "Go to the text")}
          {r(kc("⌘↩"), "Approve, then the next take")}
          {r(kc("⌘⌫"), "Leave out, then the next take")}
          {r(kc("⌘Z"), "Undo the last answer")}
          {r(kc("/"), "Search")}
          {r(<>{kc("Page Up")} {kc("Page Down")} {kc("Home")} {kc("End")}</>, "Jump")}
          {r(kc("Esc"), "Back to the list")}
        </tbody>
      </table>
      <h3>In the text</h3>
      <table>
        <tbody>
          {r(kc("⌥Space"), "Play or pause")}
          {r(<>{kc("⌥↓")} {kc("⌥↑")}</>, "Next or previous marked word, with what the models heard")}
          {r(<>{kc("⌥1")} … {kc("⌥4")}</>, "Start from what that model heard")}
          {r(kc("⌘S"), "Save")}
          {r(kc("⌘↩"), "Save and approve, then the next take")}
          {r(kc("⌘Z"), "Undo typing")}
          {r(kc("Esc"), "Undo all typing; again, back to the list")}
        </tbody>
      </table>
    </Modal>
  );
}
