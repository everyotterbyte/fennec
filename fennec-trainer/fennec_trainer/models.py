"""The fine-tuning bases: Hugging Face speech models, and how to run them.

Each base is downloaded by `fennec-train` into the Modal volume's
models/hf/<base>/ (with the revision in REVISION); its adapters live in
finetunes/<base>/<name>/.
"""

from __future__ import annotations

import os
from datetime import UTC, datetime
from pathlib import Path
from typing import Any

import numpy as np

# FENNEC_TRAINER_HOME, default ~/fennec-trainer; the Modal container points it at the volume's models/
MODELS_DIR = Path(os.environ.get("FENNEC_TRAINER_HOME") or Path.home() / "fennec-trainer").expanduser()


def now_iso() -> str:
    return datetime.now(UTC).isoformat(timespec="seconds")


def base_dir(base: str) -> Path:
    return MODELS_DIR / "hf" / base


def adapter_dir(base: str, name: str) -> Path:
    return MODELS_DIR / "finetunes" / base / name


def package_dir(base: str, name: str) -> Path:
    return MODELS_DIR / "fennec" / f"{base}-{name}.fennecmodel"


WHISPER_TARGETS = ["q_proj", "k_proj", "v_proj", "out_proj", "fc1", "fc2"]  # encoder and decoder
# Each base: its repo, its transformers family, the attention and feed-forward
# layers LoRA trains, and for Whisper the full-precision whisper.cpp file
# Fennec's catalog downloads, with its SHA256.
BASES = {
    "whisper-large-v3-turbo": {
        "repo": "openai/whisper-large-v3-turbo", "family": "whisper", "targets": WHISPER_TARGETS,
        "whispercpp": ("ggml-large-v3-turbo.bin", "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
    },
    "whisper-large-v3": {
        "repo": "openai/whisper-large-v3", "family": "whisper", "targets": WHISPER_TARGETS,
        "whispercpp": ("ggml-large-v3.bin", "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),
    },
    "voxtral-mini-3b": {  # Apache-2.0; 9.4 GB
        "repo": "mistralai/Voxtral-Mini-3B-2507", "family": "voxtral",
        "targets": WHISPER_TARGETS + ["o_proj", "gate_proj", "up_proj", "down_proj"],  # plus the language model
    },
}


def hf_classes(entry: dict) -> tuple[Any, Any]:
    """transformers' (processor, model) classes, e.g. WhisperProcessor and WhisperForConditionalGeneration."""
    import transformers

    family = entry["family"].capitalize()
    return getattr(transformers, f"{family}Processor"), getattr(transformers, f"{family}ForConditionalGeneration")


def hf_inputs(entry: dict, processor: Any, samples: np.ndarray) -> Any:
    """The model's transcription request for 16 kHz mono samples: audio
    features for Whisper; for the audio LLMs, a prompt that ends where the
    transcript starts, with the language forced."""
    if entry["family"] == "whisper":
        long_form = ({"truncation": False, "padding": "longest", "return_attention_mask": True}
                     if len(samples) > 30 * 16000 else {})
        return processor(samples, sampling_rate=16000, return_tensors="pt", **long_form)
    return processor.apply_transcription_request(audio=samples, language="en", sampling_rate=16000,
                                                 format="wav", model_id=entry["repo"], return_tensors="pt")


def hf_transcribe(entry: dict, model: Any, processor: Any, samples: np.ndarray) -> str:
    """Greedy decoding; scores the dev and held-out takes during fine-tuning."""
    import torch

    inputs = hf_inputs(entry, processor, samples).to(model.device, model.dtype)
    with torch.no_grad():
        if entry["family"] == "whisper":
            if len(samples) > 30 * 16000:
                ids = model.generate(**inputs, language="en", task="transcribe", use_cache=True, return_timestamps=True)
            else:
                ids = model.generate(inputs.input_features, language="en", task="transcribe", use_cache=True)
        else:
            prompt = inputs["input_ids"].shape[1]
            ids = model.generate(**inputs, max_new_tokens=1024, do_sample=False, use_cache=True)[:, prompt:]
    return processor.batch_decode(ids, skip_special_tokens=True)[0].strip()
