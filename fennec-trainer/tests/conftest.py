import io
import json
from contextlib import contextmanager
from types import SimpleNamespace

import modal
import numpy as np
import pytest
import soundfile as sf

from fennec_trainer import gpu, models

WORDS = ("apple river window candle garden pencil orange silver mountain basket violin harbor meadow lantern "
         "copper thunder pillow saddle marble falcon").split()


def distinct_texts(n):
    """Texts no two of which are near-duplicates."""
    return [" ".join(WORDS[(i * k) % len(WORDS)] for k in (1, 3, 7)) + f" {i}" * 3 for i in range(n)]


def write_export(root, dictations):
    """A Fennec training export: one dictation per dict, each with `text`, and
    optionally `silent` (digital silence), `processed: False` or `respeaks`
    (a list of inserted texts)."""
    (root / "audio").mkdir(parents=True)
    entries, n = [], 0

    def clip(silent=False, processed=True):
        nonlocal n
        n += 1
        level = 0.0 if silent else 0.1 + n / 10000  # distinct audio per take
        sf.write(root / f"audio/{n}.wav", np.full(4800, level), 48000, subtype="PCM_16")
        files = {"audio": f"audio/{n}.wav"}
        if processed:
            sf.write(root / f"audio/{n}.processed.wav", np.full(3200, level), 48000, subtype="PCM_16")
            files["processed_audio"] = f"audio/{n}.processed.wav"
        return files

    for i, d in enumerate(dictations):
        entries.append({"id": f"d{i}", "created_at": "2026-10-23T11:00:00Z", "device": {"uid": "mic", "name": "Mic"},
                        "final_text": d["text"], "transcriptions": [],
                        **clip(d.get("silent", False), d.get("processed", True)),
                        "respeaks": [{"inserted": r, "selection": "", "transcriptions": [], **clip()} for r in d.get("respeaks", [])]})
    (root / "manifest.json").write_text(json.dumps({"format": 1, "dictations": entries}))
    return root


class FakeVolume:
    def __init__(self):
        self.files: dict[str, bytes] = {}

    @contextmanager
    def batch_upload(self, force=False):
        files = self.files

        class Batch:
            def put_file(self, src, dst):
                files[dst] = src.getvalue() if isinstance(src, io.BytesIO) else src.read_bytes()

        yield Batch()

    def listdir(self, path, recursive=False):
        found = [f for f in self.files if f.startswith(path + "/")]
        if not found:
            raise modal.exception.NotFoundError(path)
        return [SimpleNamespace(path=f, type=gpu.FileEntryType.FILE) for f in found]

    def read_file_into_fileobj(self, path, fileobj):
        fileobj.write(self.files[path])

    def read_file(self, path):
        if path not in self.files:
            raise FileNotFoundError(path)
        yield self.files[path][:7]
        yield self.files[path][7:]


@pytest.fixture()
def volume(monkeypatch, tmp_path):
    v = FakeVolume()
    monkeypatch.setattr(gpu, "volume", v)
    monkeypatch.setattr(models, "MODELS_DIR", tmp_path / "home")  # never touch real adapters
    monkeypatch.setattr(gpu.app, "run", lambda **kw: pytest.fail("no Modal app may run in tests"))
    return v
