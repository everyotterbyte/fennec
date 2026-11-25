"""Splitting dictations longer than Whisper's 30-second window
(docs/fine-tuning.md#long-dictations).

The corrected text is force-aligned to the audio with a small English CTC
model: the words are known, so it only finds when each was said. The audio is
then cut only in clear pauses between two well-aligned words. A dictation with
no safe cut raises ValueError and is left out of training, never guessed.
"""

from __future__ import annotations

import re

import numpy as np

from . import models

ALIGNER_REPO, ALIGNER_REVISION = "facebook/wav2vec2-base-960h", "22aad52d435eb6dbaf354bdad9b0da84ce7d6156"
SR = 16000
WINDOW = 30 * SR  # Whisper's window, in samples
HOP = 320  # samples per aligner frame (20 ms)
MIN_PAUSE_S = 0.3  # a cut needs a stretch at least this long between two aligned words
SILENCE_DB = 20.0  # that is no louder than this far below the take's speech level
MIN_WORD_PROB = 0.2  # mean probability of each neighbouring word's letters
SPOKEN_SYMBOLS = re.compile(r"[0-9&%$€£@+=#*/]")  # said aloud but not spelled in letters: aligned as a wildcard


def load():
    """The aligner (processor, model), downloaded on first use into models/hf/."""
    from transformers import Wav2Vec2ForCTC, Wav2Vec2Processor

    d = models.MODELS_DIR / "hf/wav2vec2-base-960h"
    if not (d / "REVISION").exists():
        from huggingface_hub import snapshot_download

        snapshot_download(ALIGNER_REPO, revision=ALIGNER_REVISION, local_dir=d, allow_patterns=["*.json", "model.safetensors"])
        (d / "REVISION").write_text(ALIGNER_REVISION + "\n")
    return Wav2Vec2Processor.from_pretrained(d), Wav2Vec2ForCTC.from_pretrained(d).eval()


def _emissions(aligner, samples: np.ndarray) -> np.ndarray:
    """Per-frame log probabilities, in 20-second chunks with 2 seconds of
    context on each side, so memory stays flat for long dictations."""
    import torch

    processor, model = aligner
    step, context, out = 20 * SR, 2 * SR, []
    for start in range(0, len(samples), step):
        a, b = max(0, start - context), min(len(samples), start + step + context)
        with torch.no_grad():
            inputs = processor(samples[a:b], sampling_rate=SR, return_tensors="pt").input_values
            logits = torch.log_softmax(model(inputs).logits[0], -1).numpy()
        first = (start - a) // HOP
        out.append(logits[first:first + (min(start + step, len(samples)) - start) // HOP])
    return np.concatenate(out)


def _viterbi(emissions: np.ndarray, targets: list[int], blank: int) -> list[int] | None:
    """The most likely CTC path: for each frame, the index of the target it
    emits, or -1 for blank. None when the audio is too short for the text."""
    ext = [blank] + [x for t in targets for x in (t, blank)]
    frames, states = len(emissions), len(ext)
    if not targets or frames < len(targets):
        return None
    ext_arr = np.array(ext)
    skip = np.zeros(states, bool)  # a target may follow the previous one directly unless both are the same token
    skip[3::2] = ext_arr[3::2] != ext_arr[1:-2:2]
    score = np.full(states, -np.inf)
    score[:2] = emissions[0, ext[:2]]
    back = np.zeros((frames, states), np.int8)
    for t in range(1, frames):
        stay, step = score, np.concatenate([[-np.inf], score[:-1]])
        jump = np.where(skip, np.concatenate([[-np.inf, -np.inf], score[:-2]]), -np.inf)
        choices = np.stack([stay, step, jump])
        back[t] = choices.argmax(0)
        score = choices.max(0) + emissions[t, ext_arr]
    s = states - 1 if score[-1] >= score[-2] else states - 2
    if not np.isfinite(score[s]):
        return None
    path = []
    for t in range(frames - 1, -1, -1):
        path.append((s - 1) // 2 if s % 2 else -1)
        s -= int(back[t, s])
    return path[::-1]


def _frame_db(samples: np.ndarray) -> np.ndarray:
    n = len(samples) // HOP
    rms = np.sqrt(np.mean(np.square(samples[:n * HOP].reshape(n, HOP), dtype=np.float64), axis=1))
    return 20 * np.log10(np.maximum(rms, 1e-6))


def split(aligner, samples: np.ndarray, text: str) -> list[dict]:
    """Contiguous pieces of at most 30 seconds, each `{start, end, text}`
    (seconds), whose texts join back into `text` word for word."""
    processor = aligner[0]
    vocab = processor.tokenizer.get_vocab()
    blank, space = vocab["<pad>"], vocab["|"]
    tokens = text.split()
    emissions = _emissions(aligner, samples)
    # A wildcard column matches whatever is spoken: the best letter in each frame.
    star = emissions.shape[1]
    emissions = np.concatenate([emissions, np.delete(emissions, blank, 1).max(1, keepdims=True)], 1)

    words, targets = [], []  # words: (token index, first target, last target, is wildcard)
    for i, token in enumerate(tokens):
        letters = [vocab[c] for c in token.upper() if c in vocab and (c.isalpha() or c == "'")]
        if SPOKEN_SYMBOLS.search(token):
            letters, wild = [star], True
        elif letters:
            wild = False
        else:
            continue  # punctuation alone isn't spoken
        if targets:
            targets.append(space)
        words.append((i, len(targets), len(targets) + len(letters) - 1, wild))
        targets += letters
    path = _viterbi(emissions, targets, blank)
    if path is None or not words:
        raise ValueError("the text could not be aligned to the audio")

    path = np.array(path)
    frames = {k: np.flatnonzero(path == k) for k in range(len(targets))}
    span = [(frames[a][0], frames[b][-1] + 1) for _, a, b, _ in words]
    prob = [np.mean([np.exp(emissions[frames[k], targets[k]]).mean() for k in range(a, b + 1)]) for _, a, b, _ in words]
    db = _frame_db(samples)
    speech = np.percentile(db, 90)

    def pause(w: int) -> int | None:
        """The middle frame of the longest quiet stretch between words w and w + 1,
        if it is long enough and both words are clearly aligned and spoken. The
        aligner marks letters as short spikes, so a word's sound can run past its
        last letter: the stretch, not the whole gap, has to be quiet."""
        if words[w][3] or words[w + 1][3] or min(prob[w], prob[w + 1]) < MIN_WORD_PROB:
            return None
        if any(db[s:e].max(initial=-np.inf) <= speech - SILENCE_DB for s, e in (span[w], span[w + 1])):
            return None
        a, b = span[w][1], span[w + 1][0]
        quiet = np.concatenate([[False], db[a:b] <= speech - SILENCE_DB, [False]])
        edges = np.flatnonzero(np.diff(quiet.astype(np.int8)))  # starts and ends of each quiet run
        if not len(edges):
            return None
        starts, ends = edges[::2], edges[1::2]
        k = np.argmax(ends - starts)
        return a + (starts[k] + ends[k]) // 2 if (ends[k] - starts[k]) * HOP >= MIN_PAUSE_S * SR else None

    cuts = [(w, at * HOP) for w in range(len(words) - 1) if (at := pause(w)) is not None]
    pieces, start, first = [], 0, 0
    while len(samples) - start > WINDOW:
        fits = [(w, at) for w, at in cuts if start < at <= start + WINDOW]
        if not fits:
            raise ValueError(f"no clear pause between {start / SR:.0f} and {(start + WINDOW) / SR:.0f} seconds")
        w, at = fits[-1]
        last = words[w + 1][0]  # punctuation-only tokens stay with the word before them
        pieces.append({"start": int(start) / SR, "end": int(at) / SR, "text": " ".join(tokens[first:last])})
        start, first = at, last
    pieces.append({"start": int(start) / SR, "end": len(samples) / SR, "text": " ".join(tokens[first:])})
    return pieces
