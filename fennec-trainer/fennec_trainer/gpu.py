"""Training and the Voxtral export, on a rented NVIDIA GPU (Modal;
docs/fine-tuning.md).

The export is read and the takes are selected on this Mac first. Then the
16 kHz audio of the training, dev and held-out takes and a `takes.json` go to
the Modal volume `fennec-trainer`, which also caches base models between runs.
The adapter and manifest come back to finetunes/. If the connection drops, the
job keeps running; the same command later fetches its result.
"""

from __future__ import annotations

import io
import json
import shutil
import tempfile
from pathlib import Path

import modal
from modal.volume import FileEntryType

from . import export, finetune, models

GPU = "A100-80GB"
REMOTE = Path("/vol")  # the volume's mount point: data/ (each run's takes) and models/
app = modal.App("fennec-trainer")
volume = modal.Volume.from_name("fennec-trainer", create_if_missing=True)
# uv.lock's versions, with the GPU side's packages. The project files are read
# only when the image is built on this Mac; the container gets just `fennec_trainer`.
base_image = modal.Image.debian_slim(python_version="3.12").uv_sync(str(Path(__file__).parents[1]), extras=["train"])
image = base_image.add_local_python_source("fennec_trainer")

# Pinned to the version linked into Fennec. The merge/conversion runs remotely
# so a 16 GB Mac never needs to hold the full checkpoint in memory.
TRANSCRIBE_REVISION = "4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b"
export_image = (base_image.apt_install("git", "cmake", "g++", "make")
                .uv_pip_install("gguf==0.19.0", "librosa==0.11.0")
                .run_commands(
                    "git clone https://github.com/handy-computer/transcribe.cpp.git /opt/transcribe",
                    f"git -C /opt/transcribe checkout {TRANSCRIBE_REVISION}",
                    "cmake -S /opt/transcribe -B /opt/transcribe/build -DCMAKE_BUILD_TYPE=Release "
                    "-DTRANSCRIBE_BUILD_TESTS=OFF -DTRANSCRIBE_BUILD_TOOLS=ON -DTRANSCRIBE_BUILD_EXAMPLES=OFF",
                    "cmake --build /opt/transcribe/build --target transcribe-quantize -j4")
                .add_local_python_source("fennec_trainer"))


@app.function(image=export_image, cpu=4, memory=32768, volumes={REMOTE: volume}, timeout=3600,
              single_use_containers=True)
def _export_voxtral(name: str) -> dict:
    import subprocess

    import torch
    from peft import PeftModel

    models.MODELS_DIR = REMOTE / "models"
    base = "voxtral-mini-3b"
    adapter = models.adapter_dir(base, name)
    trained = json.loads((adapter / "manifest.json").read_text())
    revision = finetune.ensure_base(base)
    if trained["base_revision"] != revision:
        raise ValueError("The adapter and export base have different model revisions.")
    package = models.package_dir(base, name)
    adapter_digest = export.sha256(adapter / "adapter_model.safetensors")
    if package.exists():
        manifest = json.loads((package / "manifest.json").read_text())
        if manifest["training"]["adapter_sha256"] != adapter_digest:
            raise ValueError("The existing export belongs to different adapter weights; use a new adapter name.")
        if _unverified(package, manifest["files"]):
            raise ValueError("The remote export failed size or SHA256 verification.")
        return manifest
    stage = package.with_name(package.name + ".partial")
    shutil.rmtree(stage, ignore_errors=True)
    stage.mkdir(parents=True)
    try:
        with tempfile.TemporaryDirectory() as tmp:
            merged = Path(tmp) / "merged"
            _, model_cls = models.hf_classes(models.BASES[base])
            model = model_cls.from_pretrained(models.base_dir(base), dtype=torch.bfloat16)
            model = PeftModel.from_pretrained(model, adapter)
            # Includes the adapted audio encoder AND language decoder.
            model.merge_and_unload(safe_merge=True).save_pretrained(merged, save_original_format=True, max_shard_size="5GB")
            # The converter consumes upstream (Transformers 4) names/config.
            # Transformers 5 restores checkpoint names when saving, but writes
            # a newer config schema. Retain the exact original architecture,
            # frontend and tokenizer instead of reserializing those assets.
            for filename in ("config.json", "preprocessor_config.json", "tekken.json"):
                shutil.copyfile(models.base_dir(base) / filename, merged / filename)
            del model
            import gc
            gc.collect()
            reference = Path(tmp) / "model-BF16.gguf"
            subprocess.run(["python", "/opt/transcribe/scripts/convert-voxtral.py", str(merged), str(reference),
                            "--repo-id", trained["base_repo"], "--variant", "voxtral-mini-3b-2507"], check=True)
            target = stage / "model.gguf"
            subprocess.run(["/opt/transcribe/build/bin/transcribe-quantize", str(reference), str(target),
                            "--quant", "Q4_K_M"], check=True)
        manifest = {"format": 1, "name": f"Voxtral Mini 3B {name} Q4_K_M",
                    "base": "mistralai/Voxtral-Mini-3B-2507", "runtime": "transcribe.cpp",
                    "files": [{"path": "model.gguf", "bytes": target.stat().st_size, "sha256": export.sha256(target)}],
                    "trained_on": [Path(trained["export"]["path"]).name], "heldout_wer": None, "created_at": models.now_iso(),
                    "training": {"adapter": name, "base_revision": revision, "quantization": "Q4_K_M",
                                 "adapter_sha256": adapter_digest,
                                 "converter_revision": TRANSCRIBE_REVISION}}
        (stage / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        stage.rename(package)
        return manifest
    finally:
        volume.commit()


def export_voxtral(name: str) -> Path:
    export.validate_name(name, "adapter name")
    base = "voxtral-mini-3b"
    adapter = models.adapter_dir(base, name)
    if not (adapter / "manifest.json").is_file():
        raise ValueError(f"No adapter at {adapter}")
    package = models.package_dir(base, name)
    if package.exists():
        raise ValueError(f"{package} already exists; exports are never overwritten.")
    remote_adapter = adapter.relative_to(models.MODELS_DIR).as_posix()
    with volume.batch_upload(force=True) as batch:
        for filename in ("adapter_model.safetensors", "adapter_config.json", "manifest.json"):
            batch.put_file(adapter / filename, "models/" + remote_adapter + "/" + filename)
    with modal.enable_output(), app.run(detach=True):
        _export_voxtral.remote(name)
    _download("models/" + package.relative_to(models.MODELS_DIR).as_posix(), package)
    return package


# One container per run, gone when it returns: a warm GPU is billed even when idle.
@app.function(image=image, gpu=GPU, volumes={REMOTE: volume}, timeout=4 * 3600, single_use_containers=True)
def _train(base: str, name: str, options: dict) -> dict:
    models.MODELS_DIR = REMOTE / "models"
    try:
        return finetune.train(base, name, REMOTE / "data" / f"{base}-{name}", **options)
    finally:
        volume.commit()


def train(folder: Path, base: str, name: str, *, log=print, **options) -> dict:
    """Train on the export in `folder`, after reading and checking it here. An
    adapter already here, trained on this export, is returned as it is."""
    export.validate_name(name, "adapter name")
    local_dir = models.adapter_dir(base, name)
    remote_dir = "models/" + local_dir.relative_to(models.MODELS_DIR).as_posix()
    trial = options.get("trial_steps")
    if not trial:
        done = [] if local_dir.exists() else _remote_files(remote_dir)
        if done:
            if f"{remote_dir}/manifest.json" not in done:
                raise ValueError(f"'{name}' is still training on Modal, or was interrupted (https://modal.com/apps). "
                                 "Run this again when it has finished, or pick a new name.")
            log(f"'{name}' already finished on Modal; downloading it.")
            _download(remote_dir, local_dir)
        if local_dir.exists():
            manifest = json.loads((local_dir / "manifest.json").read_text())
            if manifest["export"]["manifest_sha256"] != export.fingerprint(folder):
                raise ValueError(f"'{name}' was trained on another export; pick a new name to train on this one.")
            log(f"'{name}' is already trained: {local_dir}")
            return manifest
    takes, skipped = export.read(folder)
    train_rows, dev_rows, heldout_rows, skipped["near_dev_or_heldout"] = export.prepare(takes)
    log(f"uploading the audio of {len(train_rows)} training, {len(dev_rows)} dev and {len(heldout_rows)} held-out takes…")
    selection = {"export": {"path": str(folder.expanduser().resolve()), "manifest_sha256": export.fingerprint(folder)},
                 "skipped": skipped, **{k: [{"id": t["id"], "text": t["text"]} for t in rows]
                                         for k, rows in (("train", train_rows), ("dev", dev_rows), ("heldout", heldout_rows))}}
    with volume.batch_upload(force=True) as batch:
        batch.put_file(io.BytesIO(json.dumps(selection).encode()), f"data/{base}-{name}/takes.json")
        for take in train_rows + dev_rows + heldout_rows:
            batch.put_file(io.BytesIO(take["wav"]), f"data/{base}-{name}/{take['id']}.wav")
    log(f"training on a Modal {GPU}; it keeps running if this terminal closes (rerun this command to fetch the result)")
    with modal.enable_output(), app.run(detach=True):
        manifest = _train.remote(base, name, options)
    return manifest if trial else _download(remote_dir, local_dir)


def _remote_files(remote_dir: str) -> list[str]:
    try:
        return [e.path.lstrip("/") for e in volume.listdir(remote_dir, recursive=True) if e.type == FileEntryType.FILE]
    except modal.exception.NotFoundError:
        return []


def _download(remote_dir: str, local_dir: Path) -> dict:
    """An adapter or package folder and its manifest. Into a .partial folder
    first, so an interrupted or corrupt download never looks finished."""
    partial = local_dir.with_name(local_dir.name + ".partial")
    shutil.rmtree(partial, ignore_errors=True)
    for f in _remote_files(remote_dir):
        dest = partial / Path(f).relative_to(remote_dir)
        dest.parent.mkdir(parents=True, exist_ok=True)
        with open(dest, "wb") as out:
            for chunk in volume.read_file(f):
                out.write(chunk)
    manifest = json.loads((partial / "manifest.json").read_text())
    # A package lists its files' sizes and SHA256; an adapter doesn't.
    if failed := _unverified(partial, manifest.get("files", [])):
        raise ValueError(f"{failed} failed size or SHA256 verification; run the command again.")
    partial.rename(local_dir)
    return manifest


def _unverified(folder: Path, files: list[dict]) -> str | None:
    """The first of a package's `files` whose size or SHA256 in `folder` doesn't match its manifest, if any."""
    return next((info["path"] for info in files if (folder / info["path"]).stat().st_size != info["bytes"]
                 or export.sha256(folder / info["path"]) != info["sha256"]), None)
