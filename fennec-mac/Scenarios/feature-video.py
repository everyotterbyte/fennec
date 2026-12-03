#!/usr/bin/env python3
"""Cuts a scenario run's video into the README's. Usage: python3 Scenarios/feature-video.py <run folder> <out.mp4>"""
import json, subprocess, sys

# Stretches from one step to another, sped up, with their last frame held for some seconds. Each cut ends before the
# screen around Fennec's window can show: a smaller window, or the menu bar menu bringing another app forward.
CUTS = {
    # The voice test: the first phrase as it happens, the rest quickly while the ranking settles, then Results.
    "voice-test": [("voice-test-introduction", "phrase-2-ready", 1, 0), ("phrase-2-ready", "enough", 6, 0),
                   ("enough", "results", 1, 3)],
    # A dictation: Home's how it's made, the second dictation heard, transcribed and combined, what each model heard,
    # the marked word's readings held (not the one before it, which the resting pointer previews), the pick, and copied.
    "dictation": [("home", "home", 1, 3), ("dictation-2-listening", "dictation-2-review", 1.5, 1),
                  ("dictation-2-review", "dictation-2-what-each-model-heard", 1, 3),
                  ("dictation-2-marked-word", "dictation-2-marked-word", 1, 3),
                  ("dictation-2-marked-word", "dictation-2-corrected", 1, 1.5), ("dictation-2-corrected", "dictation-2-copied", 1, 3)],
}
# The share of the window kept (x, y, width, height), so the dictation panel's text reads at the README's size.
CROPS = {"dictation": (0.145, 0, 0.855, 0.82)}

run, out = sys.argv[1:]
steps = json.load(open(f"{run}/steps.json"))
offsets = {step["name"]: step["offset"] for step in steps["steps"]}
cuts = CUTS[steps["scenario"]]
parts = [f"[0:v]trim=start={offsets[a]}:end={max(offsets[b], offsets[a] + 0.05)},setpts=(PTS-STARTPTS)/{speed},fps=30,"
         f"tpad=stop_mode=clone:stop_duration={hold}[v{n}]" for n, (a, b, speed, hold) in enumerate(cuts)]
labels = "".join(f"[v{n}]" for n in range(len(cuts)))
x, y, w, h = CROPS.get(steps["scenario"], (0, 0, 1, 1))
graph = ";".join(parts) + f";{labels}concat=n={len(cuts)}:v=1:a=0,crop=trunc(iw*{w}/2)*2:trunc(ih*{h}/2)*2:iw*{x}:ih*{y}[out]"
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{run}/video.mp4", "-filter_complex", graph, "-map", "[out]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart", out], check=True)
