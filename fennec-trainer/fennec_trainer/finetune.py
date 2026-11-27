"""Fine-tuning (docs/fine-tuning.md): LoRA adapters for Whisper and Voxtral,
trained on the speaker's exported dictations on a rented NVIDIA GPU (`train`
runs there; gpu.py sends it the data). A slice of the dictations picks the
best epoch (dev) and another reports the result (held-out).

The adapter and a manifest (data, settings, dev WER per epoch, held-out WER)
are saved to finetunes/<base model>/<name>/.
"""

from __future__ import annotations

import contextlib
import fnmatch
import json
import math
import random
import threading
import time
from pathlib import Path

import jiwer

from . import align, evaluate, models

DEVICE = "cuda"  # training runs only on Modal's NVIDIA GPU


BASE_FILES = ["*.json", "*.txt", "*.tiktoken", "*.jinja", "model*.safetensors"]  # not Voxtral's duplicate consolidated.safetensors


def _downloaded(files: list[tuple[Path, Path, int]]) -> int:
    """Bytes of a download so far: each (finished file, its partial in the Hub's cache, size) counted
    once, as the finished file or else its partial, at most its size. Nothing else in the folder counts
    (the Hub's bookkeeping, partials of other files or other revisions)."""
    def size(f: Path) -> int:
        try:
            return f.stat().st_size
        except OSError:  # not there yet, or moved into place meanwhile
            return 0

    return sum(min(size(done) or size(partial), full) for done, partial, full in files)


@contextlib.contextmanager
def _watching(measure, report, every: float = 2.0):
    """While the block runs, `report(measure())` every `every` seconds: a download's progress without
    hooking into the downloader. A failing report or measure never stops the download."""
    stop = threading.Event()

    def watch():
        while not stop.wait(every):
            try:
                report(measure())
            except Exception as exc:  # a progress report is best-effort; named only
                print(f"download progress not reported: {type(exc).__name__}")

    thread = threading.Thread(target=watch, daemon=True)
    thread.start()
    try:
        yield
    finally:
        stop.set()
        thread.join(timeout=10)


def ensure_base(base: str, progress=lambda phase, **numbers: None) -> str:
    """Download the base model into models/hf/ if missing; return its revision.
    REVISION is written last, so an interrupted download resumes. While it
    downloads, `progress("base", done=bytes, total=bytes)` follows it."""
    d = models.base_dir(base)
    if not (d / "REVISION").exists():
        from huggingface_hub import HfApi, snapshot_download
        from huggingface_hub._local_folder import get_local_download_paths

        repo = models.BASES[base]["repo"]
        info = HfApi().model_info(repo, files_metadata=True)
        d.mkdir(parents=True, exist_ok=True)
        # Where the Hub puts each chosen file and, while it downloads, its partial (named by its etag:
        # the LFS sha256, or the git blob ID).
        files = [(paths.file_path, paths.incomplete_path(f.lfs.sha256 if f.lfs else f.blob_id), f.size or 0)
                 for f in info.siblings or [] if any(fnmatch.fnmatch(f.rfilename, p) for p in BASE_FILES)
                 for paths in [get_local_download_paths(d, f.rfilename)]]
        total = sum(full for _, _, full in files)
        with _watching(lambda: _downloaded(files), lambda done: progress("base", done=done, total=total)):
            snapshot_download(repo, revision=info.sha, local_dir=d, allow_patterns=BASE_FILES)
        (d / "REVISION").write_text(info.sha + "\n")
    return (d / "REVISION").read_text().strip()


def _train_inputs(entry: dict, processor, samples, text: str):
    """One take's model inputs with labels: the transcription request, then the
    reference text, with the loss on the text only."""
    import torch

    inputs = models.hf_inputs(entry, processor, samples)
    tok = processor.tokenizer
    if entry["family"] == "whisper":
        ids = tok(text).input_ids  # starts with the prefix tokens set in train()
        start = tok.convert_tokens_to_ids("<|startoftranscript|>")
        inputs["labels"] = torch.tensor([ids[1:] if ids[0] == start else ids])  # the model prepends the start token itself
        return inputs
    target = torch.tensor([tok.encode(text, add_special_tokens=False) + [tok.eos_token_id]])
    prompt = inputs["input_ids"]
    inputs["input_ids"] = torch.cat([prompt, target], 1)
    inputs["attention_mask"] = torch.ones_like(inputs["input_ids"])
    inputs["labels"] = torch.cat([torch.full_like(prompt, -100), target], 1)
    return inputs


def _split_long(rows: list[dict], log, progress=lambda phase, **numbers: None) -> tuple[list[dict], dict[str, list[dict]], int]:
    """Whisper training rows with every take over 30 seconds cut into pieces,
    the pieces by take, and how many takes had no safe cut and were left out.
    `progress` follows it: loading the aligner, then each long take cut."""
    long = [r for r in rows if len(r["samples"]) > align.WINDOW]
    if not long:
        return rows, {}, 0
    log(f"splitting {len(long)} takes over 30 seconds at pauses…")
    progress("preparing", part="aligner")
    aligner, pieces = align.load(), {}
    for i, row in enumerate(long):
        progress("preparing", part="cutting", done=i, total=len(long))
        try:
            pieces[row["id"]] = align.split(aligner, row["samples"], row["text"])
        except ValueError as exc:
            log(f"  take {row['id']} left out: {exc}")
    progress("preparing", part="cutting", done=len(long), total=len(long))
    log(f"  {len(pieces)} split into {sum(len(p) for p in pieces.values())} pieces; {len(long) - len(pieces)} left out")
    result = []
    for row in rows:
        if len(row["samples"]) <= align.WINDOW:
            result.append(row)
        elif row["id"] in pieces:
            parts = pieces[row["id"]]
            cuts = [round(p["start"] * align.SR) for p in parts] + [len(row["samples"])]
            if " ".join(p["text"] for p in parts).split() != row["text"].split() or cuts[0] != 0 or any(
                    not 0 < b - a <= align.WINDOW for a, b in zip(cuts, cuts[1:])):
                raise ValueError(f"The pieces of take {row['id']} don't keep all its audio and words.")
            result += [{**row, "samples": row["samples"][a:b], "text": p["text"]} for p, a, b in zip(parts, cuts, cuts[1:])]
    return result, pieces, len(long) - len(pieces)


def _wer(entry: dict, model, processor, dev: list[dict], tick=lambda: None) -> float:
    """Corpus WER on `dev`; `tick()` after each take."""
    model.eval()
    refs = [evaluate.normalize(ex["text"]) for ex in dev]
    hyps = []
    for ex in dev:
        hyps.append(evaluate.normalize(models.hf_transcribe(entry, model, processor, ex["samples"])))
        tick()
    model.train()
    return jiwer.wer(refs, hyps)  # corpus WER: all edits over all words, not a mean of per-take scores


def train(base: str, name: str, data: Path, *, epochs: int = 8, batch_size: int = 4, lr: float = 1e-4,
          rank: int = 32, patience: int = 2, trial_steps: int = 0, seed: int = 0, log=print, progress=None) -> dict:
    """Train a LoRA adapter on the NVIDIA GPU this runs on, from the takes gpu.py
    put in `data` (takes.json and a WAV per take), and return its manifest. With
    `trial_steps`, run only that many optimizer steps, measure speed and memory,
    and save nothing. `progress(phase, **numbers)` says what it is doing:
    "base" (getting the base model, with done and total bytes while it
    downloads), "preparing" (with part: "reading" the takes, loading the
    "aligner", "cutting" long takes, loading the "model", the training
    "examples"; done and total where they count), "scoring" (the base model, with done and total takes),
    "training" (with epoch, epochs, step, steps, loss, after each update) and
    "evaluating" (an epoch, with done and total takes and split: "dev", then
    "heldout" when it is the best yet);
    `steps` is the most there can be, if no early stop comes. It is called
    often: the caller throttles what it keeps."""
    import soundfile as sf
    import torch
    from peft import LoraConfig, get_peft_model

    progress = progress or (lambda phase, **numbers: None)
    entry = models.BASES[base]
    family = entry["family"]
    progress("base")
    revision = ensure_base(base, progress)  # first, so the step list's order is the work's: a first run downloads GB here
    out_dir = models.adapter_dir(base, name)
    selection = json.loads((data / "takes.json").read_text())
    every = [(k, t) for k in ("train", "dev", "heldout") for t in selection[k]]
    rows = {"train": [], "dev": [], "heldout": []}
    for i, (k, t) in enumerate(every):
        progress("preparing", part="reading", done=i, total=len(every))
        rows[k].append({**t, "samples": sf.read(data / f"{t['id']}.wav", dtype="float32")[0]})
    train_rows, dev_rows, heldout_rows = rows["train"], rows["dev"], rows["heldout"]
    skipped, pieces = selection["skipped"], {}
    if family == "whisper":
        train_rows, pieces, skipped["long_unsplittable"] = _split_long(train_rows, log, progress)
        if not train_rows:
            raise ValueError("No training takes left after leaving out long ones that couldn't be split.")

    random.seed(seed)
    torch.manual_seed(seed)
    progress("preparing", part="model")  # from the base cache onto the GPU
    processor_cls, model_cls = models.hf_classes(entry)
    processor = processor_cls.from_pretrained(models.base_dir(base))
    # bfloat16 base weights (half the memory); peft keeps the LoRA weights in float32.
    model = model_cls.from_pretrained(models.base_dir(base), dtype=torch.bfloat16)
    model.config.use_cache = False
    model.gradient_checkpointing_enable(gradient_checkpointing_kwargs={"use_reentrant": False})
    model = get_peft_model(model, LoraConfig(r=rank, lora_alpha=2 * rank, lora_dropout=0.05, target_modules=entry["targets"]))
    model.to(DEVICE).train()
    trainable = sum(p.numel() for p in model.parameters() if p.requires_grad)
    kept = {r["id"] for r in train_rows}  # not the long takes left out
    source = [r for r in rows["train"] if r["id"] in kept]
    log(f"{len(source)} training takes → {len(train_rows)} examples, {len(dev_rows)} dev, {len(heldout_rows)} held-out; "
        f"skipped {skipped}; {trainable / 1e6:.1f}M trainable parameters")
    if family == "whisper":
        processor.tokenizer.set_prefix_tokens(language="en", task="transcribe", predict_timestamps=False)
    for i, row in enumerate(train_rows, 1):
        row["inputs"] = _train_inputs(entry, processor, row["samples"], row["text"])
        progress("preparing", part="examples", done=i, total=len(train_rows))

    optimizer = torch.optim.AdamW([p for p in model.parameters() if p.requires_grad], lr=lr)
    manifest = {"name": name, "base": base, "base_repo": entry["repo"], "base_revision": revision,
                "export": selection["export"], "skipped": skipped,
                "train_ids": [r["id"] for r in source], "dev_ids": [r["id"] for r in dev_rows],
                "heldout_ids": [r["id"] for r in heldout_rows], "pieces": pieces,
                "train_takes": len(source), "train_examples": len(train_rows),
                "train_audio_minutes": round(sum(len(r["samples"]) for r in source) / 16000 / 60, 1),
                "settings": {"epochs": epochs, "batch_size": batch_size, "lr": lr, "rank": rank, "alpha": 2 * rank,
                             "base_dtype": "bfloat16", "micro_batch": 1, "dropout": 0.05, "targets": entry["targets"],
                             "patience": patience, "seed": seed, "device": torch.cuda.get_device_name()},
                "dev_wer": {}, "heldout_wer": {}, "created_at": models.now_iso()}

    def batches():
        order = train_rows[:]
        random.shuffle(order)
        for i in range(0, len(order), batch_size):
            yield order[i:i + batch_size]

    def step(batch) -> float:
        """One update over `batch`, one take at a time (gradients accumulate),
        so memory holds a single take's activations."""
        total = 0.0
        for r in batch:
            loss = model(**r["inputs"].to(DEVICE, torch.bfloat16)).loss / len(batch)
            loss.backward()
            total += loss.item()
        optimizer.step()
        optimizer.zero_grad()
        return total

    if trial_steps:
        t0, done = time.monotonic(), 0
        for n, batch in enumerate(batches()):
            if n >= trial_steps:
                break
            loss = step(batch)
            done += len(batch)
            log(f"  step {n + 1}/{trial_steps}: loss {loss:.3f}")
        seconds = time.monotonic() - t0
        manifest["trial"] = {"steps": trial_steps, "takes": done, "seconds_per_take": round(seconds / done, 2),
                             "epoch_minutes": round(seconds / done * len(train_rows) / 60, 1),
                             "gpu_memory_gb": round(torch.cuda.max_memory_allocated() / 1e9, 1)}
        return manifest

    def counter(phase: str, total: int, split: str | None = None, **numbers):
        """A tick that reports one more take of `total` scored in `phase`, of `split` (dev or heldout)."""
        done = [0]

        def tick():
            done[0] += 1
            progress(phase, done=done[0], total=total, split=split, **numbers)
        progress(phase, done=0, total=total, split=split, **numbers)
        return tick

    tick = counter("scoring", len(dev_rows) + len(heldout_rows))
    log(f"scoring the base model on {len(dev_rows)} dev and {len(heldout_rows)} held-out takes…")
    best, best_epoch, waited = _wer(entry, model, processor, dev_rows, tick), 0, 0
    manifest["dev_wer"]["0"] = round(best, 4)
    manifest["heldout_wer"]["base"] = round(_wer(entry, model, processor, heldout_rows, tick), 4)
    log(f"epoch 0 (base): dev WER {best * 100:.1f}%, held-out WER {manifest['heldout_wer']['base'] * 100:.1f}%")
    steps, updates = epochs * math.ceil(len(train_rows) / batch_size), 0
    out_dir.mkdir(parents=True)  # claims the name (never an existing one); released again if the run fails before saving anything
    try:
        for epoch in range(1, epochs + 1):
            t0, losses, done = time.monotonic(), [], 0
            progress("training", epoch=epoch, epochs=epochs, step=updates, steps=steps)
            for n, batch in enumerate(batches(), 1):
                losses.append(step(batch))
                done += len(batch)
                updates += 1
                progress("training", epoch=epoch, epochs=epochs, step=updates, steps=steps, loss=losses[-1])
                if n % 10 == 0:
                    per_take = (time.monotonic() - t0) / done
                    log(f"  epoch {epoch}: {done}/{len(train_rows)} takes, loss {sum(losses[-10:]) / 10:.3f}, "
                        f"{per_take:.1f} s/take, ~{per_take * (len(train_rows) - done) / 60:.0f} min left in this epoch")
            tick = counter("evaluating", len(dev_rows), "dev", epoch=epoch, epochs=epochs)
            log(f"  epoch {epoch}: scoring {len(dev_rows)} dev takes…")
            wer = _wer(entry, model, processor, dev_rows, tick)
            manifest["dev_wer"][str(epoch)] = round(wer, 4)
            log(f"epoch {epoch}: loss {sum(losses) / len(losses):.3f}, dev WER {wer * 100:.1f}% ({(time.monotonic() - t0) / 60:.1f} min)")
            if wer < best:
                best, best_epoch, waited = wer, epoch, 0
                model.save_pretrained(out_dir)
                # Scored for the adapter just saved, never used to choose it.
                tick = counter("evaluating", len(heldout_rows), "heldout", epoch=epoch, epochs=epochs)
                manifest["heldout_wer"]["adapter"] = round(_wer(entry, model, processor, heldout_rows, tick), 4)
            else:
                waited += 1
                if waited >= patience:
                    break
    except BaseException:
        if not any(out_dir.iterdir()):
            out_dir.rmdir()
        raise
    manifest.update(best_epoch=best_epoch, best_dev_wer=round(best, 4), finished_at=models.now_iso())
    if best_epoch == 0:
        manifest["note"] = "no epoch beat the base model on dev; no adapter saved"
    (out_dir / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    return manifest

