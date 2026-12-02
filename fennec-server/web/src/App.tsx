// The page's frame: sign-in through the app's one-time link (R3), the top bar every page shares, and
// routing between Review, Train, Session and Settings (planning/server/wireframes/).
import { useAction, useQuery } from "convex/react";
import type { FunctionReturnType } from "convex/server";
import { Component, type ReactNode, useEffect, useRef, useState } from "react";
import { api } from "../../convex/_generated/api";
import ruby from "./assets/ruby.svg";
import { Btn, Info, Modal } from "./components/ui";
import { dateLong } from "./lib/format";
import { signedOut } from "./lib/errors";
import { Deleted, Deleting, Expired, NoSession, UpdateNeeded, WhatDeletingMeans } from "./pages/Gone";
import { Review } from "./pages/Review";
import { SessionPage } from "./pages/Session";
import { Settings } from "./pages/Settings";
import { Train } from "./pages/Train";

export type Session = NonNullable<FunctionReturnType<typeof api.web.session>>;
export type Prefs = FunctionReturnType<typeof api.settings.get>;
export type Go = (path: string) => void;

const STORAGE = "fennec-sign-in";

const read = () => {
  try {
    return sessionStorage.getItem(STORAGE);
  } catch {
    return null;
  }
};
const write = (token: string | null) => {
  try {
    if (token) sessionStorage.setItem(STORAGE, token);
    else sessionStorage.removeItem(STORAGE);
  } catch {
    /* a private window: the sign-in lasts while the page is open */
  }
};

/** Trades the link in the URL's fragment for a sign-in, once; the link leaves the address bar at once. */
function useSignIn(): { token: string | null; state: "pending" | "ready" | "expired" } {
  const signIn = useAction(api.auth.signIn);
  const link = useRef(new URLSearchParams(location.hash.slice(1)).get("link"));
  const [token, setToken] = useState<string | null>(() => (link.current ? null : read()));
  const [state, setState] = useState<"pending" | "ready" | "expired">(link.current ? "pending" : token ? "ready" : "expired");
  useEffect(() => {
    const l = link.current;
    if (!l) return;
    link.current = null;
    history.replaceState(null, "", location.pathname); // the link is spent; keep it out of history
    signIn({ link: l })
      .then((t) => {
        write(t);
        setToken(t);
        setState("ready");
      })
      .catch(() => {
        write(null);
        setState("expired");
      });
  }, [signIn]);
  return { token, state };
}

function usePath(): [string, Go] {
  const [path, setPath] = useState(location.pathname);
  useEffect(() => {
    const back = () => setPath(location.pathname);
    window.addEventListener("popstate", back);
    return () => window.removeEventListener("popstate", back);
  }, []);
  const go = (p: string) => {
    if (p !== location.pathname) history.pushState(null, "", p);
    setPath(p);
    window.scrollTo(0, 0);
  };
  return [path, go];
}

/** Ends the page on a spent sign-in (open it from Fennec again); any other failure offers a reload. */
class Boundary extends Component<{ children: ReactNode; fallback: (expired: boolean) => ReactNode }, { error: unknown }> {
  state = { error: null as unknown };
  static getDerivedStateFromError(error: unknown) {
    return { error };
  }
  render() {
    if (this.state.error === null) return this.props.children;
    const expired = signedOut(this.state.error);
    if (expired) write(null);
    return this.props.fallback(expired);
  }
}

export function App() {
  const { token, state } = useSignIn();
  const [newKey, setNewKey] = useState<string | null>(null);
  const key = (
    <Modal open={newKey !== null} onOpenChange={(o) => !o && setNewKey(null)} title="Your new key">
      <p style={{ margin: "12px 0" }}>Enter it in Fennec’s Train your own model. It is shown only once.</p>
      <p className="secret" data-secret>
        {newKey}
      </p>
      <div className="dialog-foot foot">
        <Btn onClick={() => void navigator.clipboard.writeText(newKey ?? "")}>Copy</Btn>
        <Btn kind="primary" onClick={() => setNewKey(null)}>
          Done
        </Btn>
      </div>
    </Modal>
  );
  if (state === "pending") return null;
  if (state === "expired" || !token) return <Expired />;
  return (
    <>
      <Boundary fallback={(expired) => (expired ? <Expired /> : <Failed />)}>
        <Signed token={token} onNewKey={setNewKey} />
      </Boundary>
      {key}
    </>
  );
}

function Failed() {
  return (
    <>
      <TopBar current="" session={null} />
      <main className="gone" id="main">
        <h1>The page stopped</h1>
        <p>Your work is saved on the server.</p>
        <p>
          <Btn kind="primary" onClick={() => location.reload()}>
            Reload
          </Btn>
        </p>
      </main>
    </>
  );
}

const TITLES: Record<string, string> = { "/": "Review", "/train": "Train", "/session": "Session", "/settings": "Settings", "/deleting": "What deleting means" };

function Signed({ token, onNewKey }: { token: string; onNewKey: (key: string) => void }) {
  const session = useQuery(api.web.session, { token });
  const prefs = useQuery(api.settings.get, { token });
  // A server 0.1 or more behind the newest release stops here until it is updated. Decided when the
  // page opens, so a check that ends while someone is editing never takes the editor away.
  const [blocked, setBlocked] = useState<FunctionReturnType<typeof api.updates.status> | undefined>(undefined);
  const update = useQuery(api.updates.status, blocked === undefined ? { token } : "skip");
  useEffect(() => {
    if (blocked === undefined && update !== undefined) setBlocked(update);
  }, [blocked, update]);
  const [path, go] = usePath();
  // The session this page worked on; once it is gone, an older one still being deleted is not it.
  const watched = useRef<string | null>(null);
  if (session && (session.state !== "deleting" || watched.current === null)) watched.current = session.id;
  const page = TITLES[path] ? path : "/";
  useEffect(() => {
    document.title = `${blocked ? "Update Fennec server" : TITLES[page]} · Fennec`;
  }, [page, blocked]);
  useEffect(() => {
    if (prefs) document.documentElement.dataset.textSize = prefs.textSize;
  }, [prefs]);
  if (blocked) return <UpdateNeeded {...blocked} />;
  if (session === undefined || prefs === undefined || blocked === undefined) return <TopBar current="" session={null} go={go} />;
  const live = session && session.state !== "deleting" ? session : null;
  const gone = session === null || (session.state === "deleting" && watched.current !== null && session.id !== watched.current);
  let body: ReactNode;
  if (page === "/settings") body = <Settings token={token} prefs={prefs} go={go} onNewKey={onNewKey} />;
  else if (page === "/deleting") body = <WhatDeletingMeans />;
  else if (gone) body = watched.current ? <Deleted go={go} /> : <NoSession go={go} />;
  else if (session.state === "deleting") body = <Deleting session={session} go={go} />;
  else if (page === "/train") body = <Train token={token} session={session} go={go} />;
  else if (page === "/session") body = <SessionPage token={token} session={session} go={go} />;
  else body = <Review token={token} session={session} prefs={prefs} />;
  return (
    <>
      <a className="skip" href="#main">
        Skip to the page
      </a>
      <TopBar current={page} session={live} go={go} />
      <main id="main" className={page === "/" && live ? "main-review" : ""} tabIndex={-1}>
        {body}
      </main>
    </>
  );
}

/** The top bar; without `go` (a page that can't move on), it has no Settings tab. */
export function TopBar({ current, session, go }: { current: string; session: Session | null; go?: Go }) {
  const tab = (path: string, label: string, count?: number) => (
    <a
      href={path}
      aria-current={current === path ? "page" : undefined}
      onClick={(e) => {
        if (e.metaKey || e.ctrlKey || e.shiftKey) return;
        e.preventDefault();
        go?.(path);
      }}
    >
      {label}
      {count !== undefined && (
        <span className="count num">
          {count.toLocaleString("en-US")}
          <span className="sr"> left to look at</span>
        </span>
      )}
    </a>
  );
  return (
    <header className="top">
      <div className="brand">
        <img src={ruby} alt="" />
        Fennec
      </div>
      {session && (
        <nav className="tabs" aria-label="Session">
          {tab("/", "Review", session.counts.left)}
          {tab("/train", "Train")}
          {tab("/session", "Session")}
        </nav>
      )}
      <div className="spacer" />
      {session && (
        <div className="deadline">
          Kept until <b className="num">{dateLong(session.expiresAt)}</b>
          <Info label="When this session is deleted">
            <p>Your server deletes this session 3 days after the last change, collected or not. Anything you do here moves the date.</p>
          </Info>
        </div>
      )}
      {go && (
        <nav className="tabs" aria-label="Server">
          {tab("/settings", "Settings")}
        </nav>
      )}
    </header>
  );
}

