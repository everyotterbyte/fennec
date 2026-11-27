# Spec: Fine-tuning (Python)

Status: **built, for review**

## Goal

Adapt a speech model to one speaker with their own corrected dictations from
Fennec, measure the gain against the same base run the same way, and package
the result for the app.

## User stories

1. As a speaker, I want to train a model of my voice from my latest Fennec export with one command, on a rented GPU that costs only while it runs.
2. As a speaker, I want the result scored on dictations it never trained on, so I know whether it actually hears me better.
3. As a speaker, I want each adapter kept with a record of exactly what produced it, never overwritten.
4. As a speaker, I want to measure speed and memory before committing hours to a run.

## What it trains

All bases run through Hugging Face `transformers` + `peft` on a rented NVIDIA GPU ([Where it runs](#where-it-runs-modal)). Each is downloaded into the Modal volume's `models/hf/<base>/` with its revision in `REVISION`, written last so an interrupted download resumes. Every base has a Fennec runtime: Whisper through whisper.cpp, Voxtral through transcribe.cpp.

| Base (`fennec-train <base>`) | Hugging Face repo, license, size | Family | Trainable (rank 32) |
|---|---|---|---|
| `whisper-large-v3-turbo` | `openai/whisper-large-v3-turbo`, MIT, 1.6 GB | encoder-decoder | 27.9M |
| `whisper-large-v3` | `openai/whisper-large-v3`, MIT, 3.1 GB | encoder-decoder | 57.7M |
| `voxtral-mini-3b` | `mistralai/Voxtral-Mini-3B-2507`, Apache-2.0, 9.4 GB | audio encoder + language model | 77.7M |

LoRA rank 32, alpha 64, dropout 0.05, on the attention and feed-forward layers: `q_proj`, `k_proj`, `v_proj`, `out_proj`, `fc1`, `fc2` of the Whisper-style audio encoder and decoder, plus `o_proj`, `gate_proj`, `up_proj`, `down_proj` of Voxtral's language model.

## Data

- **Export:** `fennec-train <base> <export-folder>` reads a Fennec
  training export ([its format](../../fennec-mac/docs/spec.md#dictations-out))
  where it is. Each export holds every dictation approved for training, so the
  latest export is the whole dataset. The whole export is validated first:
  format, unique IDs, nonempty corrected text and safe paths to readable PCM
  WAVs. Each dictation and each say-it-again clip is a take, with its corrected
  (or inserted) text as the reference and its processed audio (the same audio
  models hear in the app), converted to 16 kHz mono. A say-it-again clip with
  nothing inserted has no text to learn from and is not a take. Digital silence
  (every sample zero: a disconnected mic) and takes without processed audio are
  skipped and counted.
- **Split:** every take goes to training, dev (10%) or held-out (10%) by a hash
  of its normalized text, so identical words always land in the same slice and
  a re-import or a new export never moves an earlier take. Dev picks the
  epoch; held-out only reports the result. A run without takes in all three
  slices is refused: import more dictations. The rule (`export._slice`: the
  SHA-256 of `evaluate.normalize(text)` in UTF-8, its first 8 bytes
  big-endian over 2^64, dev below `DEV_SHARE`, held-out below `DEV_SHARE +
  HELDOUT_SHARE`) is mirrored by the Fennec app (fennec-mac's
  `TrainerSplit.swift`, Whisper's English normalizer ported with it), which
  works out a model's held-out dictations by it when no server listed them,
  conservatively (only on texts of Latin characters, general punctuation
  and €, whose every version it holds out).
  Changing the rule, the normalizer or its `whisper-normalizer` version needs
  both sides: the same vectors are pinned in `tests/test_export.py` and the
  app's `TrainerSliceTests.swift`.
- **Near-duplicates:** a training take whose normalized text is 0.8 or more
  similar to any dev or held-out text is left out of training and counted
  under `skipped.near_dev_or_heldout`, so neither slice is scored on words the
  adapter learned.

## Training

- Base weights in bfloat16; LoRA weights in float32; AdamW, learning rate 1e-4.
- Whisper learns the reference text after its prefix tokens (English, transcribe, no timestamps). Voxtral sees its own transcription request (the same prompt used at inference, language forced to English) followed by the reference text and `</s>`; the loss covers the text and end token only.
- Whisper's training windows must be at most 30 seconds; longer training
  takes are split ([Long dictations](#long-dictations)). Dev and held-out takes
  are never split: scoring keeps long audio whole.
- Updates over 4 takes, computed one take at a time with gradient accumulation, with gradient checkpointing.
- Dev and held-out are scored on the base before training (greedy decoding,
  English forced; Whisper keeps audio over 30 seconds whole with native
  long-form generation). Dev is scored again after each epoch; the adapter is
  saved whenever dev WER improves on the best so far, and held-out is scored
  for that adapter. Training stops after 2 epochs without improvement or
  after 8. If no epoch beats the base, no adapter is saved and
  the manifest says so.
On a Modal A100 80 GB, Voxtral Mini takes 0.8 s per take, about 2 minutes per epoch for 159 takes, and 11.5 GB. Whisper turbo takes 0.36 s per example, about 1.3 minutes per epoch for 226 examples, and 2.4 GB.

## Long dictations

Each Whisper training take over 30 seconds is cut into pieces of at most 30
seconds in the Modal container, before the base model loads (`fennec_trainer/align.py`):

1. **Align.** The corrected text is force-aligned to the processed audio with
   `facebook/wav2vec2-base-960h` (Apache-2.0, 378 MB, pinned revision,
   downloaded once into the volume's `models/hf/`): the words are known, so the aligner
   only finds when each one was said. Words with digits or spoken symbols
   (`10:30`, `€5`, `&`) are aligned as a wildcard; punctuation alone stays with
   the word before it.
2. **Find safe cuts.** A cut may fall only between two words that are both
   aligned as letters with a mean probability of at least 0.2 and both
   contain speech, where the gap between them holds a stretch of at least 0.3
   seconds no louder than 20 dB below the take's speech level (its
   90th-percentile frame). The aligner marks letters as short spikes, so a
   word's sound can run past its last letter: that stretch, not the whole gap,
   must be quiet. The cut is its middle.
3. **Cut.** From the start, each piece ends at the latest safe cut within 30
   seconds. If there is none, the take is left out of training and counted
   under `skipped.long_unsplittable`, never guessed.

The pieces must cover the whole audio contiguously and their texts must join
back into the complete reference, word for word; otherwise the run stops.
The export is unchanged. The manifest records every piece (`pieces`, keyed by
dictation ID, with start/end seconds and text).

Checked on 44 real exported dictations over 30 seconds (37.5 minutes,
longest 161 seconds): 40 split, keeping 34.6
minutes, in 59 cuts. Whisper large-v3-turbo then transcribed every piece on its
own; at each cut, moving the boundary one or two words either way never gave
fewer errors (45 cuts clearly right, 14 where its own mistakes couldn't tell).
Looser settings (probability 0.1 or 0, silence 15 dB) split two or three
more dictations but put one or two cuts a word off.

## Command and storage

`fennec-train <base> <export-folder> --name NAME [--trial-steps N]`

trains an adapter, prints its dev and held-out scores beside the base model's, and packages it for Fennec ([Export for Fennec](#export-for-fennec)), printing the package's path. If no epoch beats the base, nothing is packaged.

`--trial-steps N` runs N updates, prints seconds per example, minutes per epoch and GPU memory, and saves and packages nothing.

Everything lives in `FENNEC_TRAINER_HOME`, default `~/fennec-trainer`. An adapter lives in `finetunes/<base>/<name>/`, e.g. `finetunes/voxtral-mini-3b/v1/`: the peft adapter files and `manifest.json` (base repo and revision; the export's path and manifest SHA256; the dictation IDs trained on (not long ones left out), dev and held-out; skips; long-dictation pieces; example counts and audio minutes; settings; dev WER per epoch; held-out WER of the base and the adapter; best epoch; times). Adapters are never overwritten.

Running the same command again resumes after any interruption: an adapter already here, trained on the same export, is not trained again, only packaged (a name trained on another export is refused: pick a new name); a run that finished on Modal is downloaded, then packaged; an existing package is refused, since packages are never overwritten. The name is checked before anything touches the disk or Modal.

## Where it runs (Modal)

Training runs only on a Modal A100 80 GB (`fennec_trainer/gpu.py`; one-time `uvx modal setup`, billed per second), so the Mac needs no GPU libraries:

1. The export is read and the takes are split on the Mac; nothing is uploaded if that fails.
2. The 16 kHz audio of the training, dev and held-out takes and a `takes.json` (the slices, the export's identity, the skips) go to `data/<base>-<name>/` on the Modal volume `fennec-trainer`. The volume also caches base models and the aligner between runs.
3. Training runs in a single-use container (it exits when the run returns, so an idle GPU is never billed) with the package versions `uv.lock` pins; its progress lines stream to the terminal. The adapter folder is committed to the volume's `models/finetunes/` and downloaded into `finetunes/` (through a `.partial` folder, so an interrupted download never looks like an adapter).

The job is detached: if the terminal closes it keeps running, and running the same command again downloads the finished result (or says it is still running).

## Export for Fennec

For `whisper-large-v3` and `whisper-large-v3-turbo`, packaging writes `fennec/<base>-<name>.fennecmodel/`, the package Fennec imports ([its format](../../fennec-mac/docs/spec.md#fine-tuned-models-in)). whisper.cpp can't load adapters, so the merge happens in the file: the full-precision whisper.cpp base the app's catalog downloads is fetched once into `whispercpp/` from `ggerganov/whisper.cpp` at the app's pinned revision and checked against its pinned SHA256 on every export, then copied, and each LoRA-trained weight becomes W + (alpha / r) · B · A in float16. The vocabulary, mel filters and every other tensor stay the base file's. Only plain LoRA is accepted (no DoRA, rsLoRA or per-layer ranks); an existing package is never overwritten; the copy is built in a `.partial` folder and renamed when complete. The manifest lists the file's size and SHA256 and the export it was trained on; `heldout_wer` is left empty, since the held-out score in the adapter's manifest is the checkpoint's, not the merged file's.

For `voxtral-mini-3b`, packaging merges the adapter on Modal into
the exact pinned Hugging Face base, including both the audio encoder and text
decoder. A CPU container with 32 GiB RAM performs the merge and converts it
with transcribe.cpp v0.4.1 (commit `4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b`),
then quantizes the complete model to Q4_K_M. This keeps full-checkpoint memory
off the Mac. Fennec runs the merged `model.gguf` natively with Metal; it needs
neither Python nor a local server. The package records adapter SHA256, base and
converter revisions and quantization; the downloaded file is size/hash checked
before the staging folder becomes a package. Finished remote exports can be
fetched again after a lost connection, but local exports are never overwritten.

## The server interface

A Fennec server ([its PRD](../../planning/server/prd.md)) trains through a
Modal app with one HTTPS endpoint (`fennec_trainer/server.py`), a Modal
Server, so Modal stores no request body ([what deletion means](#what-deletion-means-on-modal)). It runs the
same code as the command: the export's checks and split, `finetune.train`,
the whisper.cpp merge and the Voxtral export, all in Modal containers. This
project owns the contract below; the server never imports this code.

### Deploying

```sh
export FENNEC_TRAINER_SECRET=…   # random, at least 32 characters; the server generates it
python -m fennec_trainer.deploy --app fennec-server   # prints the endpoint's URL
# https://<workspace>--fennec-server-api.us-east.modal.direct
```

It deploys non-interactively with Modal's credentials from `MODAL_TOKEN_ID`
and `MODAL_TOKEN_SECRET` (or `~/.modal.toml`) and needs this project's
dependencies without the `train` extra (73 MB, no torch: `uv sync --no-dev`,
or `pip install -r` the output of `uv export --no-dev --no-emit-project`),
plus this folder, whose `pyproject.toml` and `uv.lock` the images are built
from. The app name is 1–20 lowercase letters, digits or `-`, never the CLI's
`fennec-trainer`. The secret goes to Modal as a secret of the app, and
deploying again replaces it. Images are built on Modal; the first deploy
takes about two minutes when the training image is already cached.

When no container is up, Modal's proxy answers `503` with its own body,
`{"error": "no upstreams available"}`, for the few seconds one takes to
start (it does not hold the request); ask again.

### Contract

Every request carries `Authorization: Bearer <secret>` (compared in constant
time), except the signed download links. Modal cannot call the server, so
everything is asked for. JSON is UTF-8 with `snake_case` fields; every body
and answer carries `"format": 1` and another `format` is refused. Errors are
`{"error": {"code": "…", "message": "…"}}` with a fitting HTTP status.
Session, take and run IDs and run names are 1–40 letters, digits, `-` or `_`,
starting with a letter or digit.

| Call | Does |
|---|---|
| `GET /v1/health` | `{format, trainer_version}` |
| `PUT /v1/sessions/{session_id}/takes/{take_id}` | body: the WAV (a nonempty PCM WAV, at most 64 MiB); header `X-Sha256` (lowercase hex). Stored in the session's own volume, which the first take creates; answers `{format, take_id, bytes, sha256}`; `409` if the dataset is frozen or the session deleted. Sending a take again replaces it |
| `PUT /v1/sessions/{session_id}/dataset` | body `{format, language: "en", takes: [{id, text, sha256}]}`. Checks every listed take against its SHA256, freezes the dataset and splits it, once; answers `{format, session_id, train, dev, heldout, skipped}` (take IDs per slice; skip counts). The same body again answers the same; a different one is `409` |
| `GET /v1/sessions/{session_id}/dataset` | reads only: the frozen dataset's split, as `PUT .../dataset` answered it; `404 not_found` when the session has no frozen dataset or was deleted |
| `PUT /v1/runs/{run_id}` | body `{format, session_id, base, name, max_seconds}`; `max_seconds` from 60 to 86400. Starts the run; the same `run_id` with the same body starts nothing and answers the run's state; with another body it is `409` |
| `GET /v1/runs/{run_id}` | the run, below |
| `POST /v1/runs/{run_id}/cancel` | stops it and answers the run, `cancelled` once Modal says its call ended; until then `503 not_stopped_yet`, ask again |
| `GET /v1/runs/{run_id}/package` | `{format, files: [{path, bytes, sha256, url}], expires_at}`: signed links, 15 minutes, one byte range per request |
| `DELETE /v1/sessions/{session_id}` | stops the session's runs, deletes its volume whole and forgets its runs; answers `{format, deleted: true}` only once Modal no longer finds the volume. Asking again answers the same |

Error codes: `unauthorized` (401), `invalid_request`, `unsupported_format`,
`unsupported_language`, `checksum_mismatch`, `invalid_audio` (400),
`bad_signature`, `link_expired` (403), `not_found` (404), `dataset_frozen`,
`dataset_not_frozen`, `missing_take`, `checksum_mismatch`, `name_taken`,
`run_conflict`, `no_package`, `session_deleted` (409), `too_large` (413),
`bad_range` (416), `too_few_takes` (422), `not_deleted_yet`,
`not_stopped_yet` (503, ask again), `internal` (500).

**Uploading.** One take takes about 2.6 seconds, mostly Modal's volume
round trips (measured 2026-11-25, 110 KB takes from London); the endpoint
serves 20 requests at once, so the server sends takes in parallel.

**Freezing.** Every listed take is read back from the volume and must match
its `sha256`. Digital silence is skipped and counted; the rest are converted
to 16 kHz mono and split as the command splits an export
([Data](#data)): by a hash of the normalized text, so the same texts split
the same way in any session, with near-duplicates of dev and held-out texts
kept out of training. Too few takes for all three slices is `422` and
freezes nothing. The frozen takes are written once, as `data/<digest>/`
(`takes.json` and a WAV per take), and every run of the session trains on
them, so every model of a session is scored on the same held-out takes.

**The run.**

```json
{
  "format": 1, "id": "…", "session_id": "…", "base": "…", "name": "…",
  "state": "running", "phase": "training", "epoch": 2, "epochs": 8, "done": 0, "total": 0, "split": null, "part": null,
  "long_left_out": 0,
  "step": 120, "steps": 400, "loss": 0.42,
  "gpu_seconds": 512,
  "error": null,
  "result": null
}
```

`state` is `queued`, `running`, `packaging`, `succeeded`, `failed`,
`cancelled` or `no_improvement` (no epoch beat the base model; nothing is
packaged). `phase` says what a run in its container is doing, so a client
can show each step: `base` (getting the base model; a first run of the app
downloads it into the base cache), `preparing` (reading and cutting the
takes, loading the model), `scoring` (the base model on dev and held-out),
`training` (with `epoch` of `epochs`, the most there can be), `evaluating`
(an epoch, on dev, and on held-out when it is the best yet) and
`packaging`; it is `null` while `queued` and once the run ended. A client
treats a phase it doesn't know as its `state`: phases may be added without a
new `format`, since no field changes meaning (`epoch` and `epochs` are 0
until training starts). `done` of `total` count within a phase, numbers
only: in `base`, the bytes downloaded of the base model's files (a first run
of the app, each chosen file counted once, finished or partly downloaded; a
cached base passes with none), in `preparing` per `part`: `reading` (the
takes read), `aligner` (loading the forced aligner, no count), `cutting`
(the takes over 30 seconds cut at pauses), `model` (loading the base model
onto the GPU, no count), `examples` (the training examples prepared); in
`scoring` and `evaluating` the takes scored; 0 and 0 when the
phase has no count. A change of part is published at once. Once the run
ended (`succeeded` or `no_improvement`), `long_left_out` is how many long
takes training left out because no pause allowed a safe cut (the manifest's
`skipped.long_unsplittable`); otherwise 0. In `evaluating`, `split` says which takes: `dev`, then
`heldout` when the epoch is the best yet; otherwise it is null. The run's
container publishes its progress when the phase or split changes and
otherwise at most every 2 seconds, so a count may trail by that much. A
thread of its own writes it to the Dict, the newest value winning, so a slow
or failing write never holds up or fails training; the run's end is written
directly. `steps` is the most updates the run can take (8
epochs); early stopping ends it sooner. `loss` is the last update's. On `succeeded`,
`result` is `{heldout_wer: {base, adapter}, package: {manifest, files}}`,
where `manifest` is the `.fennecmodel` manifest as the
[app's spec](../../fennec-mac/docs/spec.md#fine-tuned-models-in) defines it,
unchanged (its `trained_on` is `["fennec-server-<session_id>"]`). A run past
`max_seconds` is stopped by Modal and fails with `error.code`
`"time_limit"`; other failures are `training_failed` (with this code's own
message, which never quotes text) or `internal`. `gpu_seconds` counts from
the moment the run's code starts in its GPU container to its end (the
container's few seconds of start-up are billed but not counted), and is
`max_seconds` for a run stopped at the limit. A cancelled run counts until
Modal says its call ended, so a stop that failed and was asked again keeps
counting.

Each run is one single-use container on an A100 80 GB with a timeout of
`max_seconds`, with no retries. The run is recorded before its call is
spawned; if the start is cut between the two, the run answers `queued` and
the same `PUT` again spawns it. Spawning again is safe even when the first
spawn did happen: a run's container first claims the run in the Dict, and a
call that finds it claimed by another returns at once, so one container at
most trains (the other costs only its start-up). Cancel stops every call it
knows of, and a call that starts after a cancel returns without training. It trains,
then packages in the same container: the whisper.cpp merge for Whisper, the
Voxtral merge, conversion and quantization for Voxtral.

**Downloads.** Modal volumes have no signed URLs of their own, so a link
points back at the endpoint: `GET /v1/files/{run_id}/{path}?expires=…&signature=…`,
an HMAC-SHA256 of the run, path and expiry under a key derived from the
secret. It answers `200` with the whole file, or `206` with
`Content-Range` for one `Range: bytes=a-b`, `a-` or `-n`. A resumed
download is read from the volume's start inside Modal and the bytes before
the range are dropped, so resuming late in a large file waits a little
longer before the first byte. After the session is deleted every link
answers `404`.

### Where things live on Modal

- **The session's volume** `<app>-<session_id>` (Volumes v2): `takes/`, the
  frozen `data/<digest>/`, adapters in `finetunes/` and packages in
  `fennec/`, in the command's layout. Nothing of it is shared with another
  session or the CLI's volume `fennec-trainer`.
- **The base cache** `<app>-bases`: the public base weights, the aligner and
  the whisper.cpp files (`hf/`, `whispercpp/`), shared by the app's runs so a
  run doesn't download 1.6–9.4 GB again. It never holds anything of a session.
- **The Dict** `<app>-runs`: each run's record (IDs, base, name,
  `max_seconds`), which call claimed it and whether it was cancelled,
  progress numbers and outcome, each session's frozen-dataset
  digest and split (IDs only), and which sessions were deleted. No text or
  audio.

Text is never written to logs: the code logs IDs, counts and numbers only.

### What deletion means on Modal

`DELETE` stops new writes first (the session is marked deleted, and an
upload that raced it deletes the volume again), cancels the session's runs
and stops their containers, deletes the volume through Modal's API and
answers only once Modal no longer finds it by name. Access ends at once: no
call, link or container can reach it again, and a volume made later under
the same name would be a new, empty one. What Modal documents about what it
may keep (checked 2026-11-25):

- Volumes: files are "persistent until you delete them"
  ([security and privacy](https://modal.com/docs/guide/security)), and
  "when you delete data, you may still be billed for that storage for up to
  four days, to reflect our underlying processing costs"
  ([Volumes, Pricing](https://modal.com/docs/guide/volumes)). Modal states no
  other retention period for a deleted volume's bytes; up to four days in its
  object storage is the closest it says.
- Request bodies: none are stored. Modal's retention table lists "Request
  and response payloads" of "Servers, Endpoints, and Model APIs" as "Not
  stored — proxied directly to the serving container", and "Servers,
  Endpoints, and Model APIs have zero data retention. Request and response
  payloads are never written to disk and pass through Modal only as
  in-flight network traffic"
  ([security and privacy](https://modal.com/docs/guide/security), checked
  2026-11-25). The endpoint is a Server for this reason. A web Function
  (`@modal.asgi_app`) would not do: "Inputs and outputs" of "Functions
  (`.remote`, `.spawn`, `.map`, Web Functions, Scheduled Functions)" are
  kept "Up to 7 days, then deleted". So the takes' audio, the dataset's
  text and the downloaded package pass through Modal's proxy only; inside
  Modal they live in the session's volume alone.
- A run's spawned call is a Function input, kept up to 7 days: its
  arguments are the run, session and app IDs, the base, the run's name and
  the frozen dataset's folder (the first 16 hex digits of its SHA256), and
  its result is nothing. Neither audio nor text.
- Dict entries: "7 days after last read or write"; they hold IDs, numbers
  and the error messages above, never text. Logs: "1 day on Starter, 30
  days on Team"; the code logs no text. "App, Function, and container
  metadata" are "Stored for the lifetime of your account": names and IDs,
  including session IDs in volume names.
- The run name is chosen by the server and kept in the Dict, the call's
  arguments and the package's manifest name; it should not carry text.

## Acceptance criteria

- [x] Take selection skips silent and unprocessed takes.
- [x] The split puts identical texts in the same slice, keeps near-duplicates of dev and held-out texts out of training, and refuses a run without takes in every slice before anything loads.
- [x] A trial run on Modal reports speed and memory without saving (Whisper turbo on the 2026-11-03 export, 2026-11-24).
- [x] Packaging a Whisper adapter adds each adapter update to the matching whisper.cpp tensor and leaves the rest unchanged (synthetic file and adapter in tests), and refuses a base file that doesn't match its pinned SHA256.
- [x] Training reads and splits the export before uploading, uploads only the selected takes, and fetches a finished run again after a dropped connection (offline tests with a fake volume). The training function itself ran end to end on Whisper tiny with the Mac's GPU standing in.
- [x] The one command packages after training, but not after a trial or a run where no epoch beat the base; run again, it packages an adapter already here without training or uploading, refuses a name trained on another export, and refuses an existing package (offline tests with a fake volume).
- [x] Voxtral's training target matches its own output tokens (checked on dev takes: no leading space, ends with `</s>`).
- [x] Long dictations are cut only in pauses between well-aligned words, keep every word and every sample, and a take with no safe cut is left out (synthetic aligner output in tests).
- [ ] A full run on dictations split this way, scored on its held-out slice.
- [x] The server interface refuses a missing or wrong secret, malformed IDs, bodies, checksums and audio; freezes a dataset once, with the same split for the same texts in any session; starts a run once per `run_id`, also when a start was cut before its call was saved (one container trains); reports a run Modal stopped at `max_seconds` as `time_limit`; cancels only once Modal says the call ended, and retries a stop that failed, counting GPU time until then; reports `no_improvement` without packaging and a failed run without quoting text; serves signed links with byte ranges that expire; and deletes a session's volume, runs and links (offline tests with fakes).
- [x] Live on Modal (2026-11-25, [proofs](../../planning/server/proofs-trainer.md)): 48 synthetic takes uploaded, frozen and trained on Whisper turbo in the container, packaged there, downloaded in two ranges with matching SHA256, and loaded by whisper.cpp; cancel, the time limit, a repeated `PUT` and deletion shown.
- [x] Live again after review (2026-11-25, as a Modal Server): Voxtral Mini 3B trained and packaged in the container, its package passing the app's import checks; a start cut before its call ID was saved recovered by the same `PUT` with one container training; a cancel cut before Modal was asked left the run running and counting until `POST cancel` stopped it.
