#!/usr/bin/env python3
"""Cuts a scenario run's video into a short feature video: stretches between steps, each at its own speed, the last
frame held. Usage: python3 Scenarios/feature-video.py <run folder> <out.mp4>"""
import json, subprocess, sys

# Each stretch runs from one step to the next stretch's start, sped up by its factor; the last ends just after the step
# named last. The video is cropped to the largest window, so a smaller one, or the app quitting, shows the screen behind.
CUTS = {
    # The voice test, from its introduction: the first phrase as it happens, the rest quickly while the ranking
    # settles, then Results and the four models chosen.
    "voice-test": ([("voice-test-introduction", 1), ("phrase-2-ready", 6), ("enough", 1)], "results"),
}
HOLD = 3  # seconds the last frame stays

run, out = sys.argv[1:]
steps = json.load(open(f"{run}/steps.json"))
offsets = {step["name"]: step["offset"] for step in steps["steps"]}
cuts, last = CUTS[steps["scenario"]]
starts = [max(offsets[name] - 0.5, 0) for name, _ in cuts]
ends = starts[1:] + [offsets[last] + 1]
parts = []
for n, ((_, speed), start, end) in enumerate(zip(cuts, starts, ends)):
    parts.append(f"[0:v]trim=start={start}:end={end},setpts=(PTS-STARTPTS)/{speed}[v{n}]")
labels = "".join(f"[v{n}]" for n in range(len(cuts)))
graph = ";".join(parts) + f";{labels}concat=n={len(cuts)}:v=1:a=0,fps=30,tpad=stop_mode=clone:stop_duration={HOLD}[out]"
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", f"{run}/video.mp4", "-filter_complex", graph, "-map", "[out]",
                "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "23", "-movflags", "+faststart", out], check=True)
print(out)
