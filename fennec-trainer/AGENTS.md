# AGENTS.md

Guidance for coding agents working on fennec-trainer, the CLI that trains a
model of the speaker's voice for [Fennec](../fennec-mac/).

Read [core.md](../core.md) and the repository's [AGENTS.md](../AGENTS.md)
first. core.md is the core truth and wins over this file, the spec and the
docs; where work would contradict it, stop and ask.

Run every `uv` command from this folder, `fennec-trainer/`. `uv run pytest`
and `uv run ruff check` run offline; CI runs them on every pull request that
touches this folder. The tests of model inputs also need the `train` extra
(`uv run --extra train pytest`). Read the [fine-tuning spec](docs/fine-tuning.md)
before changing a command, and keep it in sync.

It talks to the app only through formats the
[app spec](../fennec-mac/docs/spec.md#exchange-with-fennec-trainer)
owns: the app's training export comes in and a `.fennecmodel` package goes
out, through the one command, `fennec-train`. A Fennec server trains through
the same code over HTTPS: the
[server interface](docs/fine-tuning.md#the-server-interface), which this
project owns, deployed as a Modal app.

## Code map

A `uv` project (`pyproject.toml`, `uv.lock`, `tests/`), with code in `fennec_trainer/`.
Training runs only on Modal: the Mac reads the export, selects the takes and
uploads them; the `train` extra (torch, transformers, peft, mistral-common) is
what the container runs, at `uv.lock`'s versions.

- `cli.py`: the command: trains, then packages.
- `export.py`: reads and validates a Fennec training export in place,
  converts each take to 16 kHz mono in memory, and splits the takes into
  train, dev and held-out (on the Mac, or in the server interface's container).
- `evaluate.py`: text normalization for scoring.
- `models.py`: the three bases (one table: repo, family, LoRA layers, the
  whisper.cpp file), how to run them, and where bases, adapters and packages
  live.
- `finetune.py`: LoRA training (in the container).
- `package.py`: the Whisper package's whisper.cpp merge (on the Mac, or in a
  server run's container).
- `align.py`: cuts training takes over Whisper's 30 seconds in pauses, by
  force-aligning the corrected text to the audio.
- `gpu.py`: training and the Voxtral export on Modal: what is uploaded, the
  remote functions, fetching their results, and skipping training when the
  adapter is already here.
- `server.py`: the server interface: one HTTPS endpoint (takes, freezing,
  runs, signed download links, session deletion) and the run's GPU function,
  which trains and packages with the modules above.
- `deploy.py`: `python -m fennec_trainer.deploy --app NAME` deploys
  `server.py` with the secret in `FENNEC_TRAINER_SECRET`.

Tests read small synthetic exports (`tests/conftest.py`) and use a fake Modal
volume; they need no keys, models or network. `tests/live_server.py` is the
server interface's live check on Modal; it costs credit and pytest never
collects it.

Adapters (`finetunes/`), packages (`fennec/`) and whisper.cpp bases
(`whispercpp/`) live in `FENNEC_TRAINER_HOME`, default `~/fennec-trainer`. On
the Modal volume `fennec-trainer` the same folders sit under `models/`, beside
`models/hf/` (base models) and each run's takes in `data/`. A server
session's volume `<app>-<session_id>` holds `takes/`, `data/`, `finetunes/`
and `fennec/`; the app's base cache `<app>-bases` holds `hf/` and
`whispercpp/`.

## Rules

- Keep it as simple and minimal as possible. Before writing code, stop at the
  first of these that works: does it need to exist at all; does this codebase
  already have it; does the standard library do it; does an installed
  dependency do it; can it be one line. Only then write the smallest code that
  works.
- No abstractions, options or scaffolding nobody asked for. Fewest files,
  smallest diff; deleting beats adding, boring beats clever. Fix bugs at the
  root cause.
- Never simplify away: input validation, error handling that prevents data
  loss, security, or anything the spec asks for.
- Exports and adapters the CLI writes are never changed, overwritten or
  deleted. A server session's volume, its adapters included, is deleted
  whole when the session ends: only the downloaded package outlives it.
- Credentials (Hugging Face, Modal) stay in those tools' own login files,
  never the repo.
