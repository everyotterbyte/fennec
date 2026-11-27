// Session (session.html, REVIEW.md 18, 19): when the session is deleted, what Fennec has not collected
// yet and what it has, Finish (which asks, names what is lost and focuses Cancel), Reopen, Delete now.
import { useMutation, useQuery } from "convex/react";
import { AlertDialog } from "radix-ui";
import { useState } from "react";
import { api } from "../../../convex/_generated/api";
import type { Go, Session } from "../App";
import { Ask, Btn, Checkbox, Glyph, Info, KeyCap } from "../components/ui";
import { problem } from "../lib/errors";
import { bytes, count, dateLong, dateMedium, dateShort } from "../lib/format";

const plural = (n: number, one: string, many: string) =>
  `${count(n)} ${n === 1 ? one : many}`;

export function SessionPage({
  token,
  session,
  go,
}: {
  token: string;
  session: Session;
  go: Go;
}) {
  const c = useQuery(api.web.collect, { token });
  const finish = useMutation(api.web.finish);
  const reopen = useMutation(api.web.reopen);
  const deleteNow = useMutation(api.web.deleteNow);
  const [asking, setAsking] = useState<"finish" | "delete" | null>(null);
  const [keep, setKeep] = useState<Set<string> | null>(null);
  const [error, setError] = useState<string | null>(null);
  if (!c) return <div className="narrow" />;
  const finished = session.state === "finished";
  const waiting = c.models.filter((m) => !m.inFennec);
  const inFennec = c.models.filter((m) => m.inFennec);
  const kept = keep ?? new Set(waiting.map((m) => m.id));
  const run = (p: Promise<unknown>) =>
    p
      .then(() => setError(null))
      .catch((e: unknown) => setError(problem(e).message));

  const notYet = (
    <div className="list" aria-label="Not in Fennec yet">
      {c.changes.takes > 0 && (
        <div className="li">
          <Glyph name="circle" tone="sec" />
          <span className="what">
            <b className="num">{count(c.changes.takes)}</b>{" "}
            {c.changes.takes === 1 ? "change made here" : "changes made here"}
          </span>
          <span className="meta num">
            text {count(c.changes.text)} · left out {count(c.changes.leftOut)} ·
            approved {count(c.changes.approved)}
          </span>
        </div>
      )}
      {waiting.map((m) => (
        <div className="li" key={m.id}>
          <Glyph name="circle" tone="sec" />
          <span className="what">
            {m.label} · {dateShort(m.createdAt)}
          </span>
          <span className="meta num">{bytes(m.bytes)}</span>
        </div>
      ))}
    </div>
  );
  const nothingWaiting = c.changes.takes === 0 && waiting.length === 0;

  return (
    <div className="narrow">
      <div className="pagehead">
        <h1>Session</h1>
        <div className="aside">
          {finished && session.finishedAt !== null
            ? `Finished ${dateMedium(session.finishedAt)}`
            : `Opened ${dateMedium(session.createdAt)} · ${plural(session.counts.all, "take", "takes")}`}
        </div>
      </div>
      {finished ? (
        <div className="card deadline-card">
          <Glyph name="circle" tone="sec" />
          <span className="big">Waiting for Fennec to collect</span>
          <Info label="What happens next">
            <p>
              Fennec collects what is listed below by itself while it runs. Once
              it has all of it, everything here is deleted. If it never does,
              the session is deleted on {dateLong(session.expiresAt)}.
            </p>
          </Info>
        </div>
      ) : (
        <div className="card deadline-card">
          <span>Kept until</span>
          <span className="big num">{dateLong(session.expiresAt)}</span>
          <Info label="When this session is deleted">
            <p>
              Your server deletes this session 3 days after the last change,
              collected or not. Anything you do here moves the date.
            </p>
          </Info>
        </div>
      )}

      {!nothingWaiting && (
        <>
          <h2 className="section-title">Not in Fennec yet</h2>
          {notYet}
        </>
      )}
      {(inFennec.length > 0 || c.changes.inFennec > 0) && (
        <>
          <h2 className="section-title">In Fennec</h2>
          <div className="list" aria-label="In Fennec">
            {inFennec.map((m) => (
              <div className="li" key={m.id}>
                <Glyph name="done" tone="success" />
                <span className="what">
                  {m.label} · {dateShort(m.createdAt)}
                </span>
                <span className="meta num">{bytes(m.bytes)}</span>
              </div>
            ))}
            {c.changes.inFennec > 0 && (
              <div className="li">
                <Glyph name="done" tone="success" />
                <span className="what">
                  <b className="num">{count(c.changes.inFennec)}</b>{" "}
                  {c.changes.inFennec === 1
                    ? "earlier change"
                    : "earlier changes"}
                </span>
              </div>
            )}
          </div>
        </>
      )}

      <div className="actions">
        <Btn kind="danger" onClick={() => setAsking("delete")}>
          Delete now…
        </Btn>
        <span className="spacer" />
        {finished ? (
          <Btn kind="primary" onClick={() => void run(reopen({ token }))}>
            Reopen
          </Btn>
        ) : (
          <Btn
            kind="primary"
            id="finish"
            onClick={() => {
              setKeep(null);
              setAsking("finish");
            }}
          >
            Finish…
          </Btn>
        )}
      </div>
      <div className="alertline" role="alert">
        {error && (
          <>
            <Glyph name="warning" tone="warning" />
            {error}
          </>
        )}
      </div>

      {/* Finish asks, with no shortcut, and Cancel has the focus (REVIEW.md 18). */}
      <AlertDialog.Root
        open={asking === "finish"}
        onOpenChange={(o) => !o && setAsking(null)}
      >
        <AlertDialog.Portal>
          <AlertDialog.Overlay className="scrim" />
          <AlertDialog.Content
            className="dialog"
            onCloseAutoFocus={(e) => {
              e.preventDefault();
              document.getElementById("finish")?.focus();
            }}
          >
            <AlertDialog.Title asChild>
              <h2>Finish this session?</h2>
            </AlertDialog.Title>
            <AlertDialog.Description>
              Training stops. Once Fennec has what is ticked, everything here is
              deleted.
            </AlertDialog.Description>
            <div className="checklist">
              {c.changes.takes > 0 && (
                <div className="checkrow">
                  <Checkbox
                    checked
                    disabled
                    label="Changes, always collected"
                  />
                  <span>
                    <b className="num">{count(c.changes.takes)}</b>{" "}
                    {c.changes.takes === 1
                      ? "change made here"
                      : "changes made here"}
                  </span>
                </div>
              )}
              {waiting.map((m) => (
                <div className="checkrow" key={m.id}>
                  <Checkbox
                    checked={kept.has(m.id)}
                    labelledBy={`keep-${m.id}`}
                    onChange={(v) => {
                      const next = new Set(kept);
                      if (v) next.add(m.id);
                      else next.delete(m.id);
                      setKeep(next);
                    }}
                  />
                  <span id={`keep-${m.id}`}>
                    {m.label} · {dateShort(m.createdAt)}
                  </span>
                  <span className="meta">{bytes(m.bytes)}</span>
                </div>
              ))}
            </div>
            {waiting
              .filter((m) => !kept.has(m.id))
              .map((m) => (
                <p key={m.id} className="status" style={{ marginTop: 8 }}>
                  <Glyph name="warning" tone="warning" />
                  {m.label} will be deleted without going to Fennec.
                </p>
              ))}
            {c.runsGoing.map((r) => (
              <p key={r.id} className="status" style={{ marginTop: 8 }}>
                <Glyph name="warning" tone="warning" />
                Training {r.label} stops.
              </p>
            ))}
            <div className="foot">
              <AlertDialog.Cancel asChild>
                <button type="button" className="btn">
                  Cancel
                  <KeyCap k="Esc" />
                </button>
              </AlertDialog.Cancel>
              <AlertDialog.Action asChild>
                <button
                  type="button"
                  className="btn primary"
                  onClick={() =>
                    void run(
                      finish({
                        token,
                        dropModels: waiting
                          .filter((m) => !kept.has(m.id))
                          .map((m) => m.id),
                      }),
                    )
                  }
                >
                  Finish
                </button>
              </AlertDialog.Action>
            </div>
          </AlertDialog.Content>
        </AlertDialog.Portal>
      </AlertDialog.Root>

      <Ask
        open={asking === "delete"}
        onOpenChange={(o) => !o && setAsking(null)}
        title="Delete this session now?"
        safe="Cancel"
        safeKey="↩"
        act="Delete"
        onAct={() => void run(deleteNow({ token }).then(() => go("/session")))}
      >
        <p>
          {nothingWaiting
            ? "The recordings, text and changes are deleted, here and on Modal. This can’t be undone."
            : `Fennec hasn’t collected ${[c.changes.takes > 0 ? plural(c.changes.takes, "change", "changes") : "", waiting.length > 0 ? plural(waiting.length, "model", "models") : ""].filter(Boolean).join(" and ")} yet. They are deleted with the recordings, here and on Modal. This can’t be undone.`}
        </p>
      </Ask>
    </div>
  );
}
