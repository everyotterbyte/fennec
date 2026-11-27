"""Training and the Voxtral export on a rented GPU (fennec_trainer/gpu.py,
docs/fine-tuning.md) against a fake Modal volume: what is uploaded, fetching a
run that finished after the connection dropped, and checking a download."""

from __future__ import annotations

import hashlib
import io
import json
import shutil
import subprocess
import sys
from contextlib import nullcontext
from types import SimpleNamespace

import pytest
import soundfile as sf

from fennec_trainer import export, gpu, models

from .conftest import distinct_texts, write_export


@pytest.mark.parametrize("corrupt", [False, True])
def test_voxtral_export_checks_download_before_publishing(volume, monkeypatch, corrupt):
    adapter = models.adapter_dir("voxtral-mini-3b", "personal")
    adapter.mkdir(parents=True)
    for name in ("adapter_config.json", "adapter_model.safetensors", "manifest.json"):
        (adapter / name).write_bytes(b"fixture")
    payload = b"native model fixture"
    manifest = {"format": 1, "files": [{"path": "model.gguf", "bytes": len(payload),
                                       "sha256": hashlib.sha256(payload).hexdigest()}]}
    remote = "models/fennec/voxtral-mini-3b-personal.fennecmodel/model.gguf"
    volume.files[remote] = b"broken" if corrupt else payload
    volume.files[remote.replace("model.gguf", "manifest.json")] = json.dumps(manifest).encode()
    calls = []
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    monkeypatch.setattr(gpu, "_export_voxtral", SimpleNamespace(remote=lambda name: calls.append(name) or manifest))
    package = models.MODELS_DIR / "fennec/voxtral-mini-3b-personal.fennecmodel"
    if corrupt:
        with pytest.raises(ValueError, match="verification"):
            gpu.export_voxtral("personal")
        assert not package.exists()
    else:
        assert gpu.export_voxtral("personal") == package
        assert (package / "model.gguf").read_bytes() == payload
        assert json.loads((package / "manifest.json").read_text()) == manifest
        with pytest.raises(ValueError, match="never overwritten"):
            gpu.export_voxtral("personal")
    assert calls == ["personal"]
    assert volume.files["models/finetunes/voxtral-mini-3b/personal/adapter_model.safetensors"] == b"fixture"


def test_voxtral_export_rejects_unsafe_names_before_remote_access(volume):
    with pytest.raises(ValueError, match="Invalid adapter name"):
        gpu.export_voxtral("../escape")
    assert not volume.files


def test_training_uploads_the_selected_takes_and_runs_remotely(tmp_path, volume, monkeypatch):
    cycle = iter(["dev", "heldout", "train", "train"])
    monkeypatch.setattr(export, "_slice", lambda text: next(cycle))
    root = write_export(tmp_path / "export", [{"text": t} for t in distinct_texts(4)])
    calls = []
    monkeypatch.setattr(gpu.app, "run", lambda **kw: nullcontext())
    monkeypatch.setattr(gpu, "_train", SimpleNamespace(remote=lambda *args: calls.append(args) or {"trial": True}))
    assert gpu.train(root, "voxtral-mini-3b", "v1", trial_steps=1, log=lambda line: None) == {"trial": True}

    run = "data/voxtral-mini-3b-v1"
    selection = json.loads(volume.files[f"{run}/takes.json"])
    assert [[t["id"] for t in selection[k]] for k in ("train", "dev", "heldout")] == [["d2", "d3"], ["d0"], ["d1"]]
    assert selection["export"]["path"] == str(root) and len(selection["export"]["manifest_sha256"]) == 64
    assert sorted(volume.files) == sorted([f"{run}/takes.json"] + [f"{run}/d{i}.wav" for i in range(4)])
    assert sf.info(io.BytesIO(volume.files[f"{run}/d0.wav"])).samplerate == 16000
    assert calls == [("voxtral-mini-3b", "v1", {"trial_steps": 1})]


def test_a_run_that_finished_remotely_is_fetched_not_retrained(tmp_path, volume, monkeypatch):
    texts = distinct_texts(4)
    monkeypatch.setattr(export, "_slice", lambda text: {texts[0]: "dev", texts[1]: "heldout"}.get(text, "train"))
    root = write_export(tmp_path / "export", [{"text": t} for t in texts])
    remote = "models/finetunes/voxtral-mini-3b/v1"
    volume.files[f"{remote}/adapter_config.json"] = b"{}"
    with pytest.raises(ValueError, match="still training"):
        gpu.train(root, "voxtral-mini-3b", "v1")

    manifest = {"name": "v1", "export": {"manifest_sha256": export.fingerprint(root)}}
    volume.files[f"{remote}/manifest.json"] = json.dumps(manifest).encode()
    assert gpu.train(root, "voxtral-mini-3b", "v1", log=lambda m: None) == manifest
    local = models.adapter_dir("voxtral-mini-3b", "v1")
    assert (local / "adapter_config.json").read_text() == "{}"
    assert not local.with_name("v1.partial").exists()
    assert gpu.train(root, "voxtral-mini-3b", "v1", log=lambda m: None) == manifest  # downloaded: never retrained
    assert not any(f.startswith("data/") for f in volume.files)  # a finished run is never sent again


def test_the_container_imports_gpu_and_server_without_uv_lock(tmp_path):
    """Modal's container gets only the `fennec_trainer` package, no uv.lock."""
    shutil.copytree(gpu.__file__.removesuffix("/gpu.py"), tmp_path / "fennec_trainer", ignore=shutil.ignore_patterns("__pycache__"))
    in_container = "import modal; modal.is_local = lambda: False"
    subprocess.run([sys.executable, "-c", f"{in_container}; import fennec_trainer.gpu, fennec_trainer.server"], cwd=tmp_path, check=True)
