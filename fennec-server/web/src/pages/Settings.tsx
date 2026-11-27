// Settings (settings.html, REVIEW.md 21, 22): the Modal token and the trainer deployed with it, the
// monthly limit, reading (text size, slow playback), the key's ending with Replace, and deleting.
import { useAction, useMutation } from "convex/react";
import { type SyntheticEvent, useState } from "react";
import { api } from "../../../convex/_generated/api";
import type { Go, Prefs } from "../App";
import { Ask, Bar, Btn, Glyph, Info, Modal } from "../components/ui";
import { problem } from "../lib/errors";
import { money } from "../lib/format";

function TokenForm({ token, onDone }: { token: string; onDone?: () => void }) {
  const connect = useAction(api.settings.connectModal);
  const [id, setId] = useState("");
  const [secret, setSecret] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const submit = async (e: SyntheticEvent) => {
    e.preventDefault();
    setBusy(true);
    try {
      await connect({ token, tokenId: id, tokenSecret: secret });
      setId("");
      setSecret("");
      setError(null);
      onDone?.();
    } catch (err) {
      setError(problem(err).message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <form className="form" onSubmit={(e) => void submit(e)}>
      <div className="fr">
        <label className="k" htmlFor="tid">
          Token ID
        </label>
        <div className="v">
          <input id="tid" className="field mono" placeholder="ak-…" autoComplete="off" spellCheck={false} value={id} onChange={(e) => setId(e.target.value)} />
        </div>
      </div>
      <div className="fr">
        <label className="k" htmlFor="tsec">
          Token secret
        </label>
        <div className="v">
          <input id="tsec" className="field mono" type="password" placeholder="as-…" autoComplete="off" value={secret} onChange={(e) => setSecret(e.target.value)} />
          <Btn
            compact
            k="⌘V"
            onClick={() =>
              void navigator.clipboard
                .readText()
                .then((t) => setSecret(t.trim()))
                .catch(() => setError("The clipboard couldn’t be read. Paste into the field with ⌘V."))
            }
          >
            Paste
          </Btn>
        </div>
      </div>
      <div className="fr">
        <span className="k" />
        <div className="v">
          <span className="status" role="alert">
            {error && (
              <>
                <Glyph name="warning" tone="warning" />
                {error}
              </>
            )}
          </span>
          <span className="spacer" />
          <button type="submit" className="btn primary" disabled={busy || id.trim() === "" || secret.trim() === ""}>
            Connect
            <kbd className="kc" aria-hidden="true">
              ↩
            </kbd>
          </button>
        </div>
      </div>
    </form>
  );
}

export function Settings({ token, prefs, go, onNewKey }: { token: string; prefs: Prefs; go: Go; onNewKey: (key: string) => void }) {
  const removeModal = useMutation(api.settings.removeModal);
  const setLimit = useMutation(api.settings.setMonthlyLimit);
  const setPrefs = useMutation(api.settings.setPrefs);
  const replaceKey = useAction(api.settings.replaceKey);
  const [asking, setAsking] = useState<"remove" | "key" | "token" | null>(null);
  const [limit, setLimitText] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const m = prefs.modal;
  const run = (p: Promise<unknown>) => p.then(() => setError(null)).catch((e: unknown) => setError(problem(e).message));

  const saveLimit = () => {
    if (limit === null) return;
    const dollars = Number(limit.replace(/[$,\s]/g, ""));
    if (!Number.isFinite(dollars) || dollars < 0) return setError("The limit is an amount in dollars, from $0 to $10,000.");
    void run(setLimit({ token, cents: Math.round(dollars * 100) }).then(() => setLimitText(null)));
  };

  let modal;
  if (!m && prefs.trainerFromEnv) {
    modal = (
      <div className="form">
        <div className="fr">
          <span className="k">Modal</span>
          <div className="v status">
            <Glyph name="done" tone="success" />
            Connected · a trainer set in the server’s .env
          </div>
        </div>
      </div>
    );
  } else if (!m) {
    modal = <TokenForm token={token} />;
  } else {
    const state =
      m.state === "deployed" ? (
        <>
          <Glyph name="done" tone="success" />
          Connected · training code {m.trainerVersion?.split("+")[0] ?? ""} deployed
        </>
      ) : m.state === "deploying" ? (
        <>
          <Glyph name="spinner" tone="acc" spin />
          Deploying the training code…
        </>
      ) : m.state === "removing" ? (
        <>
          <Glyph name="spinner" tone="acc" spin />
          Removing…
        </>
      ) : m.state === "remove_failed" ? (
        <>
          <Glyph name="failed" tone="danger" />
          The training code couldn’t be removed{m.error ? `: ${m.error}` : "."}
        </>
      ) : (
        <>
          <Glyph name="failed" tone="danger" />
          The training code couldn’t be deployed{m.error ? `: ${m.error}` : "."}
        </>
      );
    const busy = m.state === "deploying" || m.state === "removing";
    modal = (
      <div className="form">
        <div className="fr">
          <span className="k">Modal</span>
          <div className="v">
            <div className="status" role="status">
              {state}
            </div>
          </div>
        </div>
        <div className="fr">
          <span className="k">Token</span>
          <div className="v">
            <span className="num mono">ak-…{m.tokenIdEnding}</span>
            <span className="spacer" />
            <Btn compact kind={m.state === "failed" ? "primary" : ""} disabled={busy} onClick={() => setAsking("token")}>
              Replace…
            </Btn>
            <Btn compact kind="danger" disabled={busy} onClick={() => setAsking("remove")}>
              Remove…
            </Btn>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className="narrow">
      <div className="pagehead">
        <h1>Settings</h1>
      </div>
      <section className="group" aria-labelledby="g-modal">
        <div className="gh">
          <h2 id="g-modal">Training on Modal</h2>
          <Info label="About Modal">
            <p>Training runs on your own Modal account. Make a token with “modal token new”, or copy the token_id and token_secret from ~/.modal.toml.</p>
            <p>The server deploys its training code there and keeps the token. The secret is never shown again.</p>
          </Info>
        </div>
        {modal}
        {prefs.trainer && !prefs.budgetNoticeDismissed && (
          <div className="card suggest suggest-card">
            <div style={{ flex: 1, minWidth: 220 }}>
              <div className="kicker">Worth doing next</div>
              <div className="row" style={{ marginTop: 4 }}>
                <h2>Set a budget in Modal too</h2>
                <Info label="Why a budget in Modal too">
                  <p>The monthly limit here holds only while this server works as it should. A budget in your Modal account holds even if the server is broken into.</p>
                </Info>
              </div>
            </div>
            <a className="btn primary" href="https://modal.com/settings" target="_blank" rel="noreferrer noopener">
              Open Modal…
            </a>
            <Btn onClick={() => void run(setPrefs({ token, budgetNoticeDismissed: true }))}>Not now</Btn>
          </div>
        )}
      </section>

      <section className="group" aria-labelledby="g-spend">
        <div className="gh">
          <h2 id="g-spend">Spending</h2>
        </div>
        <div className="form">
          <div className="fr">
            <label className="k" htmlFor="lim">
              Monthly limit
            </label>
            <div className="v">
              <span className="money">
                <span aria-hidden="true">$</span>
                <input
                  id="lim"
                  className="field num"
                  inputMode="decimal"
                  value={limit ?? String(prefs.monthlyLimitCents / 100)}
                  onChange={(e) => setLimitText(e.target.value)}
                  onBlur={saveLimit}
                  onKeyDown={(e) => e.key === "Enter" && saveLimit()}
                />
              </span>
              <Info label="How the limit works">
                <p>Go sets aside the most each run can cost against this limit before it starts, and gives back what isn’t used. A run that would pass it doesn’t start.</p>
              </Info>
            </div>
          </div>
          <div className="fr">
            <span className="k">This month</span>
            <div className="v">
              <div style={{ flex: 1 }}>
                <Bar label="Training" count={`${money(prefs.spentThisMonthCents)} of ${money(prefs.monthlyLimitCents)}`} of={prefs.monthlyLimitCents} done={prefs.spentThisMonthCents} />
              </div>
            </div>
          </div>
        </div>
      </section>

      <section className="group" aria-labelledby="g-read">
        <div className="gh">
          <h2 id="g-read">Reading</h2>
        </div>
        <div className="form">
          <div className="fr">
            <span className="k" id="ts">
              Text size
            </span>
            <div className="v">
              <div className="seg" role="radiogroup" aria-labelledby="ts">
                {(["s", "m", "l", "xl"] as const).map((s) => (
                  <button key={s} type="button" role="radio" aria-checked={prefs.textSize === s} onClick={() => void run(setPrefs({ token, textSize: s }))}>
                    {s.toUpperCase()}
                  </button>
                ))}
              </div>
              <span className="sample" aria-hidden="true">
                Book the physio
              </span>
            </div>
          </div>
          <div className="fr">
            <span className="k" id="pb">
              Playback
            </span>
            <div className="v">
              <div className="seg" role="radiogroup" aria-labelledby="pb">
                {([false, true] as const).map((slow) => (
                  <button key={String(slow)} type="button" role="radio" aria-checked={prefs.slowPlayback === slow} onClick={() => void run(setPrefs({ token, slowPlayback: slow }))}>
                    {slow ? "0.75×" : "1×"}
                  </button>
                ))}
              </div>
            </div>
          </div>
        </div>
      </section>

      <section className="group" aria-labelledby="g-key">
        <div className="gh">
          <h2 id="g-key">Fennec</h2>
        </div>
        <div className="form">
          <div className="fr">
            <span className="k">Key</span>
            <div className="v">
              <span className="num mono">{prefs.keyEnding ? `fk_…${prefs.keyEnding}` : "None yet"}</span>
              <span className="spacer" />
              <Btn compact onClick={() => setAsking("key")}>
                Replace…
              </Btn>
            </div>
          </div>
        </div>
      </section>

      <section className="group" aria-labelledby="g-del">
        <div className="gh">
          <h2 id="g-del">Deleting</h2>
        </div>
        <div className="form">
          <div className="fr">
            <span className="k">Sessions</span>
            <div className="v">
              After {prefs.expiryDays} days without activity
              <span className="spacer" />
              <a
                className="link"
                href="/deleting"
                onClick={(e) => {
                  e.preventDefault();
                  go("/deleting");
                }}
              >
                What deleting means
              </a>
            </div>
          </div>
        </div>
      </section>
      <div className="alertline" role="alert">
        {error && (
          <>
            <Glyph name="warning" tone="warning" />
            {error}
          </>
        )}
      </div>

      <Modal open={asking === "token"} onOpenChange={(o) => !o && setAsking(null)} title="Replace the Modal token">
        <div style={{ marginTop: 16 }}>
          <TokenForm token={token} onDone={() => setAsking(null)} />
        </div>
      </Modal>
      <Ask open={asking === "remove"} onOpenChange={(o) => !o && setAsking(null)} title="Remove the Modal token?" safe="Cancel" safeKey="↩" act="Remove" onAct={() => void run(removeModal({ token }))}>
        <p>The training code and what it holds are removed from your Modal account. Training needs a token again.</p>
      </Ask>
      <Ask
        open={asking === "key"}
        onOpenChange={(o) => !o && setAsking(null)}
        title="Replace the key?"
        safe="Cancel"
        safeKey="↩"
        act="Replace"
        onAct={() =>
          void replaceKey({ token })
            .then(onNewKey)
            .catch((e: unknown) => setError(problem(e).message))
        }
      >
        <p>The old key stops working, and so does every page opened with it, this one too. The new key is shown once; enter it in Fennec.</p>
      </Ask>
    </div>
  );
}
