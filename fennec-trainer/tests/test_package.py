"""Packaging a Whisper adapter for Fennec (fennec_trainer/package.py): the
merge into the whisper.cpp model and its pinned base file."""

from __future__ import annotations

import hashlib
import json
import struct

import numpy as np
import pytest
from safetensors.numpy import save_file

from fennec_trainer import models, package


def _write_ggml(path, tensors: dict) -> None:
    """A tiny whisper.cpp model file: header, mel filters, vocabulary, tensors."""
    with open(path, "wb") as f:
        f.write(struct.pack("<12i", 0x67676D6C, *range(11)))
        f.write(struct.pack("<2i", 2, 3) + np.zeros(6, np.float32).tobytes())
        f.write(struct.pack("<i", 2) + struct.pack("<i", 1) + b"a" + struct.pack("<i", 2) + b"bc")
        for name, array in tensors.items():
            ttype = 0 if array.dtype == np.float32 else 1
            f.write(struct.pack(f"<3i{array.ndim}i", array.ndim, len(name), ttype, *array.shape[::-1]))
            f.write(name.encode() + array.tobytes())


def test_export_merges_the_adapter_into_the_whisper_cpp_model_for_fennec(tmp_path, monkeypatch):
    monkeypatch.setattr(models, "MODELS_DIR", tmp_path)
    rng = np.random.default_rng(0)
    base = {
        "encoder.blocks.0.attn.query.weight": rng.normal(size=(3, 4)).astype(np.float16),  # (out, in)
        "encoder.blocks.0.attn.query.bias": rng.normal(size=3).astype(np.float32),
        "decoder.blocks.0.cross_attn.key.weight": rng.normal(size=(3, 4)).astype(np.float16),
        "decoder.blocks.0.mlp.0.weight": rng.normal(size=(6, 4)).astype(np.float16),
        "decoder.blocks.0.attn.key.weight": rng.normal(size=(3, 4)).astype(np.float16),  # not trained
    }
    _write_ggml(tmp_path / "whisper-large-v3.bin", base)
    monkeypatch.setattr(package, "whispercpp_base", lambda b: tmp_path / f"{b}.bin")
    adapter = tmp_path / "finetunes/whisper-large-v3/v1"
    adapter.mkdir(parents=True)
    (adapter / "adapter_config.json").write_text(json.dumps({"r": 2, "lora_alpha": 4, "use_dora": False, "use_rslora": False}))
    (adapter / "manifest.json").write_text(json.dumps({"export": {"path": "/x/Fennec export 2026-11-03"}}))
    lora, trained = {}, {
        "encoder.layers.0.self_attn.q_proj": "encoder.blocks.0.attn.query.weight",
        "decoder.layers.0.encoder_attn.k_proj": "decoder.blocks.0.cross_attn.key.weight",
        "decoder.layers.0.fc1": "decoder.blocks.0.mlp.0.weight",
    }
    for module, ggml_name in trained.items():
        out, inp = base[ggml_name].shape
        lora[f"base_model.model.model.{module}.lora_A.weight"] = rng.normal(size=(2, inp)).astype(np.float32)
        lora[f"base_model.model.model.{module}.lora_B.weight"] = rng.normal(size=(out, 2)).astype(np.float32)
    save_file(lora, adapter / "adapter_model.safetensors")

    fennecmodel = package.export_fennec("whisper-large-v3", "v1")

    assert fennecmodel == tmp_path / "fennec/whisper-large-v3-v1.fennecmodel"
    with open(fennecmodel / "ggml-model.bin", "rb") as f:
        tensors = package._ggml_tensors(f)
        for name, array in base.items():
            offset, dims, _ = tensors[name]
            f.seek(offset)
            exported = np.frombuffer(f.read(array.nbytes), dtype=array.dtype).reshape(array.shape)
            module = next((m for m, g in trained.items() if g == name), None)
            if module is None:
                assert np.array_equal(exported, array)
            else:
                a = lora[f"base_model.model.model.{module}.lora_A.weight"]
                b = lora[f"base_model.model.model.{module}.lora_B.weight"]
                assert np.allclose(exported, array.astype(np.float32) + 2 * b @ a, atol=1e-2)
    manifest = json.loads((fennecmodel / "manifest.json").read_text())
    assert manifest["format"] == 1 and manifest["base"] == "whisper-large-v3" and manifest["runtime"] == "whisper.cpp"
    assert manifest["name"] == "whisper-large-v3 v1" and manifest["trained_on"] == ["Fennec export 2026-11-03"]
    assert manifest["files"][0]["path"] == "ggml-model.bin"
    assert manifest["files"][0]["bytes"] == (tmp_path / "whisper-large-v3.bin").stat().st_size
    with pytest.raises(ValueError, match="never overwritten"):
        package.export_fennec("whisper-large-v3", "v1")
    with pytest.raises(ValueError, match="Only Whisper"):
        package.export_fennec("voxtral-mini-3b", "v1")
    with pytest.raises(ValueError, match="Invalid adapter name"):
        package.export_fennec("whisper-large-v3", "../escape")


def test_the_whisper_cpp_base_must_match_its_pinned_hash(tmp_path, monkeypatch):
    monkeypatch.setattr(models, "MODELS_DIR", tmp_path)
    path = tmp_path / "whispercpp/ggml-large-v3.bin"
    path.parent.mkdir()
    path.write_bytes(b"the real file")
    monkeypatch.setitem(models.BASES["whisper-large-v3"], "whispercpp", ("ggml-large-v3.bin", hashlib.sha256(b"the real file").hexdigest()))
    assert package.whispercpp_base("whisper-large-v3") == path  # present: nothing downloaded
    path.write_bytes(b"tampered")
    with pytest.raises(ValueError, match="pinned SHA256"):
        package.whispercpp_base("whisper-large-v3")
