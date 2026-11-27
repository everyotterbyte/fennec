"""Fine-tuning (docs/fine-tuning.md): how long takes are split and what the
model learns from each take. Training itself needs the base model and is
checked by hand with `fennec-train ... --trial-steps`."""

from __future__ import annotations

import functools
import time
from types import SimpleNamespace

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
    seen = []
    rows, found, left_out = finetune._split_long([short, long, stuck], log=lambda line: None,
                                                 progress=lambda phase, **n: seen.append((phase, n)))
    assert seen == [("preparing", {"part": "aligner"}), ("preparing", {"part": "cutting", "done": 0, "total": 2}),
                    ("preparing", {"part": "cutting", "done": 1, "total": 2}),
                    ("preparing", {"part": "cutting", "done": 2, "total": 2})]  # the aligner's load, then each long take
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




def test_a_base_download_counts_each_chosen_file_once_and_nothing_else(monkeypatch, tmp_path):
    import huggingface_hub
    from huggingface_hub._local_folder import get_local_download_paths

    monkeypatch.setattr(models, "base_dir", lambda base: tmp_path / base)
    lfs = SimpleNamespace(sha256="a" * 64)
    files = [SimpleNamespace(rfilename="model.safetensors", size=3000, lfs=lfs, blob_id="b0"),
             SimpleNamespace(rfilename="config.json", size=100, lfs=None, blob_id="b1"),
             SimpleNamespace(rfilename="consolidated.safetensors", size=9000, lfs=None, blob_id="b2")]  # not fetched
    monkeypatch.setattr(huggingface_hub, "HfApi", lambda: SimpleNamespace(
        model_info=lambda repo, files_metadata: SimpleNamespace(sha="abc", siblings=files)))

    def download(repo, revision, local_dir, allow_patterns):
        model = get_local_download_paths(local_dir, "model.safetensors")
        model.incomplete_path("a" * 64).write_bytes(b"x" * 1200)  # partly there
        model.incomplete_path("f" * 64).write_bytes(b"x" * 9000)  # an earlier revision's partial: not this download
        (model.metadata_path.parent / "unrelated.incomplete").write_bytes(b"x" * 50000)
        time.sleep(0.2)
        (local_dir / "config.json").write_bytes(b"x" * 100)
        time.sleep(0.2)

    monkeypatch.setattr(huggingface_hub, "snapshot_download", download)
    seen = []
    monkeypatch.setattr(finetune, "_watching", functools.partial(finetune._watching, every=0.05))
    assert finetune.ensure_base("whisper-large-v3-turbo", lambda phase, **n: seen.append((phase, n))) == "abc"
    assert {n["total"] for _, n in seen} == {3100}
    assert max(n["done"] for _, n in seen) == 1300
    assert ("base", {"done": 1200, "total": 3100}) in seen and seen[-1] == ("base", {"done": 1300, "total": 3100})
    seen.clear()
    finetune.ensure_base("whisper-large-v3-turbo", lambda phase, **n: seen.append(n))  # cached: no download, no counts
    assert seen == []


def test_a_failing_report_never_stops_the_download():
    calls = []

    def report(done):
        calls.append(done)
        raise ConnectionError("the Dict is unreachable")

    with finetune._watching(lambda: 7, report, every=0.02):
        time.sleep(0.15)
    assert len(calls) > 1  # it went on reporting
