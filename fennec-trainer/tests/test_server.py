"""The training interface a Fennec server calls (fennec_trainer/server.py,
docs/fine-tuning.md#the-server-interface), against fake Modal volumes, Dict
and function calls: no keys, models or network."""

from __future__ import annotations

import hashlib
import io
import json
import threading
from types import SimpleNamespace

import modal
import numpy as np
import pytest
import soundfile as sf
from starlette.testclient import TestClient

from fennec_trainer import export, server

from .conftest import FakeVolume, distinct_texts

SECRET = "s" * 40
AUTH = {"authorization": f"Bearer {SECRET}"}


class FakeDict(dict):
    def put(self, key, value, *, skip_if_exists=False):
        if skip_if_exists and key in self:
            return False
        self[key] = value
        return True


class Modal:
    """The volumes, the runs Dict, and each spawned run's call."""

    def __init__(self, monkeypatch):
        self.volumes: dict[str, FakeVolume] = {}
        self.runs = FakeDict()
        self.spawned, self.cancelled, self.outcome = [], [], TimeoutError()  # still running
        self.stopped = set()  # calls Modal ended on cancel
        self.cancel_error, self.confirms, self.crash = None, True, None  # a failing stop; Modal confirming it; a cut start
        monkeypatch.setattr(server, "_volume", self.volume)
        monkeypatch.setattr(server, "_volume_exists", lambda sid: sid in self.volumes)
        monkeypatch.setattr(server, "_delete_volume", lambda sid: self.volumes.pop(sid, None))
        monkeypatch.setattr(server, "_runs", lambda: self.runs)
        monkeypatch.setattr(server, "_spawn", self.spawn)
        monkeypatch.setattr(server, "_call", lambda call_id: SimpleNamespace(
            get=lambda timeout: self.get(call_id), cancel=lambda terminate_containers: self.cancel(call_id, terminate_containers)))
        monkeypatch.setattr(server.time, "sleep", lambda seconds: None)

    def volume(self, sid, create=False):
        if create:
            self.volumes.setdefault(sid, FakeVolume())
        if sid not in self.volumes:
            raise modal.exception.NotFoundError(sid)
        return self.volumes[sid]

    def spawn(self, record):
        if self.crash == "before":
            raise ConnectionError("cut before the spawn")
        self.spawned.append(record)
        if self.crash == "after":
            raise ConnectionError("cut after the spawn, before its call ID was saved")
        return f"call-{len(self.spawned)}"

    def cancel(self, call_id, terminate_containers):
        if self.cancel_error:
            raise self.cancel_error
        self.cancelled.append((call_id, terminate_containers))
        if self.confirms:
            self.stopped.add(call_id)

    def get(self, call_id):
        if call_id in self.stopped:
            raise modal.exception.RemoteError("cancelled")  # what Modal raised live
        if isinstance(self.outcome, BaseException):
            raise self.outcome
        return self.outcome


@pytest.fixture()
def fake(monkeypatch):
    return Modal(monkeypatch)


@pytest.fixture()
def client():
    return TestClient(server.api(SECRET))


def wav(level: float, seconds: float = 0.5) -> bytes:
    buf = io.BytesIO()
    sf.write(buf, np.full(int(16000 * seconds), level), 16000, subtype="PCM_16", format="WAV")
    return buf.getvalue()


def upload(client, sid, tid, body):
    return client.put(f"/v1/sessions/{sid}/takes/{tid}", content=body,
                      headers={**AUTH, "x-sha256": hashlib.sha256(body).hexdigest()})


def session(client, sid="s1", n=60):
    """Uploads n takes; returns the dataset body that freezes them."""
    takes = []
    for i, text in enumerate(distinct_texts(n)):
        body = wav(0.1 + i / 1000)
        assert upload(client, sid, f"t{i}", body).status_code == 200
        takes.append({"id": f"t{i}", "text": text, "sha256": hashlib.sha256(body).hexdigest()})
    return {"format": 1, "language": "en", "takes": takes}


RUN = {"format": 1, "session_id": "s1", "base": "whisper-large-v3-turbo", "name": "v1", "max_seconds": 900}


def frozen_run(client, fake):
    assert client.put("/v1/sessions/s1/dataset", json=session(client), headers=AUTH).status_code == 200
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).status_code == 200


def test_every_call_needs_the_bearer_secret(client, fake):
    assert client.get("/v1/health", headers=AUTH).json() == {"format": 1, "trainer_version": "0.1.0"}
    for headers in ({}, {"authorization": "Bearer wrong"}, {"authorization": SECRET}):
        r = client.get("/v1/health", headers=headers)
        assert r.status_code == 401 and r.json()["error"]["code"] == "unauthorized"
    assert client.put("/v1/runs/r1", json=RUN).status_code == 401
    assert client.delete("/v1/sessions/s1").status_code == 401
    assert fake.spawned == [] and fake.runs == {}
    assert client.get("/v1/nowhere", headers=AUTH).json()["error"]["code"] == "not_found"


def test_a_take_is_stored_in_its_sessions_own_volume_only_if_its_checksum_and_audio_check(client, fake):
    body = wav(0.2)
    r = upload(client, "s1", "t1", body)
    assert r.json() == {"format": 1, "take_id": "t1", "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()}
    assert fake.volumes["s1"].files == {"takes/t1.wav": body} and "s2" not in fake.volumes
    sha = hashlib.sha256(body).hexdigest()
    for sid, tid, headers, content, code in [
        ("s1", "t2", {"x-sha256": "0" * 64}, body, "checksum_mismatch"),
        ("s1", "t2", {"x-sha256": sha.upper()}, body, "invalid_request"),
        ("s1", "t2", {}, body, "invalid_request"),
        ("s1", ".hidden", {"x-sha256": sha}, body, "invalid_request"),
        ("s 1", "t2", {"x-sha256": sha}, body, "invalid_request"),
        ("s1", "t2", {"x-sha256": hashlib.sha256(b"not a wav").hexdigest()}, b"not a wav", "invalid_audio"),
    ]:
        r = client.put(f"/v1/sessions/{sid}/takes/{tid}", content=content, headers={**AUTH, **headers})
        assert (r.status_code, r.json()["error"]["code"]) == (400, code)
    assert list(fake.volumes["s1"].files) == ["takes/t1.wav"]


def test_the_dataset_is_frozen_and_split_once(client, fake):
    body = session(client)
    first = client.put("/v1/sessions/s1/dataset", json=body, headers=AUTH).json()
    texts = {t["id"]: t["text"] for t in body["takes"]}
    assert all(export._slice(texts[i]) == k for k in ("dev", "heldout") for i in first[k])
    assert first["dev"] and first["heldout"] and len(first["train"]) + first["skipped"]["near_dev_or_heldout"] \
        + len(first["dev"]) + len(first["heldout"]) == 60
    files = fake.volumes["s1"].files
    data = fake.runs["dataset:s1"]["data"]
    selection = json.loads(files[f"{data}/takes.json"])
    assert [t["id"] for t in selection["dev"]] == first["dev"]
    assert sf.info(io.BytesIO(files[f"{data}/{first['dev'][0]}.wav"])).samplerate == 16000
    # The same body again answers the same, as does reading it; another one, or a new take, is refused.
    assert client.put("/v1/sessions/s1/dataset", json=body, headers=AUTH).json() == first
    assert client.get("/v1/sessions/s1/dataset", headers=AUTH).json() == first
    other = {**body, "takes": body["takes"][1:]}
    assert client.put("/v1/sessions/s1/dataset", json=other, headers=AUTH).status_code == 409
    assert upload(client, "s1", "late", wav(0.3)).json()["error"]["code"] == "dataset_frozen"
    # The split depends only on the texts: another session with the same takes splits them alike.
    again = client.put("/v1/sessions/s2/dataset", json=session(client, "s2"), headers=AUTH).json()
    assert {k: again[k] for k in ("train", "dev", "heldout")} == {k: first[k] for k in ("train", "dev", "heldout")}


@pytest.mark.parametrize("change, status, code", [
    (lambda b: b.update(format=2), 400, "unsupported_format"),
    (lambda b: b.update(language="bg"), 400, "unsupported_language"),
    (lambda b: b.update(extra=1), 400, "invalid_request"),
    (lambda b: b["takes"][0].update(text=" "), 400, "invalid_request"),
    (lambda b: b["takes"][1].update(id="t0"), 400, "invalid_request"),
    (lambda b: b["takes"].append({"id": "never", "text": "Never sent.", "sha256": "a" * 64}), 409, "missing_take"),
    (lambda b: b["takes"][0].update(sha256="a" * 64), 409, "checksum_mismatch"),
    (lambda b: b.update(takes=b["takes"][:3]), 422, "too_few_takes"),
])
def test_a_wrong_dataset_freezes_nothing(client, fake, change, status, code):
    body = session(client)
    change(body)
    r = client.put("/v1/sessions/s1/dataset", json=body, headers=AUTH)
    assert (r.status_code, r.json()["error"]["code"]) == (status, code)
    assert "dataset:s1" not in fake.runs
    assert client.get("/v1/sessions/s1/dataset", headers=AUTH).json()["error"]["code"] == "not_found"
    assert upload(client, "s1", "more", wav(0.3)).status_code == 200  # still open


def test_a_run_starts_once_per_run_id(client, fake):
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).json()["error"]["code"] == "dataset_not_frozen"
    frozen_run(client, fake)
    again = client.put("/v1/runs/r1", json=RUN, headers=AUTH).json()
    assert len(fake.spawned) == 1 and fake.spawned[0]["data"] == fake.runs["dataset:s1"]["data"]
    assert again == {"format": 1, "id": "r1", "session_id": "s1", "base": "whisper-large-v3-turbo", "name": "v1",
                     "state": "queued", "phase": None, "epoch": 0, "epochs": 0, "done": 0, "total": 0, "split": None, "part": None,
                     "long_left_out": 0,
                     "step": 0, "steps": 0, "loss": None,
                     "gpu_seconds": 0, "error": None, "result": None}
    assert client.put("/v1/runs/r1", json={**RUN, "max_seconds": 60}, headers=AUTH).json()["error"]["code"] == "run_conflict"
    assert client.put("/v1/runs/r2", json=RUN, headers=AUTH).json()["error"]["code"] == "name_taken"
    for change in ({"base": "whisper-tiny"}, {"max_seconds": 59}, {"max_seconds": 90000}, {"max_seconds": True},
                   {"name": "../v2"}, {"format": "1"}):
        assert client.put("/v1/runs/r3", json={**RUN, **change}, headers=AUTH).status_code == 400
    assert len(fake.spawned) == 1


def test_the_same_start_twice_at_once_answers_the_run_not_name_taken(client, fake, monkeypatch):
    assert client.put("/v1/sessions/s1/dataset", json=session(client), headers=AUTH).status_code == 200
    get = fake.runs.get

    def racing_get(key, default=None):  # the other request writes the run's record just after this one looked
        if key == "run:r1" and "run:r1" not in fake.runs:
            fake.runs["run:r1"] = {**RUN, "id": "r1", "data": fake.runs["dataset:s1"]["data"], "created_at": 0, "call_id": None}
            return None
        return get(key, default)

    monkeypatch.setattr(fake.runs, "get", racing_get)
    r = client.put("/v1/runs/r1", json=RUN, headers=AUTH)
    assert (r.status_code, r.json()["state"]) == (200, "queued")
    assert len(fake.spawned) == 1 and fake.runs["run:r1"]["call_id"] == "call-1"
    assert client.put("/v1/runs/r2", json=RUN, headers=AUTH).json()["error"]["code"] == "name_taken"


def test_progress_and_how_a_run_ended_are_reported(client, fake, monkeypatch):
    frozen_run(client, fake)
    clock = [1000.0]
    monkeypatch.setattr(server.time, "time", lambda: clock[0])
    fake.runs["progress:r1"] = {"state": "running", "phase": "training", "started_at": 900.0, "epoch": 2, "epochs": 8,
                                "step": 12, "steps": 64, "loss": 0.42}
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert (r["state"], r["phase"], r["epoch"], r["epochs"]) == ("running", "training", 2, 8)
    assert (r["step"], r["steps"], r["loss"], r["gpu_seconds"]) == (12, 64, 0.42, 100)
    # Past max_seconds, Modal stops the container, which can't report it: the call says so.
    fake.outcome = modal.exception.FunctionTimeoutError("timed out")
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert r["state"] == "failed" and r["error"]["code"] == "time_limit" and r["gpu_seconds"] == 900
    fake.outcome = None  # what comes later never changes how it ended
    assert client.get("/v1/runs/r1", headers=AUTH).json()["error"]["code"] == "time_limit"
    assert client.get("/v1/runs/nope", headers=AUTH).status_code == 404


def test_cancel_stops_the_container_and_is_final(client, fake):
    frozen_run(client, fake)
    r = client.post("/v1/runs/r1/cancel", headers=AUTH).json()
    assert r["state"] == "cancelled" and fake.cancelled == [("call-1", True)]
    fake.outcome = modal.exception.FunctionTimeoutError("timed out")
    assert client.post("/v1/runs/r1/cancel", headers=AUTH).json()["state"] == "cancelled"
    assert fake.cancelled == [("call-1", True)]


def test_a_failed_stop_is_retried_and_the_gpu_counts_until_modal_ended_the_call(fake, monkeypatch):
    client = TestClient(server.api(SECRET), raise_server_exceptions=False)
    frozen_run(client, fake)
    clock = [1000.0]
    monkeypatch.setattr(server.time, "time", lambda: clock[0])
    fake.runs["progress:r1"] = {"state": "running", "started_at": 900.0, "step": 12, "steps": 64, "loss": 0.42}
    fake.cancel_error = ConnectionError("Modal unreachable")
    r = client.post("/v1/runs/r1/cancel", headers=AUTH)
    assert (r.status_code, r.json()["error"]["code"]) == (500, "internal")
    clock[0] = 1300.0
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert (r["state"], r["gpu_seconds"]) == ("running", 400)  # not cancelled: its GPU still runs and counts
    fake.cancel_error, fake.confirms = None, False  # stopping is asked for, but Modal doesn't say it ended
    r = client.post("/v1/runs/r1/cancel", headers=AUTH)
    assert (r.status_code, r.json()["error"]["code"]) == (503, "not_stopped_yet")
    assert client.get("/v1/runs/r1", headers=AUTH).json()["state"] == "running"
    clock[0], fake.confirms = 1600.0, True
    r = client.post("/v1/runs/r1/cancel", headers=AUTH).json()
    assert (r["state"], r["gpu_seconds"]) == ("cancelled", 700)
    clock[0] = 5000.0
    assert client.get("/v1/runs/r1", headers=AUTH).json()["gpu_seconds"] == 700
    # Deleting the session waits for its runs to stop, too.
    assert client.put("/v1/runs/r2", json={**RUN, "name": "v2"}, headers=AUTH).json()["state"] == "queued"
    fake.confirms = False
    r = client.delete("/v1/sessions/s1", headers=AUTH)
    assert (r.status_code, r.json()["error"]["code"]) == (503, "not_deleted_yet") and "s1" in fake.volumes
    fake.confirms = True
    assert client.delete("/v1/sessions/s1", headers=AUTH).json()["deleted"] is True


@pytest.mark.parametrize("cut", ["before", "after"])
def test_a_start_cut_before_its_call_was_saved_is_started_by_asking_again(fake, monkeypatch, tmp_path, cut):
    client = TestClient(server.api(SECRET), raise_server_exceptions=False)
    assert client.put("/v1/sessions/s1/dataset", json=session(client), headers=AUTH).status_code == 200
    fake.crash = cut
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).status_code == 500
    assert client.get("/v1/runs/r1", headers=AUTH).json()["state"] == "queued"
    fake.crash = None
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).json()["state"] == "queued"
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).status_code == 200
    calls = [f"call-{i + 1}" for i in range(len(fake.spawned))]
    assert len(calls) == {"before": 1, "after": 2}[cut] and fake.runs["run:r1"]["call_id"] == calls[-1]
    # Whichever call's container starts first trains; the other returns without training.
    trained = []
    for call_id in calls:
        container(fake, monkeypatch, tmp_path, call_id, train=lambda *a, **k: trained.append(1) or {"best_epoch": 0})
    assert trained == [1] and fake.runs["claim:r1"] == "call-1"
    assert client.get("/v1/runs/r1", headers=AUTH).json()["state"] == "no_improvement"


def test_a_run_cancelled_while_its_start_was_cut_never_starts(fake):
    client = TestClient(server.api(SECRET), raise_server_exceptions=False)
    assert client.put("/v1/sessions/s1/dataset", json=session(client), headers=AUTH).status_code == 200
    fake.crash = "before"
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).status_code == 500
    assert client.post("/v1/runs/r1/cancel", headers=AUTH).json()["state"] == "cancelled"
    fake.crash = None
    assert client.put("/v1/runs/r1", json=RUN, headers=AUTH).json()["state"] == "cancelled"
    assert fake.spawned == []


class WrittenAtOnce:
    """server._Publisher without its thread, so a test reads each write as it is published."""

    def __init__(self, runs, key):
        self.runs, self.key = runs, key

    def publish(self, value):
        self.runs[self.key] = value

    def close(self):
        pass


def container(fake, monkeypatch, tmp_path, call_id, train, export=None, publisher=WrittenAtOnce):
    """The run's GPU function, run here: the Dict, volumes and training faked."""
    monkeypatch.setattr(server, "_Publisher", publisher)
    monkeypatch.setattr(server.modal.Dict, "from_name", lambda name: fake.runs)
    monkeypatch.setattr(server.modal, "current_function_call_id", lambda: call_id)
    commits = []
    monkeypatch.setattr(server.modal.Volume, "from_name", lambda name: SimpleNamespace(commit=lambda: commits.append(name)))
    root = tmp_path / call_id
    monkeypatch.setattr(server, "SESSION", root / "session")
    monkeypatch.setattr(server, "BASES", root / "bases")
    monkeypatch.setattr(server, "WORK", root / "work")
    monkeypatch.setattr(server.models, "MODELS_DIR", server.models.MODELS_DIR)  # restored afterwards
    monkeypatch.setattr(server.finetune, "train", train)
    monkeypatch.setattr(server.package, "export_fennec", export or (lambda base, name: pytest.fail("packaged")))
    server._run.local("r1", "s1", RUN["base"], RUN["name"], "data/x", "app")
    return commits


def test_the_run_function_reports_no_improvement_without_packaging(client, fake, monkeypatch, tmp_path):
    frozen_run(client, fake)
    steps = []

    def train(base, name, data, progress):
        steps.append(dict(fake.runs["progress:r1"]))
        progress("training", epoch=1, epochs=8, step=3, steps=64, loss=0.123456)
        steps.append(dict(fake.runs["progress:r1"]))
        progress("evaluating", epoch=1, epochs=8)
        steps.append(client.get("/v1/runs/r1", headers=AUTH).json())
        return {"best_epoch": 0, "heldout_wer": {"base": 0.2, "adapter": 0.3}}

    commits = container(fake, monkeypatch, tmp_path, "call-1", train)
    assert (steps[0]["state"], steps[0]["phase"]) == ("running", "base")
    assert (steps[1]["phase"], steps[1]["epoch"], steps[1]["step"], steps[1]["loss"]) == ("training", 1, 3, 0.1235)
    assert (steps[2]["phase"], steps[2]["epoch"], steps[2]["epochs"], steps[2]["step"]) == ("evaluating", 1, 8, 3)
    assert commits == ["app-s1", "app-bases"]
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert (r["state"], r["error"], r["result"], r["step"], r["phase"]) == ("no_improvement", None, None, 3, None)


def test_progress_within_a_phase_is_written_at_most_every_two_seconds(client, fake, monkeypatch, tmp_path):
    frozen_run(client, fake)
    clock, seen = [100.0], []
    monkeypatch.setattr(server.time, "monotonic", lambda: clock[0])

    def train(base, name, data, progress):
        progress("base", done=10, total=300)  # nothing written for 2 s: kept
        seen.append(dict(fake.runs["progress:r1"]))
        progress("preparing", done=1, total=40)  # a new phase: kept at once, its own counts
        for i in range(2, 41):
            progress("preparing", done=i, total=40)
        seen.append(dict(fake.runs["progress:r1"]))
        clock[0] += 2
        progress("preparing", done=40, total=40)
        seen.append(dict(fake.runs["progress:r1"]))
        progress("scoring", done=0, total=12)
        seen.append(client.get("/v1/runs/r1", headers=AUTH).json())
        return {"best_epoch": 0, "heldout_wer": {"base": 0.2, "adapter": 0.3}}

    container(fake, monkeypatch, tmp_path, "call-1", train)
    assert [(x["phase"], x["done"], x["total"]) for x in seen] == [
        ("base", 10, 300), ("preparing", 1, 40), ("preparing", 40, 40), ("scoring", 0, 12)]


def test_held_out_scoring_after_an_epochs_dev_is_published_at_once_with_its_split(client, fake, monkeypatch, tmp_path):
    frozen_run(client, fake)
    monkeypatch.setattr(server.time, "monotonic", lambda: 100.0)  # no time passes: only changes are published
    seen = []

    def train(base, name, data, progress):
        progress("evaluating", done=0, total=6, split="dev", epoch=1, epochs=8)
        for i in range(1, 7):
            progress("evaluating", done=i, total=6, split="dev", epoch=1, epochs=8)
        progress("evaluating", done=0, total=6, split="heldout", epoch=1, epochs=8)  # the same size, the other split
        seen.append(client.get("/v1/runs/r1", headers=AUTH).json())
        progress("training", epoch=2, epochs=8, step=10, steps=64)
        seen.append(client.get("/v1/runs/r1", headers=AUTH).json())
        return {"best_epoch": 0, "heldout_wer": {"base": 0.2, "adapter": 0.3}}

    container(fake, monkeypatch, tmp_path, "call-1", train)
    assert [(r["phase"], r["split"], r["done"], r["total"]) for r in seen] == [("evaluating", "heldout", 0, 6), ("training", None, 0, 0)]


def test_preparing_names_its_part_published_at_once_and_a_run_says_how_many_long_takes_it_left_out(
        client, fake, monkeypatch, tmp_path):
    frozen_run(client, fake)
    monkeypatch.setattr(server.time, "monotonic", lambda: 100.0)  # no time passes: only changes are published
    seen = []

    def look():
        r = client.get("/v1/runs/r1", headers=AUTH).json()
        seen.append((r["part"], r["done"], r["total"]))

    def train(base, name, data, progress):
        progress("preparing", part="reading", done=0, total=300)
        progress("preparing", part="reading", done=299, total=300)  # throttled
        look()
        progress("preparing", part="aligner")
        look()
        progress("preparing", part="cutting", done=0, total=145)
        look()
        progress("preparing", part="model")
        look()
        return {"best_epoch": 0, "heldout_wer": {"base": 0.2, "adapter": 0.3}, "skipped": {"silent": 1, "long_unsplittable": 19}}

    container(fake, monkeypatch, tmp_path, "call-1", train)
    assert seen == [("reading", 0, 300), ("aligner", 0, 0), ("cutting", 0, 145), ("model", 0, 0)]
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert (r["state"], r["long_left_out"], r["part"]) == ("no_improvement", 19, None)


def test_a_failing_progress_write_never_fails_the_run(client, fake, monkeypatch, tmp_path, capsys):
    frozen_run(client, fake)

    class Flaky(type(fake.runs)):
        def __setitem__(self, key, value):
            if key.startswith("progress:"):
                raise ConnectionError("the Dict is unreachable")
            super().__setitem__(key, value)

    fake.runs = Flaky(fake.runs)

    def train(base, name, data, progress):
        for i in range(50):
            progress("preparing", done=i, total=50)
        return {"best_epoch": 0, "heldout_wer": {"base": 0.2, "adapter": 0.3}}

    container(fake, monkeypatch, tmp_path, "call-1", train, publisher=server._Publisher)
    assert fake.runs["end:r1"]["state"] == "no_improvement"
    assert "progress not written: ConnectionError" in capsys.readouterr().out


def test_the_publisher_writes_the_newest_value_and_what_is_left_on_close():
    written, gate = [], threading.Event()

    class Slow(dict):
        def __setitem__(self, key, value):
            gate.wait(5)
            written.append(value)

    p = server._Publisher(Slow(), "progress:r1")
    for i in range(100):  # while the first write hangs, later values replace each other
        p.publish({"done": i})
    gate.set()
    p.close()
    assert written[-1] == {"done": 99} and len(written) <= 2


@pytest.mark.parametrize("error, message", [
    (ValueError("Too few takes for a held-out slice"), "Too few takes for a held-out slice"),
    (RuntimeError("Brintaloo called Zorvex"), "RuntimeError"),  # a message that might quote text is never passed on
])
def test_a_failed_run_says_why_without_quoting_text(client, fake, monkeypatch, tmp_path, capsys, error, message):
    frozen_run(client, fake)

    def train(*args, **kwargs):
        raise error

    commits = container(fake, monkeypatch, tmp_path, "call-1", train)
    assert commits == ["app-s1", "app-bases"]  # what was written is kept even so
    r = client.get("/v1/runs/r1", headers=AUTH).json()
    assert r["state"] == "failed" and r["error"] == {"code": "training_failed", "message": message} and r["result"] is None
    assert "Brintaloo" not in capsys.readouterr().out


def test_a_run_cancelled_before_its_container_started_trains_nothing(client, fake, monkeypatch, tmp_path):
    frozen_run(client, fake)
    assert client.post("/v1/runs/r1/cancel", headers=AUTH).json()["state"] == "cancelled"
    container(fake, monkeypatch, tmp_path, "call-1", lambda *a, **k: pytest.fail("trained"))
    assert "progress:r1" not in fake.runs


def succeed(fake, payload: bytes):
    manifest = {"format": 1, "name": "whisper-large-v3-turbo v1", "base": "whisper-large-v3-turbo",
                "runtime": "whisper.cpp", "files": [{"path": "ggml-model.bin", "bytes": len(payload),
                                                    "sha256": hashlib.sha256(payload).hexdigest()}],
                "trained_on": ["fennec-server-s1"], "heldout_wer": None, "created_at": "2026-11-25T00:00:00+00:00"}
    fake.volumes["s1"].files["fennec/whisper-large-v3-turbo-v1.fennecmodel/ggml-model.bin"] = payload
    fake.runs["end:r1"] = {"state": "succeeded", "error": None, "finished_at": 0,
                           "result": {"heldout_wer": {"base": 0.2, "adapter": 0.1},
                                      "package": {"manifest": manifest, "files": manifest["files"]}}}


def test_package_links_are_signed_short_lived_and_serve_byte_ranges(client, fake, monkeypatch):
    frozen_run(client, fake)
    assert client.get("/v1/runs/r1/package", headers=AUTH).json()["error"]["code"] == "no_package"
    payload = bytes(range(256)) * 4
    succeed(fake, payload)
    links = client.get("/v1/runs/r1/package", headers=AUTH).json()
    (file,) = links["files"]
    assert file["path"] == "ggml-model.bin" and file["bytes"] == len(payload)
    url = file["url"].removeprefix("http://testserver")
    full = client.get(url)  # no bearer secret: the signature is the proof
    assert full.status_code == 200 and full.content == payload and full.headers["accept-ranges"] == "bytes"
    part = client.get(url, headers={"range": "bytes=5-"})  # resuming after 5 bytes, across the volume's chunks
    assert part.status_code == 206 and part.content == payload[5:]
    assert part.headers["content-range"] == f"bytes 5-{len(payload) - 1}/{len(payload)}"
    assert client.get(url, headers={"range": "bytes=3-9"}).content == payload[3:10]
    assert client.get(url, headers={"range": "bytes=-4"}).content == payload[-4:]
    assert client.get(url, headers={"range": f"bytes={len(payload)}-"}).status_code == 416
    assert client.get(url, headers={"range": "bytes=0-1,4-5"}).status_code == 416
    assert client.get(url.replace("signature=", "signature=0")).json()["error"]["code"] == "bad_signature"
    assert client.get(url.replace("ggml-model.bin", "manifest.json")).json()["error"]["code"] == "bad_signature"
    later = server.time.time() + server.LINK_SECONDS + 1
    monkeypatch.setattr(server.time, "time", lambda: later)
    assert client.get(url).json()["error"]["code"] == "link_expired"


def test_deleting_a_session_removes_its_volume_and_runs_and_kills_its_links(client, fake):
    frozen_run(client, fake)
    payload = b"model bytes"
    upload(client, "s2", "t1", wav(0.2))  # another session, untouched
    succeed(fake, payload)
    url = client.get("/v1/runs/r1/package", headers=AUTH).json()["files"][0]["url"].removeprefix("http://testserver")
    assert client.delete("/v1/sessions/s1", headers=AUTH).json() == {"format": 1, "deleted": True}
    assert "s1" not in fake.volumes and "s2" in fake.volumes
    assert not [k for k in fake.runs if k.endswith(":r1") or k == "dataset:s1"]
    assert client.get("/v1/runs/r1", headers=AUTH).status_code == 404
    assert client.get(url).status_code == 404
    assert client.delete("/v1/sessions/s1", headers=AUTH).json() == {"format": 1, "deleted": True}
    assert upload(client, "s1", "t9", wav(0.2)).json()["error"]["code"] == "session_deleted"
    assert "s1" not in fake.volumes


def test_deleting_stops_a_running_run_first(client, fake):
    frozen_run(client, fake)
    assert client.delete("/v1/sessions/s1", headers=AUTH).json()["deleted"] is True
    assert fake.cancelled == [("call-1", True)]


def test_deploy_refuses_the_clis_app_and_a_short_secret(monkeypatch, capsys):
    from fennec_trainer import deploy

    monkeypatch.setenv("FENNEC_TRAINER_SECRET", SECRET)
    assert deploy.main(["--app", "fennec-trainer"]) == 1
    assert deploy.main(["--app", "Fennec_Server"]) == 1
    monkeypatch.setenv("FENNEC_TRAINER_SECRET", "short")
    assert deploy.main(["--app", "fennec-server-dev"]) == 1
    assert "FENNEC_TRAINER_SECRET" in capsys.readouterr().err
