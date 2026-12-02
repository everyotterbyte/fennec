#!/usr/bin/env python3
"""Cuts a voice-test run's video into the README's: stretches between steps, each at its own speed, ending on Results
with its frame held. Usage: python3 Scenarios/feature-video.py <voice-test run folder> <out.mp4>"""
import json, subprocess, sys

# From the introduction: the first phrase as it happens, the rest quickly while the ranking settles, then Results. It
# ends on Results' screenshot: the smaller Your model window that follows shows the screen around it.
CUTS = [("voice-test-introduction", 1), ("phrase-2-ready", 6), ("enough", 1)]
LAST = "results"
HOLD = 3  # seconds the last frame stays

run, out = sys.argv[1:]
offsets = {step["name"]: step["offset"] for step in json.load(open(f"{run}/steps.json"))["steps"]}
starts = [offsets[name] for name, _ in CUTS]
ends = starts[1:] + [offsets[LAST]]
parts = [f"[0:v]trim=start={start}:end={end},setpts=(PTS-STARTPTS)/{speed}[v{n}]"
         for n, ((_, speed), start, end) in enumerate(zip(CUTS, starts, ends))]
labels = "".join(f"[v{n}]" for n in range(len(CUTS)))
graph = ";".join(parts) + f";{labels}concat=n={len(CUTS)}:v=1:a=0,fps=30,tpad=stop_mode=clone:stop_duration={HOLD}[out]"
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{run}/video.mp4", "-filter_complex", graph, "-map", "[out]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "23", "-movflags", "+faststart", out], check=True)
