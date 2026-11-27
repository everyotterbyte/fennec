# Proofs 4 and 5: training in a container, deleting on Modal

The [PRD](prd.md)'s "Prove first" items 4 and 5, run on 2026-11-25 against
the training interface (contract 2, built in
`fennec-trainer/fennec_trainer/server.py`, specified in
[fine-tuning.md](../../fennec-trainer/docs/fine-tuning.md#the-server-interface)).

| Proof | Verdict |
|---|---|
| 4. Training in a container | **Proven** for Whisper large-v3-turbo: the takes were read, checked, converted, split, trained on, merged into the whisper.cpp file and packaged inside Modal, and the package loads and transcribes in whisper.cpp. Voxtral Mini 3B too (rerun below): trained, merged, converted and quantized in the container, and its package passes the app's import checks; not loaded by transcribe.cpp. |
| 5. Deleting on Modal | **Proven**: one volume per session, deleted whole; the answer came only once Modal no longer found the volume, and every link and run was dead afterwards. Modal's documented retention is below. |

## Setup

From `fennec-trainer/`, with Modal logged in on the Mac:

```sh
mkdir -p ~/.config/fennec-server-dev && chmod 700 ~/.config/fennec-server-dev
(umask 077; openssl rand -hex 32 > ~/.config/fennec-server-dev/secret)
FENNEC_TRAINER_SECRET="$(cat ~/.config/fennec-server-dev/secret)" \
  uv run python -m fennec_trainer.deploy --app fennec-server-dev
# https://WORKSPACE--fennec-server-dev-web.us-east.modal.run   (1 min 50 s, training image already cached)
```

The deploy entry point also ran from a clean Python 3.12 environment with
only the project's own dependencies (no `train` extra, no torch; 73 MB):
`uv export --no-dev --no-hashes --no-emit-project --frozen > reqs.txt`,
`uv pip install -r reqs.txt` into a fresh venv, then the same command with
that venv's `python`: 2.6 s, same URL.

## The live check

```sh
export FENNEC_TRAINER_SECRET="$(cat ~/.config/fennec-server-dev/secret)"
uv run python -m tests.live_server https://WORKSPACE--fennec-server-dev-web.us-east.modal.run /tmp/fennec-live
```

`tests/live_server.py` calls the HTTPS interface the way the server will. Its
dataset: 48 clips (24 sentences with invented names such as "Brintaloo" and
"Glenmorrow", each said twice) made with `say -v Albert` and converted to
16 kHz mono 16-bit WAV with `afconvert`, 5.2 MB in all. Measured (seconds
since the script started):

| Step | Result |
|---|---|
| Health | `{format: 1, trainer_version: "0.1.0"}`; `401` without the secret |
| 48 uploads, one at a time | 250 s (about 2.6 s each, mostly Modal's volume round trips; the server should send them in parallel) |
| Freeze | train 42, dev 4, held-out 2; skipped 0 silent, 0 near-duplicates. The same body again: the same answer. Other takes: `409 dataset_frozen`. A late upload: `409 dataset_frozen` |
| Run A (`max_seconds` 900), then the same `PUT` again | the second answered the same run, `queued`; one container ran |
| Run A progress | running at +7 s; base model and whisper.cpp file downloaded into the base cache and loaded by +35 s; steps 2..33 of 88 with loss 1.73 → 0.002 (3 epochs, early stop); packaging at +110 s; **succeeded** at 145 GPU seconds |
| Run A scores | held-out WER: base 0.60, adapter 0.00 |
| Package manifest | `{"format": 1, "name": "whisper-large-v3-turbo v1", "base": "whisper-large-v3-turbo", "runtime": "whisper.cpp", "files": [{"path": "ggml-model.bin", "bytes": 1624555275, "sha256": "8126775d…"}], "trained_on": ["fennec-server-live-0b1b0834eeda"], "heldout_wer": null, "created_at": "2026-11-25T17:57:53+00:00"}`: exactly the app spec's fields; base and runtime match the app catalog's `whisper-large-v3-turbo` entry; the file is the size of the pinned base file with a different SHA256 (the merge) |
| Download, resumed | bytes 0..812277636 in 82 s (`206`), then `Range: bytes=812277637-` in 120 s (`206`, `Content-Range: …/1624555275`); the joined file's SHA256 matched the manifest and the link list |
| whisper.cpp | `pywhispercpp` 1.5.1 (in a scratch venv) loaded the downloaded `ggml-model.bin` and transcribed all 4 dev and 2 held-out clips word for word, invented names included |
| Run B: cancel | cancelled 3 s after it reported running; 20 s later still `cancelled`, 7 GPU seconds |
| Run C: time limit (`max_seconds` 60) | trained to step 33 and was packaging when Modal stopped it: `failed`, `{"code": "time_limit"}`, 60 GPU seconds |
| Delete | `{format: 1, deleted: true}` after 10.7 s (two runs stopped first, the volume deleted, Modal asked until it no longer found it) |
| After | `modal.Volume.from_name("fennec-server-dev-live-0b1b0834eeda").hydrate()`: `NotFoundError`; `GET /v1/runs/…-a`: `404 not_found`; the package link: `404`; `DELETE` again: `{deleted: true}` |

`modal volume list` afterwards: `fennec-server-dev-bases` (public weights
only) and the CLI's `fennec-trainer`; no session volume.

## Rerun after review (2026-11-25, evening)

Three review findings were fixed in `server.py` and proven against the
redeployed dev app, now a Modal Server at
`https://WORKSPACE--fennec-server-dev-api.us-east.modal.direct`
(a Server can't take over the Function's name `web`, so the URL changed):

```sh
uv run python -m tests.live_server https://WORKSPACE--fennec-server-dev-api.us-east.modal.direct WORKDIR --voxtral
```

| Step | Result |
|---|---|
| Cold start | Modal's proxy answered `503 {"error": "no upstreams available"}` until the container was up, about 5 s; then health `200` |
| 48 uploads, one at a time | 84 s (1.8 s each; 250 s as a web Function) |
| Run A (Whisper turbo) | as before: succeeded at 74 GPU seconds, held-out WER 0.60 → 0.00; the 1.6 GB file downloaded in two ranges (94 s, then 193 s in one streamed response) with matching SHA256 |
| Voxtral Mini 3B (`max_seconds` 2700) | base downloaded into the cache, trained (33 steps, early stop), merged, converted and quantized: **succeeded** at 668 GPU seconds, held-out WER base 1.40 → adapter 0.00. Manifest `{"format": 1, "name": "Voxtral Mini 3B vx1 Q4_K_M", "base": "mistralai/Voxtral-Mini-3B-2507", "runtime": "transcribe.cpp", "files": [{"path": "model.gguf", "bytes": 2984721152, "sha256": "465d5d57…"}], "trained_on": ["fennec-server-live-042a9b40…"], "heldout_wer": null, …, "training": {…}}`. Downloaded (7.5 min) and checked as `ModelFiles.validate` does: format 1, a name not in the catalog, base and runtime matching the catalog's `mistralai/Voxtral-Mini-3B-2507` entry, the one required file `model.gguf`, size and SHA256 matching, GGUF magic. `training` is an extra key the app's decoder ignores |
| A start cut before its call ID was saved | the run was written to the Dict with no call ID and its call spawned straight from the Mac, as a crash between the two would leave it: `GET` said `queued`; the same `PUT` again spawned a second call. The first call's container claimed the run and trained; the second returned `None` without training, within 8 s of its spawn |
| A cancel cut before Modal was asked | the cancel flag was written to the Dict with no stop sent, as the old crash would leave it: the run stayed `running` and its GPU seconds kept counting (8 → 25 in 15 s); `POST cancel` stopped the call, waited for Modal to report it ended (the claimed call's `get` raised `RemoteError`; the other had returned) and answered `cancelled` at 28 GPU seconds, 4.1 s later; 20 s on, still 28 |
| Time limit (`max_seconds` 60) | `failed`, `time_limit`, 60 GPU seconds |
| Delete | `{deleted: true}` in 8.4 s; the volume not found; the run `404`. The package link answered `403` there because 25 minutes had passed since it was signed; the script now asks for a fresh link just before deleting, and a second, shorter run (`--skip-cancel --skip-time-limit`) showed it `404` after the delete, then `DELETE` again `{deleted: true}` |

The offline tests also cover a stop that throws, one Modal doesn't confirm
(`503 not_stopped_yet`, and `not_deleted_yet` from `DELETE`), both kinds of
cut start, a run cancelled while its start was cut, and the run function's
`no_improvement` and failed paths (`ValueError` messages passed on, any other
message named only by its type).

## What Modal keeps after deletion

Checked 2026-11-25:

- Volumes and Images: files are "persistent until you delete them"
  ([Security and privacy](https://modal.com/docs/guide/security), data
  retention table).
- "When you delete data, you may still be billed for that storage for up to
  four days, to reflect our underlying processing costs"
  ([Volumes, Pricing](https://modal.com/docs/guide/volumes)). Modal states no
  other period for a deleted volume's bytes; up to four days in its object
  storage is the closest it documents.
- "A newly created Volume with the same name as a deleted Volume will have a
  new Volume ID" ([Volumes](https://modal.com/docs/guide/volumes)): the name
  never reaches the old data again.
- Request bodies (corrected 2026-11-25, after review). The first deploy
  served the interface as a web Function (`@modal.asgi_app`), and the
  retention table keeps "Inputs and outputs" of "Functions (`.remote`,
  `.spawn`, `.map`, Web Functions, Scheduled Functions)" for "Up to 7 days,
  then deleted": the takes' audio and the dataset's text could outlive the
  session by a week. The same table lists "Request and response payloads"
  of "Servers, Endpoints, and Model APIs" as "Not stored — proxied directly
  to the serving container", and adds: "Servers, Endpoints, and Model APIs
  have zero data retention. Request and response payloads are never written
  to disk and pass through Modal only as in-flight network traffic"
  ([Security and privacy](https://modal.com/docs/guide/security)). The
  endpoint is now a Modal Server (`@app.server`, uvicorn serving the same
  Starlette app), so audio, text and packages reach Modal's storage only in
  the session's volume.
- What still reaches retained data: each run's spawned call is a Function
  input (up to 7 days) whose arguments are IDs, the base, the run's name and
  the frozen dataset's folder name (a hash prefix), with no result; Dict
  entries ("7 days after last read or write") hold IDs, numbers and the
  code's own error messages; logs (1 day on Starter, 30 on Team) hold no
  text; "App, Function, and container metadata" is "Stored for the lifetime
  of your account" (volume names carry session IDs). The run's name is the
  server's choice and should carry no text.

## Cost

Rerun after review: about $1.4 (Voxtral's 668 A100 seconds and its 3 GB
download are most of it), from the dev app's hourly billing, which other
agents' runs also used that evening; under $2 in all.

First run:

The dev app's billing for the day (`modal billing report --for today
--show-resources`, app `ap-YFVK8OZ2AeaaHjLKSoPzhA`): A100-80GB $0.158, CPU
$0.023, memory $0.020, egress $0.004: **about $0.21** for the deploy, three
GPU runs (145 + 7 + 60 GPU seconds plus container start-up), the web
container and the downloads. Billing is reported per interval and may add a
few cents for the last hour.

## Not verified

- Voxtral's `model.gguf` loaded in transcribe.cpp or Fennec (`FENNEC_VOXTRAL_QA`
  in fennec-mac); only the app's import checks ran on it.
- Concurrency: two sessions' first runs downloading the same base into the
  shared cache at once (identical bytes, last write wins).
- The app importing the Whisper package: whisper.cpp ran it, but Fennec's own
  import was not run.
- A stop that Modal itself fails is shown only offline; live, the failure was
  provoked by leaving the stop unsent.
