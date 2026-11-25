#!/usr/bin/env python3
"""Conform scene cues and captions to the recorded voiceover.

Reads vo-alignment.json (word timestamps from Scribe v2 on the recording) when it exists and writes
cues.json (scene anchor times in seconds) and captions.vtt. Without a voiceover it
writes provisional times estimated at about 150 words per minute, so the film can
still be rendered and checked.
"""
import json, pathlib, re, sys

HERE = pathlib.Path(__file__).resolve().parent

# cue name → (anchor word, which occurrence of it in the narration, offset in seconds, provisional time)
CUES = [
    ("s1_panel", "dictation", 1, -0.1, 1.2), ("s1_overkill", "overkill", 1, 0.0, 3.4),
    ("s2", "its", 1, -0.2, 5.0), ("s2_given", "given", 1, 0.0, 7.6),
    ("s3", "if", 1, -0.2, 11.0),
    ("s4", "or", 2, -0.1, 18.0), ("s4_type", "type", 1, 0.3, 21.8),
    ("s5", "fennec", 2, -0.1, 22.5),
    ("s6", "first", 1, -0.1, 26.0),
    ("s7", "fennec", 3, -0.1, 29.0), ("s7_dozens", "dozens", 1, 0.0, 30.5), ("s7_few", "few", 1, 0.0, 33.3),
    ("s8", "not", 1, -0.1, 35.5), ("s8_popular", "popular", 1, 0.0, 36.5), ("s8_yours", "yours", 1, 0.0, 37.8),
    ("s9", "then", 1, -0.1, 39.0), ("s9_words", "words", 1, 0.0, 41.5),
    ("s10", "each", 1, -0.1, 45.0), ("s10_compares", "compares", 1, 0.0, 48.3), ("s10_best", "best", 2, 0.0, 50.5),
    ("s11", "fix", 1, -0.3, 52.0), ("s11_lands", "lands", 1, 0.0, 55.5),
    ("s12", "every", 2, -0.1, 58.0), ("s12_voice", "voice", 1, 0.0, 61.0), ("s12_meant", "meant", 1, 0.0, 63.0),
    ("s13", "over", 1, -0.1, 65.0), ("s13_own", "own", 1, 0.0, 68.0),
    ("s14", "next", 1, -0.1, 71.0), ("s14_test", "test", 1, -0.3, 73.6),
    ("s15", "better", 1, -0.3, 75.0), ("s15_learning", "learning", 1, 0.0, 80.0), ("s15_pays", "pays", 1, 0.0, 82.8),
]

CAPTIONS = [
    "Fennec is a dictation app that is deliberately overkill.",
    "It's for people who have tried and given up on dictation as a productivity boost.",
    "If you have a disability that affects your speech, a speech impairment, or a strong accent…",
    "or if dictation gets so much wrong that it's easier to type:",
    "Fennec has already helped people like you.",
    "First, you read some phrases aloud.",
    "Fennec tests them on dozens of speech-to-text models",
    "and finds the few that understand you best.",
    "Not the most popular ones. Yours.",
    "Then, every time you dictate, your words go to several of those models at once.",
    "Each makes different mistakes, so a small, fast, cheap AI",
    "compares their answers and writes the best version.",
    "You fix anything it got wrong, and the text lands wherever you're typing.",
    "Every recording and correction stays on your Mac: your voice, and what you meant to say.",
    "Over time, that can train a speech model of your own, one that learned from you.",
    "Next, a few quick questions, then your voice test.",
    "The better Fennec knows your voice, the better it gets, and it keeps learning.",
    "The time you put in pays off.",
]


def norm(word):
    return re.sub(r"[^\w]", "", word.lower())


def words_with_times(text, heard):
    """[(normalised narration word, start, end)]: the narration's words timed by aligning them
    to the words Scribe heard in the recording. Unmatched narration words are interpolated."""
    import difflib
    script = [norm(w) for w in text.split() if norm(w)]
    said = [(norm(w["word"]), w["start"], w["end"]) for w in heard if norm(w["word"])]
    times = [None] * len(script)
    matcher = difflib.SequenceMatcher(a=script, b=[w for w, _, _ in said], autojunk=False)
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag == "equal":
            for k in range(i2 - i1):
                times[i1 + k] = (said[j1 + k][1], said[j1 + k][2])
        elif tag == "replace" and i2 - i1 == j2 - j1:
            for k in range(i2 - i1):
                times[i1 + k] = (said[j1 + k][1], said[j1 + k][2])
    known = [i for i, t in enumerate(times) if t]
    if not known:
        sys.exit("No narration words matched the transcript")
    for i, t in enumerate(times):
        if t:
            continue
        before = max([k for k in known if k < i], default=None); after = min([k for k in known if k > i], default=None)
        if before is None: times[i] = (max(0, times[after][0] - 0.3 * (after - i)), times[after][0])
        elif after is None: times[i] = (times[before][1], times[before][1] + 0.3)
        else:
            span = (times[after][0] - times[before][1]) / (after - before)
            times[i] = (times[before][1] + span * (i - before - 1), times[before][1] + span * (i - before))
    unmatched = len(script) - len(known)
    if unmatched: print(f"note: {unmatched} of {len(script)} narration words interpolated", file=sys.stderr)
    return [(w, s, e) for w, (s, e) in zip(script, times)]


def provisional_words(text, total=84.0):
    words = [norm(w) for w in text.split() if norm(w)]
    sentences = re.split(r"(?<=[.:…!?])\s+", text)
    t, out = 0.0, []
    for sentence in sentences:
        for w in sentence.split():
            if norm(w):
                out.append([norm(w), t, t + 0.4]); t += 0.4
        t += 0.55
    scale = total / t
    return [(w, s * scale, e * scale) for w, s, e in out]


def main():
    narration = "\n".join(l.replace("In the app: ", "") for l in (HERE.parent / "script.md").read_text().splitlines()[:11]).strip()
    alignment_file = HERE / "vo-alignment.json"
    if alignment_file.exists():
        data = json.loads(alignment_file.read_text())
        words = words_with_times(data["text"], data["words"])
        source = f"vo-alignment.json ({data['voice']}, {data['model']})"
    else:
        words = provisional_words(narration)
        source = "provisional (no voiceover yet)"
    cues = {}
    for name, anchor, occurrence, offset, fallback in CUES:
        hits = [w for w in words if w[0] == anchor]
        if len(hits) >= occurrence and alignment_file.exists():
            cues[name] = round(hits[occurrence - 1][1] + offset, 3)
        else:
            cues[name] = fallback
            if alignment_file.exists():
                print(f"warning: anchor {anchor!r} #{occurrence} not found; using {fallback}s", file=sys.stderr)
    cues["vo_end"] = round(words[-1][2], 3)
    cues["end"] = round(words[-1][2] + 0.6, 3)   # end card starts here; 4 s long
    cues["total"] = round(cues["end"] + 4.0, 3)
    (HERE / "cues.json").write_text(json.dumps(cues, indent=1))

    # Captions: consume narration words in order to find each chunk's span.
    index, lines = 0, ["WEBVTT", "", "NOTE Fennec in-app explainer, verbatim captions. Conformed from " + source, ""]
    def stamp(s):
        return "%02d:%02d:%06.3f" % (int(s // 3600), int(s % 3600 // 60), s % 60)
    for n, chunk in enumerate(CAPTIONS, 1):
        count = len([w for w in chunk.split() if norm(w)])
        span = words[index:index + count]
        index += count
        start, end = span[0][1], span[-1][2] + 0.15
        if n < len(CAPTIONS):
            end = min(end, words[index][1] - 0.05) if words[index][1] - 0.05 > start else end
        lines += [str(n), f"{stamp(start)} --> {stamp(end)} line:-3 align:center", chunk, ""]
    (HERE / "captions.vtt").write_text("\n".join(lines))
    print(f"cues.json and captions.vtt written from {source}; VO ends at {cues['vo_end']} s, film {cues['total']} s")


if __name__ == "__main__":
    main()
