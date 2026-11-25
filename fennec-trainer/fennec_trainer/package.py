"""Packaging a Whisper adapter for Fennec, the macOS app (its spec's
"Fine-tuned models in"), on the Mac: the adapter is merged into the
full-precision whisper.cpp file Fennec's catalog downloads.
"""

from __future__ import annotations

import json
import math
import shutil
import struct
from pathlib import Path

from . import export, models

# The full-precision whisper.cpp files Fennec's catalog downloads, at the same revision.
WHISPERCPP_REPO, WHISPERCPP_REVISION = "ggerganov/whisper.cpp", "5359861c739e955e79d9a303bcbc70fb988958b1"
GGML_NAMES = {"layers": "blocks", "self_attn": "attn", "encoder_attn": "cross_attn", "q_proj": "query",
              "k_proj": "key", "v_proj": "value", "out_proj": "out", "fc1": "mlp.0", "fc2": "mlp.2"}


def _ggml_tensors(f) -> dict[str, tuple[int, tuple[int, ...], int]]:
    """A whisper.cpp model file's tensors: name -> (data offset, dims, type: 0 f32, 1 f16)."""
    magic, *hparams = struct.unpack("<12i", f.read(48))
    if magic != 0x67676D6C:
        raise ValueError("not a whisper.cpp model file")
    n_mel, n_fft = struct.unpack("<2i", f.read(8))
    f.seek(n_mel * n_fft * 4, 1)
    for _ in range(struct.unpack("<i", f.read(4))[0]):  # vocabulary
        f.seek(struct.unpack("<i", f.read(4))[0], 1)
    tensors = {}
    while header := f.read(12):
        n_dims, name_len, ttype = struct.unpack("<3i", header)
        dims = struct.unpack(f"<{n_dims}i", f.read(4 * n_dims))
        name = f.read(name_len).decode()
        tensors[name] = (f.tell(), dims, ttype)
        f.seek((4 if ttype == 0 else 2) * math.prod(dims), 1)
    return tensors


def whispercpp_base(base: str) -> Path:
    """The full-precision whisper.cpp file of `base`, downloaded on first use
    and checked against its pinned SHA256 every time."""
    filename, sha256 = models.BASES[base]["whispercpp"]
    path = models.MODELS_DIR / "whispercpp" / filename
    if not path.exists():
        from huggingface_hub import hf_hub_download

        hf_hub_download(WHISPERCPP_REPO, filename, revision=WHISPERCPP_REVISION, local_dir=path.parent)
    if export.sha256(path) != sha256:
        raise ValueError(f"{path} doesn't match its pinned SHA256; delete it and export again.")
    return path


def export_fennec(base: str, name: str) -> Path:
    """Merge a Whisper adapter into the base whisper.cpp model and package it
    for Fennec as fennec/<base>-<name>.fennecmodel/. The base file is
    copied and each LoRA-trained weight gets W + (alpha / r) * B @ A, so the
    vocabulary, mel filters and layout stay those of the file Fennec's catalog
    downloads."""
    import numpy as np
    from safetensors.numpy import load_file

    if models.BASES[base]["family"] != "whisper":
        raise ValueError("Only Whisper fine-tunes can be exported: Fennec runs them with whisper.cpp.")
    export.validate_name(name, "adapter name")
    adapter = models.adapter_dir(base, name)
    if not (adapter / "adapter_model.safetensors").exists():
        raise ValueError(f"No adapter at {adapter}")
    config = json.loads((adapter / "adapter_config.json").read_text())
    if config.get("use_dora") or config.get("use_rslora") or config.get("rank_pattern") or config.get("alpha_pattern"):
        raise ValueError("Only plain LoRA adapters can be exported.")
    scale = config["lora_alpha"] / config["r"]
    source = whispercpp_base(base)
    package = models.package_dir(base, name)
    if package.exists():
        raise ValueError(f"{package} already exists; exports are never overwritten.")
    stage = package.with_name(package.name + ".partial")
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True)
    target = stage / "ggml-model.bin"
    shutil.copyfile(source, target)

    lora = load_file(adapter / "adapter_model.safetensors")
    with open(target, "r+b") as f:
        tensors = _ggml_tensors(f)
        for key in sorted(k for k in lora if k.endswith(".lora_A.weight")):
            module = key.removeprefix("base_model.model.model.").removesuffix(".lora_A.weight")
            ggml_name = ".".join(GGML_NAMES.get(part, part) for part in module.split(".")) + ".weight"
            offset, dims, ttype = tensors[ggml_name]
            a, b = lora[key].astype(np.float32), lora[key.replace("lora_A", "lora_B")].astype(np.float32)
            shape = (b.shape[0], a.shape[1])  # (out, in); whisper.cpp lists dims innermost first
            if ttype != 1 or dims != shape[::-1]:
                raise ValueError(f"{ggml_name}: unexpected type {ttype} or shape {dims}")
            f.seek(offset)
            weight = np.frombuffer(f.read(2 * math.prod(dims)), dtype=np.float16).reshape(shape)
            f.seek(offset)
            f.write((weight.astype(np.float32) + scale * (b @ a)).astype(np.float16).tobytes())

    trained = json.loads((adapter / "manifest.json").read_text())
    manifest = {"format": 1, "name": f"{base} {name}", "base": base, "runtime": "whisper.cpp",
                "files": [{"path": "ggml-model.bin", "bytes": target.stat().st_size, "sha256": export.sha256(target)}],
                "trained_on": [Path(trained["export"]["path"]).name], "heldout_wer": None, "created_at": models.now_iso()}
    (stage / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    stage.rename(package)
    return package
