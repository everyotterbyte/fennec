// Pages without a session to work on: an expired or used link (REVIEW.md 20), no session yet, a
// session being deleted and deleted (session.html), What deleting means (R27), and an update the
// server needs before the page works again (spec: Updates).
import { useEffect, useState } from "react";
import { type Go, type Session, TopBar } from "../App";
import ruby from "../assets/ruby.svg";
import { Btn, Glyph } from "../components/ui";

export function Expired() {
  return (
    <>
      <TopBar current="" session={null} go={() => undefined} />
      <main className="gone" id="main">
        <img src={ruby} alt="" />
        <h1>Open this page from Fennec again</h1>
        <p>This link was used or is too old.</p>
      </main>
    </>
  );
}

export function UpdateNeeded({ current, newest }: { current: string; newest: string }) {
  const command = `curl -fLO https://github.com/everyotterbyte/fennec/releases/download/server-v${newest}/compose.yaml && docker compose up -d --wait`;
  const [copied, setCopied] = useState<string>("");
  useEffect(() => {
    document.title = "Update Fennec server · Fennec";
  }, []);
  return (
    <>
      <TopBar current="" session={null} go={() => undefined} settings={false} />
      <main className="gone" id="main">
        <img src={ruby} alt="" />
        <h1>Update Fennec server</h1>
        <p>
          This is {current}; {newest} is out. In the server’s folder, run:
        </p>
        <p className="secret">{command}</p>
        <p>
          <Btn
            onClick={() =>
              void navigator.clipboard.writeText(command).then(
                () => setCopied("Copied"),
                () => setCopied("Couldn’t copy; select the command instead"),
              )
            }
          >
            Copy
          </Btn>{" "}
          <span role="status">{copied}</span>
        </p>
      </main>
    </>
  );
}

export function NoSession({ go }: { go: Go }) {
  return (
    <div className="gone">
      <img src={ruby} alt="" />
      <h1>No session</h1>
      <p>To train, send your dictations from Fennec.</p>
      <p>
        <DeletingLink go={go} />
      </p>
    </div>
  );
}

function DeletingLink({ go }: { go: Go }) {
  return (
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
  );
}

function Step({ done, label, retrying }: { done: boolean; label: string; retrying?: boolean }) {
  return (
    <div className="checkrow">
      {done ? <Glyph name="done" tone="success" label="Deleted" /> : <Glyph name="spinner" tone="acc" spin label="Deleting" />}
      <span>
        {label}
        {!done && retrying ? " · trying again" : ""}
      </span>
    </div>
  );
}

export function Deleting({ session, go }: { session: Session; go: Go }) {
  const d = session.deleting;
  return (
    <div className="gone">
      <h1>Deleting this session</h1>
      <div className="checklist" role="status">
        <Step done={d?.audio ?? false} label="Recordings" retrying={d?.retrying} />
        <Step done={d?.records ?? false} label="Text, flags and changes" retrying={d?.retrying && d.audio && d.trainer} />
        <Step done={d?.trainer ?? false} label="Everything on Modal" retrying={d?.retrying && d.audio} />
      </div>
      <DeletingLink go={go} />
    </div>
  );
}

export function Deleted({ go }: { go: Go }) {
  return (
    <div className="gone">
      <img src={ruby} alt="" />
      <h1>Session deleted</h1>
      <div className="checklist">
        <Step done label="Recordings" />
        <Step done label="Text, flags and changes" />
        <Step done label="Everything on Modal" />
      </div>
      <p>To train again, send your dictations from Fennec.</p>
      <p>
        <DeletingLink go={go} />
      </p>
    </div>
  );
}

/** R27: what deletion means, provider by provider (docs/spec.md#deletion). */
export function WhatDeletingMeans() {
  return (
    <div className="narrow prose">
      <div className="pagehead">
        <h1>What deleting means</h1>
      </div>
      <p>
        A session is deleted when you click Delete now, once Fennec has collected what you kept after Finish, or 3 days after the last change. Access ends at once: no link, page or key reaches it
        again. Then:
      </p>
      <h2>This server</h2>
      <ul>
        <li>The recordings are deleted from the file store at once. Their bytes leave its disk within about 10 minutes; their names (IDs only) stay in its records for 24 hours.</li>
        <li>The text, flags and changes leave the database within about 10 minutes. Their bytes can stay in the database file’s free space until new writes reuse it.</li>
        <li>Spending stays, without any text, so the monthly limit stays right.</li>
      </ul>
      <h2>Modal</h2>
      <ul>
        <li>The session’s volume on your Modal account, with its recordings, adapters and checkpoints, is deleted, and the server waits until Modal no longer finds it.</li>
        <li>Modal says deleted data may stay in its storage for up to four days. It keeps no request bodies.</li>
        <li>Models you downloaded stay in Fennec. Nothing else of the session can be downloaded or trained further.</li>
      </ul>
    </div>
  );
}
