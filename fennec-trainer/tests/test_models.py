"""fennec_trainer.models: how the bases are run, with stub models and no downloads."""

from __future__ import annotations

import numpy as np
import pytest

from fennec_trainer import models


@pytest.mark.parametrize("seconds", [1, 30, 31, 72])
def test_whisper_keeps_long_audio_and_uses_native_long_form_generation(seconds):
    torch = pytest.importorskip("torch")
    from transformers import WhisperFeatureExtractor

    # Real preprocessing catches the old silent 30-second truncation, while
    # the model stub keeps this offline and independent of model downloads.
    extractor = WhisperFeatureExtractor()
    seen = {}

    class Processor:
        def __call__(self, samples, **kwargs):
            return extractor(samples, **kwargs)

        def batch_decode(self, ids, **kwargs):
            return ["complete transcript"]

    class Model:
        device = torch.device("cpu")
        dtype = torch.float32

        def generate(self, *args, **kwargs):
            features = args[0] if args else kwargs["input_features"]
            seen.update(frames=features.shape[-1], **kwargs)
            return torch.tensor([[1, 2]])

    assert models.hf_transcribe(models.BASES["whisper-large-v3-turbo"], Model(), Processor(), np.zeros(seconds * 16000, dtype=np.float32)) == "complete transcript"
    if seconds <= 30:
        assert seen["frames"] == 3000
        assert "return_timestamps" not in seen and "attention_mask" not in seen
    else:
        assert seen["frames"] == seconds * 100
        assert seen["return_timestamps"] is True
        assert seen["attention_mask"].shape[-1] == seconds * 100


def test_every_base_is_a_hugging_face_model_with_a_family():
    assert set(models.BASES) == {"whisper-large-v3-turbo", "whisper-large-v3", "voxtral-mini-3b"}
    assert {b: e["family"] for b, e in models.BASES.items() if "whispercpp" in e} == {
        "whisper-large-v3-turbo": "whisper", "whisper-large-v3": "whisper"}
    assert models.BASES["voxtral-mini-3b"]["family"] == "voxtral"
    assert models.adapter_dir("whisper-large-v3-turbo", "v1") == models.MODELS_DIR / "finetunes/whisper-large-v3-turbo/v1"
