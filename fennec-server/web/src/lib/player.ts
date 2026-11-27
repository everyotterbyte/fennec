// The take's player: one audio element, fed a short-lived link from the file store only when the user
// plays (text arrives before audio), with seeking and slow playback (0.75×, REVIEW.md 10).
import { useAction } from "convex/react";
import { useCallback, useEffect, useRef, useState } from "react";
import { api } from "../../../convex/_generated/api";
import { problem } from "./errors";

const LINK_MS = 4 * 60_000; // links last 5 minutes; ask again a minute early

export type Player = {
  takeId: string | null;
  playing: boolean;
  position: number;
  toggle: (takeId: string) => Promise<void>;
  seek: (delta: number) => void;
  seekTo: (takeId: string, seconds: number, play?: boolean) => Promise<void>;
  stop: () => void;
};

export function usePlayer(token: string, slow: boolean, onProblem: (message: string) => void): Player {
  const audioUrl = useAction(api.web.audioUrl);
  const el = useRef<HTMLAudioElement | null>(null);
  const links = useRef(new Map<string, { url: string; at: number }>());
  const [state, setState] = useState<{ takeId: string | null; playing: boolean; position: number }>({ takeId: null, playing: false, position: 0 });
  const loaded = useRef<string | null>(null);

  if (el.current === null && typeof Audio !== "undefined") {
    const a = new Audio();
    a.preload = "auto";
    el.current = a;
  }
  useEffect(() => {
    const a = el.current;
    if (!a) return;
    const sync = () => setState((s) => ({ ...s, playing: !a.paused && !a.ended, position: a.currentTime }));
    const events = ["play", "pause", "ended", "timeupdate", "seeked"] as const;
    for (const e of events) a.addEventListener(e, sync);
    return () => {
      for (const e of events) a.removeEventListener(e, sync);
      a.pause();
    };
  }, []);
  useEffect(() => {
    if (el.current) el.current.playbackRate = slow ? 0.75 : 1;
  }, [slow]);

  const load = useCallback(
    async (takeId: string) => {
      const a = el.current;
      if (!a) return false;
      if (loaded.current === takeId) return true;
      const cached = links.current.get(takeId);
      let url = cached && Date.now() - cached.at < LINK_MS ? cached.url : null;
      if (!url) {
        try {
          url = await audioUrl({ token, takeId });
        } catch (e) {
          onProblem(problem(e).message);
          return false;
        }
        links.current.set(takeId, { url, at: Date.now() });
      }
      a.src = url;
      loaded.current = takeId;
      setState({ takeId, playing: false, position: 0 });
      return true;
    },
    [audioUrl, token, onProblem],
  );

  const play = async (a: HTMLAudioElement) => {
    a.playbackRate = slow ? 0.75 : 1;
    try {
      await a.play();
    } catch {
      onProblem("The recording couldn’t be played. Try again.");
      links.current.clear();
      loaded.current = null;
    }
  };

  const toggle = async (takeId: string) => {
    const a = el.current;
    if (!a) return;
    if (loaded.current === takeId && !a.paused) {
      a.pause();
      return;
    }
    if (await load(takeId)) await play(a);
  };

  const seekTo = async (takeId: string, seconds: number, andPlay = false) => {
    const a = el.current;
    if (!a || !(await load(takeId))) return;
    a.currentTime = Math.max(0, seconds);
    setState((s) => ({ ...s, position: a.currentTime }));
    if (andPlay) await play(a);
  };

  const seek = (delta: number) => {
    const a = el.current;
    if (!a || loaded.current === null) return;
    a.currentTime = Math.max(0, Math.min(a.duration || Infinity, a.currentTime + delta));
  };

  const stop = useCallback(() => {
    const a = el.current;
    if (!a) return;
    a.pause();
    a.removeAttribute("src");
    a.load();
    loaded.current = null;
    setState({ takeId: null, playing: false, position: 0 });
  }, []);

  return { ...state, toggle, seek, seekTo, stop };
}
