"""Fine-tuning (docs/fine-tuning.md): how long takes are split and what the
model learns from each take. Training itself needs the base model and is
checked by hand with `fennec-train ... --trial-steps`."""

from __future__ import annotations

import numpy as np
import pytest

from fennec_trainer import align, finetune, models


def test_long_takes_become_pieces_that_keep_every_sample_and_word(monkeypatch):
    short = {"id": "short", "text": "Short.", "samples": np.zeros(10 * 16000)}
    long = {"id": "long", "text": "First half. Second half.", "samples": np.arange(40 * 16000)}
    stuck = {"id": "stuck", "text": "No pause anywhere.", "samples": np.zeros(40 * 16000)}
    pieces = {"long": [{"start": 0, "end": 20, "text": "First half."}, {"start": 20, "end": 40, "text": "Second half."}]}

    def split(aligner, samples, text):
        if text not in [" ".join(p["text"] for p in pieces["long"])]:
            raise ValueError("no clear pause")
        return pieces["long"]

    monkeypatch.setattr(align, "load", lambda: None)
    monkeypatch.setattr(align, "split", split)
    rows, found, left_out = finetune._split_long([short, long, stuck], log=lambda line: None)
    assert [r["text"] for r in rows] == ["Short.", "First half.", "Second half."]
    assert np.array_equal(np.concatenate([r["samples"] for r in rows[1:]]), long["samples"])
    assert found == pieces and left_out == 1
    pieces["long"][1]["text"] = "Second."
    monkeypatch.setattr(align, "split", lambda aligner, samples, text: pieces["long"])
    with pytest.raises(ValueError, match="keep all its audio and words"):
        finetune._split_long([long], log=lambda line: None)


def test_voxtral_learns_the_text_after_its_transcription_request():
    torch = pytest.importorskip("torch")
    from transformers import BatchFeature

    class Tokenizer:
        eos_token_id = 2

        def encode(self, text, add_special_tokens):
            assert not add_special_tokens
            return [10 + len(w) for w in text.split()]

    class Processor:
        tokenizer = Tokenizer()

        def apply_transcription_request(self, audio, language, **kwargs):
            assert language == "en"
            return BatchFeature({"input_ids": torch.tensor([[5, 6, 7]]), "attention_mask": torch.ones(1, 3, dtype=torch.long),
                                 "input_features": torch.zeros(1, 4)})

    inputs = finetune._train_inputs(models.BASES["voxtral-mini-3b"], Processor(), None, "hi there")
    assert inputs["input_ids"].tolist() == [[5, 6, 7, 12, 15, 2]]
    assert inputs["labels"].tolist() == [[-100, -100, -100, 12, 15, 2]]  # no loss on the prompt
    assert inputs["attention_mask"].tolist() == [[1] * 6] and inputs["input_features"].shape == (1, 4)


