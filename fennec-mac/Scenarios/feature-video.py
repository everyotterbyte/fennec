#!/usr/bin/env python3
"""Cuts a voice-test run's video into the README's. Usage: python3 Scenarios/feature-video.py <voice-test run> <out.mp4>"""
import json, subprocess, sys

# Each stretch runs from one step to the next at its speed; it ends on Results, before the smaller Your model window.
MARKS = ["voice-test-introduction", "phrase-2-ready", "enough", "results"]
SPEEDS = [1, 6, 1]
HOLD = 3  # seconds the last frame stays

run, out = sys.argv[1:]
offsets = {step["name"]: step["offset"] for step in json.load(open(f"{run}/steps.json"))["steps"]}
parts = [f"[0:v]trim=start={offsets[a]}:end={offsets[b]},setpts=(PTS-STARTPTS)/{speed}[v{n}]"
         for n, (a, b, speed) in enumerate(zip(MARKS, MARKS[1:], SPEEDS))]
labels = "".join(f"[v{n}]" for n in range(len(SPEEDS)))
graph = ";".join(parts) + f";{labels}concat=n={len(SPEEDS)}:v=1:a=0,fps=30,tpad=stop_mode=clone:stop_duration={HOLD}[out]"
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{run}/video.mp4", "-filter_complex", graph, "-map", "[out]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], check=True)
