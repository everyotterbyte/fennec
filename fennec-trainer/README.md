# fennec-trainer

Trains a speech model on your own voice for
[Fennec](../fennec-mac/), a macOS dictation app
for people existing dictation apps serve badly ([core.md](../core.md)).

Fennec exports the dictations you corrected. This CLI fine-tunes Whisper or
Voxtral on them with LoRA on a rented GPU, scores the result on dictations it
never trained on, and packages it as a `.fennecmodel` that Fennec imports.

## Train a model of your voice

Install [uv](https://docs.astral.sh/uv/), then from `fennec-trainer/`:

```sh
uv sync
uvx modal setup        # once: log in to Modal, then add a payment method in its billing settings
# In Fennec: Train your own model → Export, then:
uv run fennec-train whisper-large-v3-turbo ~/Documents/'Fennec export 2026-11-03' --name v1
```

Each export holds every dictation you approved for training, so always train
on the latest one. `fennec-train` sets aside about a tenth of the dictations
to pick the best epoch and another tenth to report the result, prints both
scores beside the base model's, and packages the adapter. Dictations longer
than 30 seconds are cut at pauses for Whisper. Then import the package it
prints, from `~/fennec-trainer/fennec/`, in Fennec. If no epoch beat the base
model, nothing is saved or packaged.

Bases: `whisper-large-v3-turbo`, `whisper-large-v3` and `voxtral-mini-3b`.
Run with `--trial-steps 5` first to see speed and memory without saving
anything. The [fine-tuning spec](docs/fine-tuning.md) has the details.

Training runs on a Modal A100 80 GB, billed per second ($2.50/h, checked
2026-10-15). If the terminal closes, the run continues; the same command later
fetches the result and packages it. Rerunning it after any interruption never
trains a finished adapter again, and an existing package is never overwritten.
For a newer export, pick a new name.
The Modal volume `fennec-trainer` keeps the uploaded audio and the base models;
`uvx modal volume rm fennec-trainer` deletes it.

A self-hosted Fennec server trains through the same code, deployed as a
Modal app of its own with `python -m fennec_trainer.deploy --app NAME`
([the server interface](docs/fine-tuning.md#the-server-interface)). To run
it with the server and the Mac app together, deploy a dev instance with that
command, put its URL and secret in fennec-server's `.env`, and run the app's
Train scenario with `--real-trainer`
([fennec-server's README](../fennec-server/README.md#with-the-mac-app-and-the-trainer)).

## Data

Adapters (`finetunes/`), packages (`fennec/`) and the whisper.cpp bases they
are merged into (`whispercpp/`) live outside the repo, in `~/fennec-trainer`
unless `FENNEC_TRAINER_HOME` says otherwise. Your dictations stay in Fennec's export
folder; the selected audio is uploaded to Modal for each run.

## Develop

```sh
uv run pytest
uv run ruff check
```

Tests read small synthetic Fennec exports and use a fake Modal volume; they
need no keys, models or network. The tests of model inputs also need the GPU
side's packages: `uv run --extra train pytest`. [AGENTS.md](AGENTS.md) has the
code map and the rules.
