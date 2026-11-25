"""Splitting long dictations (fennec_trainer/align.py) on synthetic aligner output:
the words' timing is known, so where each cut lands can be checked exactly."""

from __future__ import annotations

from types import SimpleNamespace

import numpy as np
import pytest

from fennec_trainer import align

LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ'"
VOCAB = {"<pad>": 0, "|": 1} | {c: i + 2 for i, c in enumerate(LETTERS)}
ALIGNER = (SimpleNamespace(tokenizer=SimpleNamespace(get_vocab=lambda: VOCAB)), None)


def take(words: list[tuple[str, float, float]], seconds: float, monkeypatch) -> np.ndarray:
    """Audio and aligner output for `words`, each (text, start, end) in seconds:
    speech while a word is said, near silence between, and the word's letters
    most likely in its frames."""
    samples = np.random.default_rng(0).normal(0, 1e-4, int(seconds * align.SR)).astype(np.float32)
    emissions = np.full((len(samples) // align.HOP, len(VOCAB)), np.log(0.01))
    emissions[:, 0] = np.log(0.9)
    for text, start, end in words:
        a, b = int(start * align.SR), int(end * align.SR)
        samples[a:b] += np.sin(np.arange(b - a) / 5) * 0.3
        letters = [c for c in text.upper() if c in LETTERS] or ["T"]  # a number is still spoken
        for k, frames in enumerate(np.array_split(np.arange(a // align.HOP, b // align.HOP), len(letters))):
            emissions[frames, 0] = np.log(0.01)
            emissions[frames, VOCAB[letters[k]]] = np.log(0.9)
    monkeypatch.setattr(align, "_emissions", lambda aligner, s: emissions)
    return samples


def spoken(n: int, every: float = 2.0, length: float = 1.2) -> list[tuple[str, float, float]]:
    names = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel"]
    return [(names[i % len(names)] + ",", 0.5 + i * every, 0.5 + i * every + length) for i in range(n)]


def test_a_long_take_is_cut_in_pauses_into_windows_that_keep_every_word(monkeypatch):
    words = spoken(35)  # 70 seconds
    samples = take(words, 70.5, monkeypatch)
    text = " ".join(w for w, _, _ in words)
    pieces = align.split(ALIGNER, samples, text)
    assert len(pieces) == 3
    assert pieces[0]["start"] == 0 and pieces[-1]["end"] == len(samples) / align.SR
    assert all(a["end"] == b["start"] for a, b in zip(pieces, pieces[1:]))
    assert all(p["end"] - p["start"] <= 30 for p in pieces)
    assert " ".join(p["text"] for p in pieces) == text
    for p in pieces[:-1]:  # every cut is in a pause, between the words its texts end and start with
        last = len(p["text"].split()) + sum(len(q["text"].split()) for q in pieces[:pieces.index(p)])
        assert words[last - 1][2] < p["end"] < words[last][1]


def test_no_pause_within_30_seconds_leaves_the_take_out(monkeypatch):
    words = spoken(40, every=1.0, length=1.0)  # one word straight after another for 40 seconds
    samples = take(words, 41, monkeypatch)
    with pytest.raises(ValueError, match="no clear pause"):
        align.split(ALIGNER, samples, " ".join(w for w, _, _ in words))


def test_numbers_are_aligned_as_wildcards_and_never_cut_beside(monkeypatch):
    words = spoken(20, every=2.0)  # 40 seconds; the pause after word 13 (at ~28 s) is the latest that fits
    words[13] = ("10:30", *words[13][1:])
    samples = take(words, 40.5, monkeypatch)
    text = " ".join(w for w, _, _ in words)
    pieces = align.split(ALIGNER, samples, text)
    assert " ".join(p["text"] for p in pieces) == text
    first = pieces[0]["text"].split()
    assert first[-1] != "10:30" and pieces[1]["text"].split()[0] != "10:30"


def test_text_longer_than_the_audio_allows_cannot_be_aligned(monkeypatch):
    samples = take([("ab", 0.0, 0.1)], 31, monkeypatch)
    with pytest.raises(ValueError, match="could not be aligned"):
        align.split(ALIGNER, samples, "word " * 2000)


def test_viterbi_finds_each_targets_frames():
    blank, a, b = 0, 1, 2
    e = np.log(np.array([[0.9, 0.05, 0.05], [0.1, 0.8, 0.1], [0.1, 0.8, 0.1], [0.9, 0.05, 0.05], [0.1, 0.1, 0.8]]))
    assert align._viterbi(e, [a, b], blank) == [-1, 0, 0, -1, 1]
    assert align._viterbi(e, [a, a], blank) is not None  # a repeated letter needs a blank between, and gets one
    assert align._viterbi(e[:1], [a, b], blank) is None
