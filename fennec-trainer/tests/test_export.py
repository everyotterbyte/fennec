"""Reading a Fennec training export and selecting its takes (fennec_trainer/export.py)."""

import io
import json
import math

import numpy as np
import pytest
import soundfile as sf

from fennec_trainer import export

from .conftest import distinct_texts, write_export


def test_takes_are_the_dictations_and_say_it_again_clips_with_their_corrected_text(tmp_path):
    root = write_export(tmp_path / "export", [
        {"text": "Corrected reference.", "respeaks": ["Replacement words", ""]},
        {"text": "Silent take.", "silent": True},
        {"text": "Never processed.", "processed": False},
    ])
    takes, skipped = export.read(root)
    assert [(t["id"], t["text"]) for t in takes] == [("d0", "Corrected reference."), ("d0-respeak-1", "Replacement words")]
    assert skipped == {"silent": 1, "no_processed_audio": 1}  # and the clip with nothing inserted is not a take at all
    info = sf.info(io.BytesIO(takes[0]["wav"]))
    assert (info.samplerate, info.channels, info.subtype) == (16000, 1, "PCM_16")
    assert export.fingerprint(root) == export.fingerprint(tmp_path / "export/.")


@pytest.mark.parametrize("problem", ["escape", "missing", "empty_reference", "duplicate", "format"])
def test_a_broken_export_is_refused_whole(tmp_path, problem):
    root = write_export(tmp_path / "export", [{"text": "First."}, {"text": "Second."}])
    manifest = json.loads((root / "manifest.json").read_text())
    entry = manifest["dictations"][1]
    if problem == "escape":
        entry["processed_audio"] = "audio/../../outside.wav"
    elif problem == "missing":
        entry["processed_audio"] = "audio/missing.wav"
    elif problem == "empty_reference":
        entry["final_text"] = " "
    elif problem == "duplicate":
        entry["id"] = "d0"
    else:
        manifest["format"] = 2
    (root / "manifest.json").write_text(json.dumps(manifest))
    with pytest.raises((OSError, ValueError, RuntimeError)):
        export.read(root)


def test_the_16_khz_conversion_band_limits_instead_of_aliasing():
    # A 10 kHz tone is above the new 8 kHz Nyquist frequency; a proper
    # resampler filters it away instead of folding it back down as false
    # sound. A 1 kHz tone keeps its level.
    t = np.arange(24000) / 48000
    for freq, rms in ((10000, 0.0), (1000, 0.5 / math.sqrt(2))):
        tone = (0.5 * np.sin(2 * np.pi * freq * t)).astype("float32")[:, None]
        out, sr = sf.read(io.BytesIO(export._to_16k(tone, 48000)), dtype="float64")
        assert sr == 16000
        assert np.sqrt(np.mean(out ** 2)) == pytest.approx(rms, abs=0.01)


def test_each_text_always_lands_in_the_same_slice():
    assert export._slice("Hello, world!") == export._slice("hello world")
    slices = [export._slice(t) for t in distinct_texts(400)]
    assert 20 < slices.count("dev") < 60 and 20 < slices.count("heldout") < 60


def test_prepare_splits_every_take_once_and_keeps_near_duplicates_out_of_training(monkeypatch):
    texts = ["Dev words here.", "Held-out words here.", "Held out words here!", "Dev word here", "Something else entirely."]
    slices = {"dev words here": "dev", "held-out words here": "heldout"}
    monkeypatch.setattr(export, "_slice", lambda text: slices.get(text.lower().rstrip(".!"), "train"))
    train, dev, heldout, near = export.prepare([{"id": i, "text": t} for i, t in enumerate(texts)])
    assert [t["id"] for t in dev] == [0] and [t["id"] for t in heldout] == [1]
    # "Held out words here!" and "Dev word here" closely resemble the held-out and dev texts.
    assert [t["id"] for t in train] == [4] and near == 2


def test_prepare_needs_takes_in_every_slice(monkeypatch):
    monkeypatch.setattr(export, "_slice", lambda text: "train")
    with pytest.raises(ValueError, match="Too few usable takes"):
        export.prepare([{"id": i, "text": t} for i, t in enumerate(distinct_texts(5))])
