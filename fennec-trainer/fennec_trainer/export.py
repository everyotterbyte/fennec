"""Reading a Fennec training export (the app spec's "Dictations out"), and
selecting its takes for training, dev and held-out, on the Mac before upload.

Each export holds every dictation the speaker approved for training, so the
latest export is the whole dataset; it is read where it is, never copied.
"""

from __future__ import annotations

import difflib
import hashlib
import io
import json
from pathlib import Path

import soundfile as sf
import soxr

from . import evaluate

SR = 16000  # what training reads
# Each take goes to one slice by a hash of its normalized text, so the same
# words always land in the same slice and a later export never moves a take.
DEV_SHARE, HELDOUT_SHARE = 0.1, 0.1  # dev picks the epoch; held-out only reports the result
NEAR_DUPLICATE = 0.8  # training texts this similar to a dev or held-out text are left out


def validate_name(value: str, label: str) -> None:
    """Names used as directory or file names must stay inside their folder."""
    if (not isinstance(value, str) or not value.strip() or value in (".", "..")
            or any(c in value for c in "/\\\x00\r\n")):
        raise ValueError(f"Invalid {label}: expected a nonempty name without path separators")


def read(folder: Path) -> tuple[list[dict], dict]:
    """The export's takes, each `{id, text, wav}` (16 kHz mono WAV bytes of its
    processed audio), and skip counts. A say-it-again clip is a take of its own,
    its inserted text the reference. The whole export is validated first."""
    folder = folder.expanduser().resolve()
    manifest = json.loads((folder / "manifest.json").read_bytes())
    if (not isinstance(manifest, dict) or type(manifest.get("format")) is not int or manifest["format"] != 1
            or not isinstance(manifest.get("dictations"), list) or not manifest["dictations"]):
        raise ValueError("Expected a nonempty Fennec format-1 training export")
    entries, seen = [], set()
    for parent in manifest["dictations"]:
        if not isinstance(parent, dict) or not isinstance(parent.get("respeaks", []), list):
            raise ValueError("Invalid dictation or respeaks")
        for index, entry in enumerate([parent, *parent.get("respeaks", [])]):
            if not isinstance(entry, dict):
                raise ValueError("Invalid dictation entry")
            if index and entry.get("inserted") == "":
                continue  # said again, but nothing was inserted: no text to learn from
            identifier = parent.get("id") if index == 0 else f"{parent.get('id')}-respeak-{index}"
            validate_name(identifier, "dictation id")
            if identifier in seen:
                raise ValueError(f"Duplicate dictation id: {identifier}")
            seen.add(identifier)
            text = entry.get("inserted") if index else entry.get("final_text")
            if not isinstance(text, str) or not text.strip():
                raise ValueError(f"Missing corrected text for {identifier}")
            relative = entry.get("processed_audio")
            if relative is not None:
                if (not isinstance(relative, str) or Path(relative).is_absolute() or ".." in Path(relative).parts
                        or not relative.startswith("audio/") or not (folder / relative).resolve().is_relative_to(folder)):
                    raise ValueError(f"Unsafe processed_audio path for {identifier}")
                check_wav(folder / relative, relative)
            entries.append((identifier, text, relative))
    takes, skipped = [], {"silent": 0, "no_processed_audio": 0}
    for identifier, text, relative in entries:
        if relative is None:
            skipped["no_processed_audio"] += 1
            continue
        if (wav := load_16k(folder / relative)) is None:
            skipped["silent"] += 1
            continue
        takes.append({"id": identifier, "text": text, "wav": wav})
    return takes, skipped


def check_wav(source, label: str) -> None:
    """A path or file object must hold a nonempty PCM WAV."""
    info = sf.info(source)
    if info.format != "WAV" or info.frames <= 0 or info.subtype not in ("PCM_16", "PCM_24", "PCM_32"):
        raise ValueError(f"Expected a nonempty PCM WAV: {label}")


def load_16k(source) -> bytes | None:
    """A checked WAV (path or file object) as 16 kHz mono WAV bytes, or None
    for digital silence (every sample zero: a disconnected mic)."""
    data, rate = sf.read(source, dtype="float32", always_2d=True)
    return _to_16k(data, rate) if data.any() else None


def _to_16k(data, rate: int) -> bytes:
    """Samples (frames x channels) as 16 kHz mono 16-bit WAV bytes. `soxr`
    band-limits before downsampling; plain linear interpolation let energy
    above the new Nyquist frequency fold back down as false sound (a 10 kHz
    test tone came through at almost full strength)."""
    mono = data.mean(axis=1)
    if rate != SR:
        mono = soxr.resample(mono, rate, SR)
    buf = io.BytesIO()
    sf.write(buf, mono, SR, subtype="PCM_16", format="WAV")
    return buf.getvalue()


def sha256(path: Path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def fingerprint(folder: Path) -> str:
    """The export manifest's SHA256, recorded with each adapter."""
    return sha256(folder.expanduser().resolve() / "manifest.json")


def _slice(text: str) -> str:
    h = int.from_bytes(hashlib.sha256(evaluate.normalize(text).encode()).digest()[:8], "big") / 2**64
    return "dev" if h < DEV_SHARE else "heldout" if h < DEV_SHARE + HELDOUT_SHARE else "train"


def prepare(takes: list[dict]) -> tuple[list[dict], list[dict], list[dict], int]:
    """Training, dev and held-out takes, and how many training takes were left
    out for closely resembling a dev or held-out text, so neither slice is
    scored on words the adapter learned."""
    split = {"train": [], "dev": [], "heldout": []}
    for take in takes:
        split[_slice(take["text"])].append(take)
    evals = [evaluate.normalize(t["text"]) for t in split["dev"] + split["heldout"]]
    train = [t for t in split["train"]
             if not any(difflib.SequenceMatcher(None, evaluate.normalize(t["text"]), e).ratio() >= NEAR_DUPLICATE for e in evals)]
    if not train or not split["dev"] or not split["heldout"]:
        raise ValueError(f"Too few usable takes ({len(takes)}) to fill training, dev and held-out; export more dictations.")
    return train, split["dev"], split["heldout"], len(split["train"]) - len(train)


def select(takes: list[dict], skipped: dict, source: dict) -> tuple[dict, list[dict]]:
    """The `takes.json` training reads (the slices' IDs and texts, where the
    takes came from, the skips) and the takes it lists, in slice order."""
    train, dev, heldout, skipped["near_dev_or_heldout"] = prepare(takes)
    selection = {"export": source, "skipped": skipped,
                 **{k: [{"id": t["id"], "text": t["text"]} for t in rows]
                    for k, rows in (("train", train), ("dev", dev), ("heldout", heldout))}}
    return selection, train + dev + heldout
