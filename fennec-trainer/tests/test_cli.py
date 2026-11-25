"""The `fennec-train` command (fennec_trainer/cli.py, docs/fine-tuning.md)
against a fake Modal volume: the export is read and split before anything is
uploaded, and when a run is packaged."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from fennec_trainer import cli, export, gpu, models, package

from .conftest import write_export


def test_too_few_takes_are_refused_before_anything_is_uploaded(tmp_path, volume, capsys):
    root = write_export(tmp_path / "export", [{"text": "Just one dictation."}])
    assert cli.main(["whisper-large-v3-turbo", str(root), "--name", "v1"]) == 1
    assert "Too few usable takes" in capsys.readouterr().out
    assert volume.files == {}


SCORES = {"best_epoch": 2, "best_dev_wer": 0.08, "dev_wer": {"0": 0.12}, "heldout_wer": {"base": 0.13, "adapter": 0.09}}


@pytest.mark.parametrize("manifest, options, says", [
    ({"trial": {"seconds_per_take": 0.8, "epoch_minutes": 2.1, "gpu_memory_gb": 11.5}, "train_examples": 159},
     ["--trial-steps", "5"], "Nothing saved"),
    ({"best_epoch": 0, "dev_wer": {"0": 0.12}}, [], "nothing packaged"),
])
def test_a_trial_or_a_run_that_beat_no_epoch_packages_nothing(volume, monkeypatch, capsys, manifest, options, says):
    calls = []
    monkeypatch.setattr(gpu, "train", lambda *args, **kw: calls.append((args, kw)) or manifest)
    monkeypatch.setattr(package, "export_fennec", lambda *args: pytest.fail("nothing may be packaged"))
    assert cli.main(["whisper-large-v3-turbo", "~/export", "--name", "v1", *options]) == 0
    assert says in capsys.readouterr().out
    assert calls == [((Path("~/export"), "whisper-large-v3-turbo", "v1"), {"trial_steps": 5 if options else 0})]


def test_the_command_has_no_subcommands():
    with pytest.raises(SystemExit):
        cli.main(["finetune", "whisper-large-v3-turbo", "export", "--name", "v1"])


def _trained(base, root):
    """An adapter named v1, trained on the export in `root`, already downloaded."""
    adapter = models.adapter_dir(base, "v1")
    adapter.mkdir(parents=True)
    (adapter / "manifest.json").write_text(json.dumps({**SCORES, "export": {"manifest_sha256": export.fingerprint(root)}}))


def test_an_adapter_already_here_is_packaged_without_training_or_uploading(tmp_path, volume, monkeypatch, capsys):
    root = write_export(tmp_path / "export", [{"text": "One dictation."}])
    _trained("whisper-large-v3-turbo", root)
    fennecmodel, calls = models.MODELS_DIR / "fennec/whisper-large-v3-turbo-v1.fennecmodel", []
    monkeypatch.setattr(package, "export_fennec", lambda *args: calls.append(args) or fennecmodel)
    assert cli.main(["whisper-large-v3-turbo", str(root), "--name", "v1"]) == 0
    out = capsys.readouterr().out
    assert "already trained" in out and "Held-out WER 9.0% (base 13.0%)" in out and f"Exported {fennecmodel}" in out
    assert calls == [("whisper-large-v3-turbo", "v1")]
    assert volume.files == {}


def test_a_name_trained_on_another_export_is_refused(tmp_path, volume, monkeypatch, capsys):
    _trained("whisper-large-v3-turbo", write_export(tmp_path / "october", [{"text": "One dictation."}]))
    newer = write_export(tmp_path / "november", [{"text": "One dictation."}, {"text": "And another."}])
    monkeypatch.setattr(package, "export_fennec", lambda *args: pytest.fail("the old adapter must not be packaged"))
    assert cli.main(["whisper-large-v3-turbo", str(newer), "--name", "v1"]) == 1
    assert "trained on another export" in capsys.readouterr().out
    assert volume.files == {}


def test_an_existing_package_is_refused_before_anything_is_uploaded(tmp_path, volume, capsys):
    root = write_export(tmp_path / "export", [{"text": "One dictation."}])
    _trained("voxtral-mini-3b", root)
    (models.MODELS_DIR / "fennec/voxtral-mini-3b-v1.fennecmodel").mkdir(parents=True)
    assert cli.main(["voxtral-mini-3b", str(root), "--name", "v1"]) == 1
    assert "never overwritten" in capsys.readouterr().out
    assert volume.files == {}
