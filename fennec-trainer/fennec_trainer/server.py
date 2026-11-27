"""The training interface a Fennec server calls: one HTTPS endpoint on Modal
(docs/fine-tuning.md#the-server-interface). The server deploys it with
`python -m fennec_trainer.deploy`, then uploads a session's takes, freezes its
dataset, starts runs, polls them and hands the app signed download links.

Each session has its own Modal volume, `<app>-<session_id>`: its takes, its
frozen dataset, adapters and packages, deleted whole with the session. Runs
are recorded in the Dict `<app>-runs` (IDs, states and numbers, never text);
public base weights are cached in the volume `<app>-bases`. Text is never
written to logs.
"""

from __future__ import annotations

import hashlib
import hmac
import io
import json
import os
import re
import threading
import time
from datetime import UTC, datetime
from pathlib import Path
from urllib.parse import quote

import modal

from . import __version__, export, finetune, gpu, models, package

FORMAT = 1
APP = os.environ.get("FENNEC_TRAINER_APP", "fennec-server")  # deploy.py sets it; the web container gets it from its secret
ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_-]{0,39}")  # session, take and run IDs and run names
SHA256 = re.compile(r"[0-9a-f]{64}")
MAX_TAKE_BYTES = 64 * 2**20  # over half an hour of 16 kHz mono audio
MAX_TEXT = 20000
LINK_SECONDS = 15 * 60
PROGRESS_SECONDS = 2  # a run's progress is written to the Dict at most this often within a phase
SESSION, BASES, WORK = Path("/session"), Path("/bases"), Path("/work")  # a run's session volume, base cache, and MODELS_DIR

app = modal.App(APP)
web_image = (modal.Image.debian_slim(python_version="3.12").uv_sync(str(Path(__file__).parents[1]))
             .uv_pip_install("uvicorn==0.38.0").add_local_python_source("fennec_trainer"))
secret = modal.Secret.from_dict({"FENNEC_TRAINER_SECRET": os.environ.get("FENNEC_TRAINER_SECRET", ""),
                                 "FENNEC_TRAINER_APP": APP})


class Problem(Exception):
    def __init__(self, status: int, code: str, message: str):
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


# Modal, behind small functions the tests replace.
def _volume(session_id: str, create: bool = False):
    return modal.Volume.from_name(f"{APP}-{session_id}", create_if_missing=create, version=2)


def _volume_exists(session_id: str) -> bool:
    try:
        _volume(session_id).hydrate()
        return True
    except modal.exception.NotFoundError:
        return False


def _delete_volume(session_id: str) -> None:
    modal.Volume.objects.delete(f"{APP}-{session_id}", allow_missing=True)


def _runs():
    return modal.Dict.from_name(f"{APP}-runs", create_if_missing=True)


def _spawn(record: dict) -> str:
    """Start a run's container with its session's volume; return the call's ID."""
    bases = modal.Volume.from_name(f"{APP}-bases", create_if_missing=True, version=2)
    fn = _run.with_options(volumes={SESSION: _volume(record["session_id"]), BASES: bases}, timeout=record["max_seconds"])
    return fn.spawn(record["id"], record["session_id"], record["base"], record["name"], record["data"], APP).object_id


def _call(call_id: str):
    return modal.FunctionCall.from_id(call_id)


def _read(volume, path: str) -> bytes:
    try:
        return b"".join(volume.read_file(path))
    except (FileNotFoundError, modal.exception.NotFoundError):
        raise Problem(409, "missing_take", f"Not uploaded: {path}") from None


def _iso(t: float) -> str:
    return datetime.fromtimestamp(t, UTC).isoformat(timespec="seconds")


def _id(value, label: str) -> str:
    if not isinstance(value, str) or not ID.fullmatch(value):
        raise Problem(400, "invalid_request", f"Invalid {label}: 1-40 letters, digits, '-' or '_'")
    return value


def _fields(body, keys: set[str]) -> dict:
    if not isinstance(body, dict) or set(body) != keys:
        raise Problem(400, "invalid_request", f"Expected exactly the fields {sorted(keys)}")
    if type(body.get("format")) is not int or body["format"] != FORMAT:
        raise Problem(400, "unsupported_format", f"Expected format {FORMAT}")
    return body


# The calls. Each takes plain values and returns JSON, or raises Problem.
def put_take(session_id: str, take_id: str, sha256: str | None, body: bytes) -> dict:
    _id(session_id, "session ID"), _id(take_id, "take ID")
    if not isinstance(sha256, str) or not SHA256.fullmatch(sha256):
        raise Problem(400, "invalid_request", "X-Sha256 must be 64 lowercase hex digits")
    if not hmac.compare_digest(hashlib.sha256(body).hexdigest(), sha256):
        raise Problem(400, "checksum_mismatch", "The body doesn't match X-Sha256")
    try:
        export.check_wav(io.BytesIO(body), take_id)
    except (ValueError, RuntimeError):
        raise Problem(400, "invalid_audio", "Expected a nonempty PCM WAV") from None
    runs = _runs()
    if runs.get(f"deleted:{session_id}"):
        raise Problem(409, "session_deleted", "The session was deleted")
    if runs.get(f"dataset:{session_id}"):
        raise Problem(409, "dataset_frozen", "The session's dataset is frozen")
    with _volume(session_id, create=True).batch_upload(force=True) as batch:
        batch.put_file(io.BytesIO(body), f"takes/{take_id}.wav")
    if runs.get(f"deleted:{session_id}"):  # deleted while this was written: take the volume with it
        _delete_volume(session_id)
        raise Problem(409, "session_deleted", "The session was deleted")
    return {"format": FORMAT, "take_id": take_id, "bytes": len(body), "sha256": sha256}


def put_dataset(session_id: str, body) -> dict:
    """Freeze the session's takes and split them, once. Training reads what
    this writes: data/<digest>/takes.json and a 16 kHz WAV per take."""
    _id(session_id, "session ID")
    _fields(body, {"format", "language", "takes"})
    if body["language"] != "en":
        raise Problem(400, "unsupported_language", "Training forces English: language must be \"en\"")
    takes = body["takes"]
    if not isinstance(takes, list) or not takes:
        raise Problem(400, "invalid_request", "takes must be a nonempty list")
    for take in takes:
        if not isinstance(take, dict) or set(take) != {"id", "text", "sha256"}:
            raise Problem(400, "invalid_request", "Each take is exactly {id, text, sha256}")
        _id(take["id"], "take ID")
        if not isinstance(take["text"], str) or not take["text"].strip() or len(take["text"]) > MAX_TEXT:
            raise Problem(400, "invalid_request", f"Take {take['id']}: text must be nonempty, at most {MAX_TEXT} characters")
        if not isinstance(take["sha256"], str) or not SHA256.fullmatch(take["sha256"]):
            raise Problem(400, "invalid_request", f"Take {take['id']}: sha256 must be 64 lowercase hex digits")
    if len({t["id"] for t in takes}) != len(takes):
        raise Problem(400, "invalid_request", "Take IDs must be unique")
    digest = hashlib.sha256(json.dumps(body, sort_keys=True, ensure_ascii=False).encode()).hexdigest()

    runs = _runs()

    def answer(frozen):
        if frozen["sha256"] != digest:
            raise Problem(409, "dataset_frozen", "The session's dataset is already frozen with other takes")
        return frozen["result"]

    if runs.get(f"deleted:{session_id}"):
        raise Problem(409, "session_deleted", "The session was deleted")
    if frozen := runs.get(f"dataset:{session_id}"):
        return answer(frozen)
    volume = _volume(session_id)
    loaded, skipped = [], {"silent": 0}
    for take in takes:
        wav = _read(volume, f"takes/{take['id']}.wav")
        if hashlib.sha256(wav).hexdigest() != take["sha256"]:
            raise Problem(409, "checksum_mismatch", f"Take {take['id']} doesn't match its sha256")
        if (audio := export.load_16k(io.BytesIO(wav))) is None:
            skipped["silent"] += 1
        else:
            loaded.append({"id": take["id"], "text": take["text"], "wav": audio})
    try:
        selection, selected = export.select(loaded, skipped, {"path": f"fennec-server-{session_id}", "manifest_sha256": digest})
    except ValueError as exc:
        raise Problem(422, "too_few_takes", str(exc)) from None
    data = f"data/{digest[:16]}"  # a racing freeze with other takes can't overwrite this one's files
    with volume.batch_upload(force=True) as batch:
        batch.put_file(io.BytesIO(json.dumps(selection).encode()), f"{data}/takes.json")
        for take in selected:
            batch.put_file(io.BytesIO(take["wav"]), f"{data}/{take['id']}.wav")
    result = {"format": FORMAT, "session_id": session_id, "skipped": selection["skipped"],
              **{k: [t["id"] for t in selection[k]] for k in ("train", "dev", "heldout")}}
    if not runs.put(f"dataset:{session_id}", {"sha256": digest, "data": data, "result": result}, skip_if_exists=True):
        return answer(runs.get(f"dataset:{session_id}"))
    if runs.get(f"deleted:{session_id}"):
        runs.pop(f"dataset:{session_id}", None)
        raise Problem(409, "session_deleted", "The session was deleted")
    return result


def get_dataset(session_id: str) -> dict:
    """The split the session's dataset was frozen with, as PUT .../dataset answered it; reads only."""
    _id(session_id, "session ID")
    runs = _runs()
    if runs.get(f"deleted:{session_id}") or not (frozen := runs.get(f"dataset:{session_id}")):
        raise Problem(404, "not_found", "The session has no frozen dataset")
    return frozen["result"]


def put_run(run_id: str, body) -> dict:
    """Start a run, once per run_id: the same request again starts nothing."""
    _id(run_id, "run ID")
    _fields(body, {"format", "session_id", "base", "name", "max_seconds"})
    _id(body["session_id"], "session ID"), _id(body["name"], "run name")
    if body["base"] not in models.BASES:
        raise Problem(400, "invalid_request", f"base must be one of {sorted(models.BASES)}")
    if type(body["max_seconds"]) is not int or not 60 <= body["max_seconds"] <= 86400:
        raise Problem(400, "invalid_request", "max_seconds must be a whole number from 60 to 86400")
    runs, key, session_id = _runs(), f"run:{run_id}", body["session_id"]
    if runs.get(f"deleted:{session_id}"):
        raise Problem(409, "session_deleted", "The session was deleted")
    if (record := runs.get(key)) is None:
        if not (frozen := runs.get(f"dataset:{session_id}")):
            raise Problem(409, "dataset_not_frozen", "Freeze the session's dataset first")
        # Not this run's own record: the same request racing this one may have just written it.
        if any(k.startswith("run:") and k != key and v["session_id"] == session_id
               and (v["base"], v["name"]) == (body["base"], body["name"]) for k, v in runs.items()):
            raise Problem(409, "name_taken", "This session already has a run of this base with this name")
        record = {**body, "id": run_id, "data": frozen["data"], "created_at": time.time(), "call_id": None}
        if not runs.put(key, record, skip_if_exists=True):
            record = runs.get(key)
    if any(record[k] != body[k] for k in body):
        raise Problem(409, "run_conflict", "This run ID was started with other values")
    if record["call_id"] is None and not runs.get(f"cancel:{run_id}") and not runs.get(f"end:{run_id}"):
        # New, or a start cut before its call was saved, which may or may not have spawned. Spawning
        # again is safe: a run's container first claims the run, and a call that finds it claimed by
        # another returns at once, so one call at most trains.
        record["call_id"] = _spawn(record)
        runs[key] = record
        if runs.get(f"cancel:{run_id}") or runs.get(f"deleted:{session_id}"):  # cancelled while it was starting
            _call(record["call_id"]).cancel(terminate_containers=True)
    return run(run_id)


def _settle(run_id: str, record: dict) -> dict | None:
    """How the run ended, or None while it hasn't. Its container records that;
    a container Modal stopped (at max_seconds, or cancelled) can't, so that is
    read from the call that claimed the run, once Modal has its result."""
    runs = _runs()
    if end := runs.get(f"end:{run_id}"):
        return end
    call_id, cancelling = runs.get(f"claim:{run_id}") or record["call_id"], runs.get(f"cancel:{run_id}")
    if call_id is None and not cancelling:
        return None  # still starting
    outcome = {"state": "cancelled", "error": None}
    if call_id:
        try:
            _call(call_id).get(timeout=0)
        except modal.exception.FunctionTimeoutError:
            outcome = {"state": "failed", "gpu_seconds": record["max_seconds"],
                       "error": {"code": "time_limit", "message": f"Stopped after max_seconds ({record['max_seconds']} s)"}}
        except TimeoutError:
            return None  # still queued or running
        except (Exception, modal.exception.InputCancellation) as exc:
            outcome = {"state": "failed", "error": {"code": "internal", "message": type(exc).__name__}}
        else:  # it returned, so it recorded how it ended; if it didn't, say so
            outcome = {"state": "failed", "error": {"code": "internal", "message": "The run ended without a result"}}
        if cancelling and outcome["error"]["code"] != "time_limit":
            outcome = {"state": "cancelled", "error": None}
    runs.put(f"end:{run_id}", {**outcome, "finished_at": time.time()}, skip_if_exists=True)
    return runs.get(f"end:{run_id}")


def run(run_id: str) -> dict:
    """A run's state."""
    _id(run_id, "run ID")
    runs = _runs()
    if (record := runs.get(f"run:{run_id}")) is None:
        raise Problem(404, "not_found", "No such run")
    progress = runs.get(f"progress:{run_id}") or {}
    end = _settle(run_id, record)
    started = progress.get("started_at")
    if end and "gpu_seconds" in end:
        gpu_seconds = end["gpu_seconds"]
    else:
        gpu_seconds = max(0, round((end["finished_at"] if end else time.time()) - started)) if started else 0
    return {"format": FORMAT, "id": run_id, "session_id": record["session_id"], "base": record["base"],
            "name": record["name"], "state": end["state"] if end else progress.get("state", "queued"),
            "phase": None if end else progress.get("phase"), "epoch": progress.get("epoch", 0),
            "epochs": progress.get("epochs", 0), "done": progress.get("done", 0), "total": progress.get("total", 0),
            "split": None if end else progress.get("split"), "part": None if end else progress.get("part"),
            "long_left_out": end.get("long_left_out", 0) if end else 0,
            "step": progress.get("step", 0), "steps": progress.get("steps", 0), "loss": progress.get("loss"),
            "gpu_seconds": gpu_seconds, "error": end.get("error") if end else None,
            "result": end.get("result") if end else None}


def cancel(run_id: str) -> dict:
    """Ask for the run to stop, then stop its calls; it is cancelled only once
    Modal says the call ended, so asking again retries a stop that failed."""
    _id(run_id, "run ID")
    runs = _runs()
    if (record := runs.get(f"run:{run_id}")) is None:
        raise Problem(404, "not_found", "No such run")
    runs.put(f"cancel:{run_id}", True, skip_if_exists=True)
    if not runs.get(f"end:{run_id}"):
        for call_id in {record["call_id"], runs.get(f"claim:{run_id}")} - {None}:
            _call(call_id).cancel(terminate_containers=True)
        for _ in range(30):
            if _settle(run_id, record):
                break
            time.sleep(1)
        else:
            raise Problem(503, "not_stopped_yet", "Modal hasn't confirmed the run stopped; ask again")
    return run(run_id)


def _link_key(secret_value: str) -> bytes:
    return hmac.new(secret_value.encode(), b"fennec-trainer download links", "sha256").digest()


def _signature(secret_value: str, run_id: str, path: str, expires: int) -> str:
    return hmac.new(_link_key(secret_value), f"{run_id}\n{path}\n{expires}".encode(), "sha256").hexdigest()


def package_links(run_id: str, secret_value: str, base_url: str) -> dict:
    state = run(run_id)
    if state["state"] != "succeeded":
        raise Problem(409, "no_package", f"The run is {state['state']}; only a run that succeeded has a package")
    expires = int(time.time()) + LINK_SECONDS
    files = [{**f, "url": f"{base_url}v1/files/{run_id}/{quote(f['path'])}?expires={expires}"
                     f"&signature={_signature(secret_value, run_id, f['path'], expires)}"}
             for f in state["result"]["package"]["files"]]
    return {"format": FORMAT, "files": files, "expires_at": _iso(expires)}


def open_file(run_id: str, path: str, expires: str, signature: str, secret_value: str, range_header: str | None):
    """A signed link's file: (status, headers, chunks). One byte range is
    served when asked for, so an interrupted download resumes."""
    if not expires.isdigit() or not hmac.compare_digest(signature, _signature(secret_value, run_id, path, int(expires))):
        raise Problem(403, "bad_signature", "The link's signature doesn't match")
    if int(expires) < time.time():
        raise Problem(403, "link_expired", "The link has expired; ask for a new one")
    runs = _runs()
    record, end = runs.get(f"run:{run_id}"), runs.get(f"end:{run_id}")
    if not record or not end or end["state"] != "succeeded":
        raise Problem(404, "not_found", "No such file")
    info = next((f for f in end["result"]["package"]["files"] if f["path"] == path), None)
    if info is None:
        raise Problem(404, "not_found", "No such file")
    size, start, stop = info["bytes"], 0, info["bytes"]
    if range_header:
        match = re.fullmatch(r"bytes=(\d*)-(\d*)", range_header.strip())
        if not match or match.groups() == ("", ""):
            raise Problem(416, "bad_range", "Only one byte range is served")
        a, b = match.groups()
        start, stop = (size - int(b), size) if a == "" else (int(a), min(size, int(b) + 1) if b else size)
        if not 0 <= start < stop <= size:
            raise Problem(416, "bad_range", f"The file has {size} bytes")
    headers = {"accept-ranges": "bytes", "content-length": str(stop - start), "content-type": "application/octet-stream"}
    if range_header:
        headers["content-range"] = f"bytes {start}-{stop - 1}/{size}"
    source = _volume(record["session_id"]).read_file(f"fennec/{record['base']}-{record['name']}.fennecmodel/{path}")

    def chunks():
        at = 0  # the volume streams from the start; bytes before the range are read and dropped
        for chunk in source:
            a, b = max(start - at, 0), min(stop - at, len(chunk))
            at += len(chunk)
            if a < b:
                yield chunk[a:b]
            if at >= stop:
                break

    return (206 if range_header else 200), headers, chunks()


def delete_session(session_id: str) -> dict:
    """Stop new writes, stop the session's runs, delete its volume whole and
    answer only once Modal no longer finds it; then forget its runs."""
    _id(session_id, "session ID")
    runs = _runs()
    runs[f"deleted:{session_id}"] = True
    own = [k.removeprefix("run:") for k, v in runs.items() if k.startswith("run:") and v["session_id"] == session_id]
    for run_id in own:
        try:
            cancel(run_id)
        except Problem:
            raise Problem(503, "not_deleted_yet", "A run of the session hasn't stopped yet; ask again") from None
    _delete_volume(session_id)
    for _ in range(60):
        if not _volume_exists(session_id):
            break
        time.sleep(1)
    else:
        raise Problem(503, "not_deleted_yet", "The session's volume still exists; ask again")
    for run_id in own:
        for key in (f"run:{run_id}", f"progress:{run_id}", f"end:{run_id}", f"claim:{run_id}", f"cancel:{run_id}"):
            runs.pop(key, None)
    runs.pop(f"dataset:{session_id}", None)
    return {"format": FORMAT, "deleted": True}


def api(secret_value: str):
    """The calls as a Starlette app, behind the bearer secret."""
    from starlette.applications import Starlette
    from starlette.concurrency import run_in_threadpool
    from starlette.exceptions import HTTPException
    from starlette.requests import Request
    from starlette.responses import JSONResponse, StreamingResponse
    from starlette.routing import Route

    expected = f"Bearer {secret_value}".encode()

    async def body_of(request: Request, limit: int) -> bytes:
        chunks, size = [], 0
        async for chunk in request.stream():
            size += len(chunk)
            if size > limit:
                raise Problem(413, "too_large", f"The body is over {limit} bytes")
            chunks.append(chunk)
        return b"".join(chunks)

    async def json_of(request: Request):
        try:
            return json.loads(await body_of(request, 64 * 2**20))
        except ValueError:
            raise Problem(400, "invalid_request", "The body must be JSON") from None

    def call(fn):
        async def endpoint(request: Request):
            if not hmac.compare_digest(request.headers.get("authorization", "").encode(), expected):
                raise Problem(401, "unauthorized", "Missing or wrong bearer secret")
            return JSONResponse(await fn(request, request.path_params))
        return endpoint

    async def download(request: Request):  # signed links carry their own proof, not the bearer secret
        p, q = request.path_params, request.query_params
        status, headers, chunks = await run_in_threadpool(open_file, p["run_id"], p["path"], q.get("expires", ""),
                                                          q.get("signature", ""), secret_value, request.headers.get("range"))
        return StreamingResponse(chunks, status_code=status, headers=headers)

    async def health(request, p):
        return {"format": FORMAT, "trainer_version": __version__}

    async def take(request, p):
        body = await body_of(request, MAX_TAKE_BYTES)
        return await run_in_threadpool(put_take, p["session_id"], p["take_id"], request.headers.get("x-sha256"), body)

    async def dataset(request, p):
        return await run_in_threadpool(put_dataset, p["session_id"], await json_of(request))

    async def frozen(request, p):
        return await run_in_threadpool(get_dataset, p["session_id"])

    async def start(request, p):
        return await run_in_threadpool(put_run, p["run_id"], await json_of(request))

    async def get_run(request, p):
        return await run_in_threadpool(run, p["run_id"])

    async def stop(request, p):
        return await run_in_threadpool(cancel, p["run_id"])

    async def links(request, p):
        host = request.headers.get("x-forwarded-host")  # behind Modal's proxy, which ends TLS, Host is the container's
        base_url = f"https://{host}/" if host else str(request.base_url)
        return await run_in_threadpool(package_links, p["run_id"], secret_value, base_url)

    async def delete(request, p):
        return await run_in_threadpool(delete_session, p["session_id"])

    def problem(request, exc: Problem):
        return JSONResponse({"error": {"code": exc.code, "message": exc.message}}, status_code=exc.status)

    def http_error(request, exc: HTTPException):
        return JSONResponse({"error": {"code": "not_found" if exc.status_code == 404 else "invalid_request",
                                       "message": str(exc.detail)}}, status_code=exc.status_code)

    def internal(request, exc: Exception):
        print(f"internal error: {type(exc).__name__}")  # never the message: it might quote text
        return JSONResponse({"error": {"code": "internal", "message": type(exc).__name__}}, status_code=500)

    return Starlette(routes=[
        Route("/v1/health", call(health), methods=["GET"]),
        Route("/v1/sessions/{session_id}/takes/{take_id}", call(take), methods=["PUT"]),
        Route("/v1/sessions/{session_id}/dataset", call(dataset), methods=["PUT"]),
        Route("/v1/sessions/{session_id}/dataset", call(frozen), methods=["GET"]),
        Route("/v1/sessions/{session_id}", call(delete), methods=["DELETE"]),
        Route("/v1/runs/{run_id}", call(start), methods=["PUT"]),
        Route("/v1/runs/{run_id}", call(get_run), methods=["GET"]),
        Route("/v1/runs/{run_id}/cancel", call(stop), methods=["POST"]),
        Route("/v1/runs/{run_id}/package", call(links), methods=["GET"]),
        Route("/v1/files/{run_id}/{path}", download, methods=["GET"]),
    ], exception_handlers={Problem: problem, HTTPException: http_error, Exception: internal})


class _Publisher:
    """Writes a run's progress to the Dict from a thread of its own, the newest value winning: a slow or
    failing write never holds up or fails training. The run's end is written directly, not through this."""

    def __init__(self, runs, key: str):
        self.runs, self.key, self.latest, self.closing = runs, key, None, False
        self.lock, self.ready = threading.Lock(), threading.Event()
        self.thread = threading.Thread(target=self._write, daemon=True)
        self.thread.start()

    def publish(self, value: dict) -> None:
        with self.lock:
            self.latest = value
            self.ready.set()

    def _write(self) -> None:
        while True:
            self.ready.wait()
            with self.lock:
                value, self.latest = self.latest, None
                self.ready.clear()
            if value is not None:
                try:
                    self.runs[self.key] = value
                except Exception as exc:  # progress is best-effort; named only
                    print(f"progress not written: {type(exc).__name__}")
            if self.closing and self.latest is None:
                return

    def close(self, timeout: float = 10) -> None:
        """Writes what is left, waiting at most `timeout` seconds."""
        self.closing = True
        self.ready.set()
        self.thread.join(timeout)


# A Modal Server, not a web Function: Modal keeps a Function's inputs, a web
# Function's request bodies included, for up to 7 days, while a Server's
# requests are "never written to disk" (docs/fine-tuning.md#what-deletion-means-on-modal).
@app.server(image=web_image, secrets=[secret], cpu=1, memory=2048, target_concurrency=20, unauthenticated=True, name="api")
class Api:  # unauthenticated for Modal's proxy: the bearer secret is checked here
    @modal.enter()
    def start(self):
        import threading

        import uvicorn

        if len(os.environ["FENNEC_TRAINER_SECRET"]) < 32:
            raise RuntimeError("The bearer secret must be at least 32 characters")
        server = uvicorn.Server(uvicorn.Config(api(os.environ["FENNEC_TRAINER_SECRET"]), host="0.0.0.0", port=8000))
        threading.Thread(target=server.run, daemon=True).start()


# One container per run, gone when it returns; Modal stops it at the run's
# max_seconds (with_options in _spawn). export_image can package Voxtral too.
@app.function(image=gpu.export_image, gpu=gpu.GPU, memory=32768, timeout=86400, single_use_containers=True)
def _run(run_id: str, session_id: str, base: str, name: str, data: str, app_name: str) -> None:
    runs, me = modal.Dict.from_name(f"{app_name}-runs"), modal.current_function_call_id()
    runs.put(f"claim:{run_id}", me, skip_if_exists=True)
    if runs.get(f"claim:{run_id}") != me or runs.get(f"cancel:{run_id}") or runs.get(f"end:{run_id}"):
        return  # another call of this run trains it, or it was cancelled before it started
    started = time.time()
    state = {"state": "running", "phase": "base", "split": None, "part": None, "started_at": started, "epoch": 0, "epochs": 0,
             "done": 0, "total": 0, "step": 0, "steps": 0, "loss": None}
    publisher = _Publisher(runs, f"progress:{run_id}")
    publisher.publish(dict(state))
    # The CLI's layout under MODELS_DIR, on local disk: the base cache and this session's volume.
    models.MODELS_DIR = WORK
    for sub, root in (("hf", BASES), ("whispercpp", BASES), ("finetunes", SESSION), ("fennec", SESSION)):
        (root / sub).mkdir(parents=True, exist_ok=True)
        (models.MODELS_DIR / sub).parent.mkdir(exist_ok=True)
        (models.MODELS_DIR / sub).symlink_to(root / sub)

    written, lock = [0.0], threading.Lock()

    def progress(phase, **numbers):  # finetune.train's phases and numbers, never text
        """Published when the phase, the split it scores or its part changes, else at most every
        PROGRESS_SECONDS."""
        if "loss" in numbers:
            numbers["loss"] = round(numbers["loss"], 4)
        with lock:  # also called from the download's watcher
            new = phase != state["phase"] or any(numbers.get(k, state[k]) != state[k] for k in ("split", "part"))
            if phase != state["phase"]:
                state.update(split=None, part=None)
            if new:
                state.update(done=0, total=0)  # a phase's, split's or part's counts are its own
            state.update(phase=phase, **numbers)
            if new or time.monotonic() - written[0] >= PROGRESS_SECONDS:
                written[0] = time.monotonic()
                publisher.publish(dict(state))

    try:
        trained = finetune.train(base, name, SESSION / data, progress=progress)
        left_out = {"long_left_out": trained.get("skipped", {}).get("long_unsplittable", 0)}  # a count, from the manifest
        if trained["best_epoch"] == 0:
            end = {"state": "no_improvement", "error": None, "result": None, **left_out}
        else:
            publisher.publish({**state, "state": "packaging", "phase": "packaging", "split": None, "part": None, "done": 0, "total": 0})
            if models.BASES[base]["family"] == "whisper":
                manifest = json.loads((package.export_fennec(base, name) / "manifest.json").read_text())
            else:
                manifest = gpu.package_voxtral(name)
            end = {"state": "succeeded", "error": None, **left_out,
                   "result": {"heldout_wer": trained["heldout_wer"], "package": {"manifest": manifest, "files": manifest["files"]}}}
    except Exception as exc:  # our own messages never quote text; others are named only
        message = str(exc) if isinstance(exc, ValueError) else type(exc).__name__
        print(f"run failed: {type(exc).__name__}")
        end = {"state": "failed", "error": {"code": "training_failed", "message": message[:500]}, "result": None}
    finally:  # the adapter, the package and any newly cached base, before the end is reported
        for volume_name in (f"{app_name}-{session_id}", f"{app_name}-bases"):
            modal.Volume.from_name(volume_name).commit()
        publisher.close()
    runs.put(f"end:{run_id}", {**end, "finished_at": time.time()}, skip_if_exists=True)  # written here, never dropped
