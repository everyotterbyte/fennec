// Train (train.html, REVIEW.md 14–17): what Go trains on, each base model with its estimate and the
// enforced cap, this month's spend, Go, then the runs with their progress, scores and cost.
import { useMutation, useQuery } from "convex/react";
import type { FunctionReturnType } from "convex/server";
import { useEffect, useRef, useState } from "react";
import { api } from "../../../convex/_generated/api";
import type { Go, Session } from "../App";
import { Ask, Bar, Btn, Checkbox, Glyph, Info } from "../components/ui";
import { problem } from "../lib/errors";
import { bytes, clock, count, dateMedium, dateShort, hours, money, percent } from "../lib/format";

type Overview = NonNullable<FunctionReturnType<typeof api.training.overview>>;
type Run = Overview["runs"][number];

const ACTIVE = ["waiting", "starting", "queued", "running", "packaging"];

function Ww({ value, best }: { value: number; best?: boolean }) {
  return (
    <span className={`ww${best ? " best" : ""}`}>
      <span className="fig">{percent(value)}</span>
      <span className="track" aria-hidden="true">
        <i style={{ width: `${Math.min(value / 0.3, 1) * 100}%` }} />
      </span>
    </span>
  );
}

function reason(r: Run): string {
  if (!r.error) return "";
  if (r.error.code === "time_limit") return `ran out of time (${hours(r.maxSeconds)})`;
  if (r.error.code === "too_few_takes") return "too few approved takes";
  if (r.error.code === "run_lost") return "the trainer lost it";
  if (r.error.code === "trainer_unreachable") return "Modal couldn’t be reached";
  if (r.error.code === "training_failed") return "training stopped with an error";
  if (r.error.code === "internal") return "the trainer failed";
  return r.error.message.replace(/\.$/, "");
}

/** Ticks every second while `on`, for the time each step and run has taken. */
function useNow(on: boolean) {
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    if (!on) return;
    const t = window.setInterval(() => setNow(Date.now()), 1000);
    return () => window.clearInterval(t);
  }, [on]);
  return now;
}

// What happens between Go and Done, in order: the server's own steps while it starts the run, then
// the trainer's phases (fennec-trainer's docs/fine-tuning.md, The run).
const STEPS = [
  ["sending", "Sending takes"],
  ["checking", "Checking takes"],
  ["queued", "Waiting for a GPU"],
  ["base", "Getting the base model"],
  ["preparing", "Preparing takes"],
  ["scoring", "Scoring the base model"],
  ["training", "Training"],
  ["packaging", "Packaging the model"],
] as const;

/** The step a going run is at. A trainer phase this page doesn't know (or none) is its state, Training. */
function stepOf(r: Run): number {
  const key =
    r.state === "starting"
      ? r.phase === "checking"
        ? "checking"
        : "sending"
      : r.state === "queued" || r.state === "packaging"
        ? r.state
        : r.phase === "base" || r.phase === "preparing" || r.phase === "scoring"
          ? r.phase
          : "training";
  return STEPS.findIndex(([k]) => k === key);
}

function Steps({ r, now }: { r: Run; now: number }) {
  const at = stepOf(r);
  const key = STEPS[at][0];
  // Within the trainer's phase: the base model's bytes while it downloads, or the takes done.
  const part =
    key === "preparing" && (r.part === "aligner" || r.part === "model") ? (
      <span className="secondary">{r.part === "aligner" ? "Loading the aligner" : "Loading the base model"}</span>
    ) : r.total <= 0 ? null : key === "base" ? (
      <Bar label="Downloaded" count={`${bytes(r.done)} of ${bytes(r.total)}`} of={r.total} done={r.done} />
    ) : key === "preparing" && (r.part === "reading" || r.part === "cutting") ? (
      <Bar label={r.part === "reading" ? "Reading takes" : "Cutting long takes"} count={`${count(r.done)} of ${count(r.total)}`} of={r.total} done={r.done} />
    ) : key === "preparing" || key === "scoring" || r.phase === "evaluating" ? (
      <Bar label="Takes" count={`${count(r.done)} of ${count(r.total)}`} of={r.total} done={r.done} />
    ) : null;
  const more =
    key === "sending" && r.sendOf > 0 ? (
      <Bar label="Sent" count={`${count(r.sent)} of ${count(r.sendOf)}`} of={r.sendOf} done={r.sent} />
    ) : key === "training" ? (
      <>
        {r.epochs > 0 && (
          <span className="secondary num">{r.phase === "evaluating" ? `Scoring epoch ${r.epoch}${r.split === "heldout" ? " · held-out takes" : ""}` : `Epoch ${r.epoch} of ${r.epochs}`}</span>
        )}
        {r.phase === "evaluating" && part
          ? part
          : r.steps > 0 && <Bar label="Step" count={`${count(r.step)} of ${count(r.steps)}${r.loss !== null ? ` · loss ${r.loss.toFixed(2)}` : ""}`} of={r.steps} done={r.step} />}
      </>
    ) : (
      part
    );
  return (
    <ol className="steps" aria-label="Steps">
      {STEPS.map(([key, word], i) => {
        const where = i < at ? "done" : i === at ? "now" : "next";
        return (
          <li key={key} className={where} aria-current={where === "now" ? "step" : undefined}>
            <Glyph name={where === "done" ? "check" : where === "now" ? "spinner" : "circle"} tone={where === "done" ? "success" : where === "now" ? "acc" : ""} spin={where === "now"} />
            <span>
              {word}
              {where !== "now" && <span className="sr">{where === "done" ? ", done" : ", to come"}</span>}
            </span>
            {where === "now" && r.phaseAt !== null && <span className="num secondary">{clock((now - r.phaseAt) / 1000)}</span>}
            {where === "now" && more && <div className="more">{more}</div>}
          </li>
        );
      })}
    </ol>
  );
}

function RunState({ r, now }: { r: Run; now: number }) {
  const s = (glyph: Parameters<typeof Glyph>[0]["name"], tone: Parameters<typeof Glyph>[0]["tone"], word: string, spin = false) => (
    <div className="status">
      <Glyph name={glyph} tone={tone} spin={spin} />
      <span>{word}</span>
    </div>
  );
  if (ACTIVE.includes(r.state) && r.cancelRequested) return s("spinner", "acc", "Stopping", true);
  switch (r.state) {
    case "waiting":
      return s("circle", "sec", "Waiting");
    case "starting":
    case "queued":
    case "running":
    case "packaging":
      return <Steps r={r} now={now} />;
    case "succeeded":
      return s("done", "success", `Done · ${hours(r.gpuSeconds)}`);
    case "no_improvement":
      return s("circle", "sec", "No better than the base model");
    case "cancelled":
      return s("leftout", "sec", "Cancelled");
    case "failed":
      return s("failed", "danger", `Failed · ${reason(r)}`);
  }
}

export function Train({ token, session, go }: { token: string; session: Session; go: Go }) {
  const o = useQuery(api.training.overview, { token });
  const goM = useMutation(api.training.go);
  const cancelM = useMutation(api.training.cancelRun);
  const [picked, setPicked] = useState<Set<string>>(() => new Set(["whisper-large-v3-turbo"]));
  const [error, setError] = useState<string | null>(null);
  const [cancel, setCancel] = useState<Run | null>(null);
  const [retry, setRetry] = useState<Run | null>(null);
  const goRef = useRef<() => void>(() => undefined);

  const active = o?.runs.some((r) => ACTIVE.includes(r.state)) ?? false;
  const now = useNow(active);
  const chosen = o?.bases.filter((b) => picked.has(b.base)) ?? [];
  const atMost = chosen.reduce((s, b) => s + b.atMostCents, 0);
  const about = chosen.reduce((s, b) => s + b.aboutCents, 0);
  const over = o ? o.month.spentCents + atMost > o.month.limitCents : false;
  const canGo = !!o && o.blocked === null && chosen.length > 0 && !over;

  const start = async (bases: string[]) => {
    setError(null);
    try {
      await goM({ token, bases });
      setPicked(new Set()); // a second Go is a new choice
    } catch (e) {
      setError(problem(e).message);
    }
  };
  goRef.current = () => {
    if (canGo) void start([...picked]);
  };
  useEffect(() => {
    const on = (e: KeyboardEvent) => {
      if ((e.metaKey || e.ctrlKey) && e.key === "Enter" && !e.repeat && !document.querySelector("[role=dialog], [role=alertdialog]")) {
        e.preventDefault();
        goRef.current();
      }
    };
    document.addEventListener("keydown", on);
    return () => document.removeEventListener("keydown", on);
  }, []);

  if (!o) return <div className="narrow wide" />;
  const heldout = o.fixed?.heldout ?? null;
  const showChoose = o.trainer && session.state === "open" && !active && o.languageSupported;
  const monthBar = <Bar label="This month" count={`${money(o.month.spentCents)} of ${money(o.month.limitCents)}`} of={o.month.limitCents} done={o.month.spentCents} />;
  const baseOf = (r: Run) => o.bases.find((b) => b.base === r.base);

  return (
    <div className="narrow wide">
      <div className="pagehead">
        <h1>Train</h1>
      </div>
      <div className="line">
        <span>
          <b className="num">{count(o.approved.takes)}</b> approved takes · <span className="num">{hours(o.approved.seconds)}</span>
        </span>
        <Info label="What Go trains on">
          <p>Go trains on approved takes only. Takes left out or still to review are not used.</p>
        </Info>
      </div>
      {o.fixed && (
        <div className="line">
          <Glyph name="lock" tone="sec" />
          <span>Takes fixed for this session{o.fixed.at !== null ? ` on ${dateMedium(o.fixed.at)}` : ""}</span>
          <Info label="What fixing the takes means">
            <p>Every model in this session is trained and scored on the same takes. Fixes you make now still go back to Fennec.</p>
          </Info>
        </div>
      )}
      {o.notArrived > 0 && (
        <div className="line">
          <Glyph name="spinner" tone="acc" spin />
          <span>
            Go waits for <span className="num">{count(o.notArrived)}</span> {o.notArrived === 1 ? "take" : "takes"} to arrive
          </span>
        </div>
      )}
      {!o.fixed && o.notLookedAt > 0 && session.state === "open" && (
        <div className="line">
          <Glyph name="eye" tone="sec" />
          <span>
            <span className="num">{count(o.notLookedAt)}</span> {o.notLookedAt === 1 ? "take" : "takes"} not looked at yet ·
          </span>
          <a
            className="link"
            href="/"
            onClick={(e) => {
              e.preventDefault();
              go("/");
            }}
          >
            Review
          </a>
        </div>
      )}
      {!o.languageSupported && (
        <div className="line">
          <Glyph name="globe" tone="sec" />
          <span>Training works on English sessions only for now.</span>
        </div>
      )}

      {!o.trainer && (
        <div className="card suggest connect">
          <div className="row">
            <h2>Training runs on your Modal account</h2>
            <Info label="About Modal">
              <p>The server trains on your own Modal account, with a token you add in Settings. Sending, review and collecting fixes work without it.</p>
            </Info>
          </div>
          <Btn kind="primary" onClick={() => go("/settings")}>
            Add a Modal token…
          </Btn>
        </div>
      )}

      {o.runs.length > 0 && (
        <>
          <h2 className="section-title">Runs</h2>
          <div className="card scroll-x">
            <table className="tbl" aria-label="Runs">
              <thead>
                <tr>
                  <th rowSpan={2} style={{ verticalAlign: "bottom" }}>
                    Model
                  </th>
                  <th rowSpan={2} style={{ verticalAlign: "bottom" }}>
                    State
                  </th>
                  <th colSpan={2} className="grp" scope="colgroup">
                    <span>
                      Words wrong{heldout !== null ? ` on ${count(heldout)} held-out takes` : ""}
                      <Info label="About held-out takes">
                        <p>Every model of this session is scored on the same takes, kept out of its training: the base model as it is, and yours.</p>
                      </Info>
                    </span>
                  </th>
                  <th rowSpan={2} className="r" style={{ verticalAlign: "bottom" }}>
                    Cost
                  </th>
                  <th rowSpan={2}>
                    <span className="sr">Actions</span>
                  </th>
                </tr>
                <tr>
                  <th className="r">Base model</th>
                  <th className="r">Yours</th>
                </tr>
              </thead>
              <tbody>
                {o.runs.map((r) => {
                  const going = ACTIVE.includes(r.state);
                  const base = baseOf(r);
                  return (
                    <tr key={r.id}>
                      <td>
                        <div className="name">{r.label}</div>
                        {going && r.state !== "waiting" && r.startedAt !== null && <div className="sub num">{hours((now - r.startedAt) / 1000)} so far</div>}
                        {(r.state === "succeeded" || r.state === "no_improvement") && r.longLeftOut > 0 && (
                          <div className="sub num">
                            {count(r.longLeftOut)} long {r.longLeftOut === 1 ? "take" : "takes"} left out
                            <Info label="About long takes left out">
                              <p>Takes over 30 seconds are cut at pauses for training, and these had no pause where the text could be cut safely.</p>
                            </Info>
                          </div>
                        )}
                        {r.model && (
                          <div className="sub">
                            Yours · {dateShort(r.endedAt ?? r.createdAt)}
                            {r.model.best && (
                              <span className="best">
                                <Glyph name="star" />
                                Best
                              </span>
                            )}
                          </div>
                        )}
                      </td>
                      <td>
                        <div className="runstate">
                          <RunState r={r} now={now} />
                        </div>
                      </td>
                      <td className="r">{r.model && <Ww value={r.model.heldoutWer.base} />}</td>
                      <td className="r">{r.model && <Ww value={r.model.heldoutWer.adapter} best={r.model.best} />}</td>
                      <td className="r">
                        {r.state === "waiting" || r.state === "starting" ? `at most ${money(base?.atMostCents ?? 0)}` : going ? `${money(r.costCents)} so far` : money(r.costCents)}
                      </td>
                      <td className="r">
                        {r.model ? (
                          r.model.inFennec ? (
                            <span className="status secondary" style={{ justifyContent: "flex-end" }}>
                              <Glyph name="done" tone="success" />
                              In Fennec
                            </span>
                          ) : (
                            <span className="secondary">Not in Fennec yet</span>
                          )
                        ) : going && !r.cancelRequested ? (
                          r.state === "waiting" ? (
                            <Btn compact onClick={() => void cancelM({ token, runId: r.id }).catch((e: unknown) => setError(problem(e).message))}>
                              Cancel
                            </Btn>
                          ) : (
                            <Btn compact onClick={() => setCancel(r)}>
                              Cancel…
                            </Btn>
                          )
                        ) : (r.state === "failed" || r.state === "cancelled") && !active && o.trainer && session.state === "open" ? (
                          <Btn compact onClick={() => setRetry(r)}>
                            Try again
                          </Btn>
                        ) : null}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        </>
      )}

      {showChoose && (
        <>
          <h2 className="section-title">Base models</h2>
          <div className="card scroll-x">
            <table className="tbl" aria-label="Base models">
              <thead>
                <tr>
                  <th style={{ width: 48 }}>
                    <span className="sr">Train</span>
                  </th>
                  <th>Base model</th>
                  <th>Training time</th>
                  <th className="r">Cost</th>
                </tr>
              </thead>
              <tbody>
                {o.bases.map((b) => {
                  const on = picked.has(b.base);
                  const flip = (v: boolean) => {
                    const next = new Set(picked);
                    if (v) next.add(b.base);
                    else next.delete(b.base);
                    setPicked(next);
                  };
                  return (
                    <tr key={b.base} className={on ? "chosen" : ""} onClick={(e) => (e.target as HTMLElement).closest("button") === null && flip(!on)}>
                      <td>
                        <span className="cbhit">
                          <Checkbox checked={on} onChange={flip} labelledBy={`base-${b.base}`} />
                        </span>
                      </td>
                      <td className="name" id={`base-${b.base}`}>
                        {b.label}
                      </td>
                      <td className="num">about {hours(b.aboutSeconds)}</td>
                      <td className="r">
                        about {money(b.aboutCents)} · at most {money(b.atMostCents)}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            <div className="gofoot">
              <div className="cost">
                <div className="big num">
                  At most {money(atMost)}
                  <Info label="How the cost is worked out">
                    <p>The most these runs can cost. It’s set aside from your monthly limit before they start, and what isn’t used is given back. Runs go one at a time.</p>
                  </Info>
                </div>
                <div className="meta num">about {money(about)}</div>
              </div>
              <div className="month">{monthBar}</div>
              <span className="spacer" />
              <Btn kind="primary" k="⌘↩" shortcut="Meta+Enter" disabled={!canGo} onClick={() => goRef.current()}>
                Go
              </Btn>
            </div>
            {over && (
              <div className="gofoot" role="alert" style={{ borderTop: 0, paddingTop: 0 }}>
                <span className="status">
                  <Glyph name="warning" tone="warning" />
                  This would pass your monthly limit of {money(o.month.limitCents)}.
                </span>
                <Btn compact onClick={() => go("/settings")}>
                  Change the limit…
                </Btn>
              </div>
            )}
            {o.blocked && o.blocked.code !== "not_arrived" && o.blocked.code !== "trainer_missing" && (
              <div className="gofoot" style={{ borderTop: 0, paddingTop: 0 }}>
                <span className="status">
                  <Glyph name="circle" tone="sec" />
                  {o.blocked.code === "no_takes" ? "Approve some takes first." : o.blocked.message}
                </span>
              </div>
            )}
          </div>
        </>
      )}
      <div className="alertline" role="alert">
        {error && (
          <>
            <Glyph name="warning" tone="warning" />
            {error}
          </>
        )}
      </div>

      <Ask
        open={cancel !== null}
        onOpenChange={(v) => !v && setCancel(null)}
        title={`Stop training ${cancel?.label ?? ""}?`}
        safe="Keep training"
        safeKey="↩"
        act="Stop training"
        onAct={() => cancel && void cancelM({ token, runId: cancel.id }).catch((e: unknown) => setError(problem(e).message))}
      >
        <p>The {money(cancel?.costCents ?? 0)} it has cost stays spent.</p>
      </Ask>
      <Ask
        open={retry !== null}
        onOpenChange={(v) => !v && setRetry(null)}
        title={`Train ${retry?.label ?? ""} again?`}
        safe="Cancel"
        safeKey="Esc"
        safePrimary={false}
        act="Go"
        actKind="primary"
        onAct={() => retry && void start([retry.base])}
      >
        {retry && (
          <>
            <p className="num">
              At most {money(baseOf(retry)?.atMostCents ?? 0)} · about {money(baseOf(retry)?.aboutCents ?? 0)}
            </p>
            <div style={{ marginTop: 16 }}>{monthBar}</div>
          </>
        )}
      </Ask>
    </div>
  );
}
