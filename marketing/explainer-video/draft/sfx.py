#!/usr/bin/env python3
"""Sound effects for the draft: Fennec's real start/stop cues (the app's own synthesis:
100 ms sine chirps, 440 Hz rising / 660 Hz falling, half-sine envelope), soft key clicks,
one dull click for the generic mic button, two soft ticks and a soft paste. Reads cues.json
and writes /tmp/fennec-video-build/sfx.wav (48 kHz stereo)."""
import json, math, pathlib, struct, wave, random
HERE = pathlib.Path(__file__).resolve().parent
C = json.loads((HERE / "cues.json").read_text())
RATE = 48000
buf = [0.0] * int((C["total"] + 1) * RATE)

def add(at, samples, gain=1.0):
    start = int(at * RATE)
    for i, v in enumerate(samples):
        if start + i < len(buf): buf[start + i] += v * gain

def cue(rising):
    n = int(0.1 * RATE); out = []
    for i in range(n):
        t = i / RATE; f = 440.0 if rising else 660.0; slope = 2200.0 if rising else -2200.0
        out.append(math.sin(2 * math.pi * (f * t + slope * t * t / 2)) * math.sin(math.pi * i / n) * (1200 / 32768))
    return out

def click(dur=0.018, bright=True, level=0.08, seed=0):
    r = random.Random(seed); n = int(dur * RATE); out = []; last = 0.0
    for i in range(n):
        noise = r.uniform(-1, 1)
        last = noise if bright else (last * 0.85 + noise * 0.15)
        out.append(last * math.exp(-i / (n / 4)) * level)
    return out

def tick():
    n = int(0.04 * RATE)
    return [math.sin(2 * math.pi * 1760 * i / RATE) * math.exp(-i / (n / 5)) * 0.05 for i in range(n)]

def paste():
    n = int(0.09 * RATE)
    return [math.sin(2 * math.pi * 180 * i / RATE) * math.exp(-i / (n / 3)) * 0.12 for i in range(n)]

# Start and stop cues, where the storyboard places them
for at in [C["s1_panel"], C["s5"], C["s9"] + 0.1]: add(at - 0.05, cue(True), 2.2)
for at in [C["s6"] - 0.45, C["s7"] - 0.45, C["s9_words"] - 0.1]: add(at, cue(False), 2.2)
add(C["s2"] + 0.5, click(0.03, bright=False, level=0.14, seed=1))                   # one dull click
rate = 4.5
for i in range(4): add(C["s4"] + 0.5 + i / rate, click(seed=10 + i))                 # "grab"
for i in range(9): add(C["s4_type"] - 9 / rate + i / rate, click(seed=20 + i))       # "Thursday?"
add(C["s7_few"], tick()); add(C["s7_few"] + 0.15, tick())                             # the few
D = C["s11_lands"] - 0.7 - C["s11"]
for at in [C["s11"] + D * 0.3, C["s11"] + D * 0.8 - 0.15, C["s11_lands"] - 0.5]: add(at, click(seed=int(at * 10)))  # key presses
add(C["s11_lands"], paste())
peak = max(abs(v) for v in buf) or 1
with wave.open("/tmp/fennec-video-build/sfx.wav", "wb") as w:
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(RATE)
    w.writeframes(b"".join(struct.pack("<hh", int(v * 32767), int(v * 32767)) for v in (min(1, max(-1, x)) for x in buf)))
print("sfx.wav written, peak %.2f" % peak)
