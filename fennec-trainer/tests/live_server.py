"""Live check of the deployed training interface (docs/fine-tuning.md#the-server-interface),
called from this Mac the way the Fennec server calls it. Costs Modal credit;
pytest never collects it. macOS only (the clips are made with `say`).

    export FENNEC_TRAINER_SECRET=...      # the secret the app was deployed with
    uv run python -m tests.live_server URL WORKDIR [--skip-cancel] [--skip-time-limit] [--voxtral]

It makes 48 short clips (24 sentences, each twice) with invented names, uploads them to a new session,
freezes the dataset, runs whisper-large-v3-turbo once (a repeated PUT starts
nothing), downloads the package in two ranges, checks it against the app's
spec, optionally trains and packages Voxtral and checks that package as the
app's import does, recovers a start cut before its call ID was saved, stops a
run whose cancel was cut before Modal was asked, shows the time limit, then deletes the
session and checks the volume is gone and the links are dead. It prints no
text, only IDs and numbers.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import time
import uuid
from pathlib import Path

import httpx
import modal

NAMES = ["Zorvex", "Quillmar", "Brintaloo", "Kesswick", "Thoravin", "Mallorquin", "Vexbridge", "Oonagh"]
VERBS = ["called", "emailed", "visited", "thanked", "invited", "warned", "paid", "met"]
PLACES = ["at the harbor", "before lunch", "on Tuesday", "near the station", "after the meeting", "in Glenmorrow"]


def texts() -> list[str]:
    """24 sentences in which the invented names recur, each said twice (both land in the same slice)."""
    return [f"{NAMES[i % 8]} {VERBS[(i * 3) % 8]} {NAMES[(i * 5 + 1) % 8]} {PLACES[i % 6]}." for i in range(48)]


def clips(workdir: Path) -> list[dict]:
    workdir.mkdir(parents=True, exist_ok=True)
    out = []
    for i, text in enumerate(texts()):
        wav = workdir / f"take{i:02}.wav"
        if not wav.exists():
            aiff = workdir / f"take{i:02}.aiff"
            subprocess.run(["say", "-v", "Albert", "-o", str(aiff), text], check=True)
            subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", str(aiff), str(wav)], check=True)
            aiff.unlink()
        body = wav.read_bytes()
        out.append({"id": f"take{i:02}", "text": text, "body": body, "sha256": hashlib.sha256(body).hexdigest()})
    return out


def check_package(package: Path) -> None:
    """The app's import checks (fennec-mac ModelFiles.validate), against its catalog."""
    catalog = json.loads((Path(__file__).parents[2] / "fennec-mac/Sources/Fennec/Resources/models.json").read_text())
    manifest = json.loads((package / "manifest.json").read_text())
    assert manifest["format"] == 1 and manifest["name"].strip() and manifest["name"] not in [m["name"] for m in catalog]
    assert isinstance(manifest["trained_on"], list) and isinstance(manifest["created_at"], str)
    base = next(m for m in catalog if m["id"] == manifest["base"])
    assert base["runtime"] == manifest["runtime"] == "transcribe.cpp" and base["model"] == "voxtral"
    paths = [f["path"] for f in manifest["files"]]
    assert paths == ["model.gguf"]  # the files transcribe.cpp's Voxtral needs, and nothing else
    for f in manifest["files"]:
        file = package / f["path"]
        assert file.stat().st_size == f["bytes"] > 0 and hashlib.sha256(file.read_bytes()).hexdigest() == f["sha256"]
    assert (package / "model.gguf").read_bytes()[:4] == b"GGUF"


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("url")
    parser.add_argument("workdir", type=Path)
    parser.add_argument("--skip-cancel", action="store_true")
    parser.add_argument("--skip-time-limit", action="store_true")
    parser.add_argument("--voxtral", action="store_true", help="also train and package Voxtral (about $1)")
    args = parser.parse_args()
    url = args.url.rstrip("/")
    app_name = url.split("--")[1].split(".")[0].removesuffix("-api")  # https://<workspace>--<app>-api[.region].modal.direct
    auth = {"authorization": f"Bearer {os.environ['FENNEC_TRAINER_SECRET']}"}
    http = httpx.Client(timeout=600, headers=auth)
    t0 = time.monotonic()

    def say(*parts):
        print(f"[{time.monotonic() - t0:7.1f}s]", *parts, flush=True)

    def call(method, path, expect=200, **kw):
        r = http.request(method, url + path, **kw)
        while r.status_code == 503 and "no upstreams" in r.text:  # Modal's proxy while no container is up yet
            time.sleep(2)
            r = http.request(method, url + path, **kw)
        assert r.status_code == expect, (method, path, r.status_code, r.text[:300])
        return r.json()

    say("health", call("GET", "/v1/health"))
    assert httpx.get(url + "/v1/health").status_code == 401
    takes = clips(args.workdir)
    sid = "live-" + uuid.uuid4().hex[:12]
    say("session", sid, "uploading", len(takes), "takes,", sum(len(t["body"]) for t in takes), "bytes")
    for t in takes:
        call("PUT", f"/v1/sessions/{sid}/takes/{t['id']}", content=t["body"], headers={"x-sha256": t["sha256"]})
    body = {"format": 1, "language": "en", "takes": [{k: t[k] for k in ("id", "text", "sha256")} for t in takes]}
    frozen = call("PUT", f"/v1/sessions/{sid}/dataset", json=body)
    say("frozen:", {k: len(frozen[k]) for k in ("train", "dev", "heldout")}, frozen["skipped"])
    assert call("PUT", f"/v1/sessions/{sid}/dataset", json=body) == frozen
    say("freeze again: same answer; other takes:",
        call("PUT", f"/v1/sessions/{sid}/dataset", 409, json={**body, "takes": body["takes"][1:]})["error"]["code"],
        "; late upload:", call("PUT", f"/v1/sessions/{sid}/takes/late", 409, content=takes[0]["body"],
                               headers={"x-sha256": takes[0]["sha256"]})["error"]["code"])

    def start(run_id, name, max_seconds, base="whisper-large-v3-turbo"):
        spec = {"format": 1, "session_id": sid, "base": base, "name": name, "max_seconds": max_seconds}
        return spec, call("PUT", f"/v1/runs/{run_id}", json=spec)

    def wait(run_id, until):
        last = None
        while True:
            r = call("GET", f"/v1/runs/{run_id}")
            now = (r["state"], r["step"], r["gpu_seconds"] // 30)
            if now != last:
                say(run_id, r["state"], f"step {r['step']}/{r['steps']}", "loss", r["loss"], "gpu_seconds", r["gpu_seconds"])
                last = now
            if until(r):
                return r
            time.sleep(5)

    run_a = f"{sid}-a"
    spec, first = start(run_a, "v1", 900)
    again = call("PUT", f"/v1/runs/{run_a}", json=spec)
    say("repeated PUT of", run_a, "->", again["state"], "(same run; nothing new started)")
    done = wait(run_a, lambda r: r["state"] in ("succeeded", "failed", "cancelled", "no_improvement"))
    say("run A ended:", done["state"], done["error"], "gpu_seconds", done["gpu_seconds"],
        "heldout_wer", done["result"] and done["result"]["heldout_wer"])
    if done["state"] == "succeeded":
        links = call("GET", f"/v1/runs/{run_a}/package")
        manifest = done["result"]["package"]["manifest"]
        say("manifest:", json.dumps(manifest))
        assert manifest["format"] == 1 and manifest["base"] == "whisper-large-v3-turbo" and manifest["runtime"] == "whisper.cpp"
        assert [f["path"] for f in manifest["files"]] == ["ggml-model.bin"] and isinstance(manifest["trained_on"], list)
        assert set(manifest) == {"format", "name", "base", "runtime", "files", "trained_on", "heldout_wer", "created_at"}
        for f in links["files"]:
            target = args.workdir / f["path"]
            half = f["bytes"] // 2
            t1 = time.monotonic()
            with httpx.stream("GET", f["url"], headers={"range": f"bytes=0-{half - 1}"}, timeout=600) as r, \
                    open(target, "wb") as out:
                assert r.status_code == 206, r.status_code
                for chunk in r.iter_bytes():
                    out.write(chunk)
            say("first range:", target.stat().st_size, "bytes in", round(time.monotonic() - t1, 1), "s; resuming")
            t1 = time.monotonic()
            with httpx.stream("GET", f["url"], headers={"range": f"bytes={target.stat().st_size}-"}, timeout=600) as r, \
                    open(target, "ab") as out:
                assert r.status_code == 206 and r.headers["content-range"].endswith(f"/{f['bytes']}"), r.headers
                for chunk in r.iter_bytes():
                    out.write(chunk)
            digest = hashlib.sha256(target.read_bytes()).hexdigest()
            say("resumed in", round(time.monotonic() - t1, 1), "s:", target.stat().st_size, "bytes; sha256 matches:",
                digest == f["sha256"] == next(m["sha256"] for m in manifest["files"] if m["path"] == f["path"]))
            assert digest == f["sha256"] and target.stat().st_size == f["bytes"]
        (args.workdir / "manifest.json").write_text(json.dumps(manifest, indent=2))
        dead_link = links["files"][0]["url"]
    else:
        dead_link = None

    if args.voxtral:
        run_v = f"{sid}-v"
        start(run_v, "vx1", 2700, "voxtral-mini-3b")
        done = wait(run_v, lambda r: r["state"] in ("succeeded", "failed", "cancelled", "no_improvement"))
        say("Voxtral ended:", done["state"], done["error"], "gpu_seconds", done["gpu_seconds"],
            "heldout_wer", done["result"] and done["result"]["heldout_wer"])
        if done["state"] == "succeeded":
            manifest = done["result"]["package"]["manifest"]
            say("manifest:", json.dumps(manifest))
            package = args.workdir / "vx1.fennecmodel"
            package.mkdir(exist_ok=True)
            for f in call("GET", f"/v1/runs/{run_v}/package")["files"]:
                with httpx.stream("GET", f["url"], timeout=600) as r, open(package / f["path"], "wb") as out:
                    assert r.status_code == 200, r.status_code
                    for chunk in r.iter_bytes():
                        out.write(chunk)
            (package / "manifest.json").write_text(json.dumps(manifest, indent=2))
            check_package(package)
            say("Voxtral package passes the app's import checks:", package)

    if not args.skip_cancel:
        # A start cut after its run was recorded and its call spawned, before the call's ID was saved.
        run_b = f"{sid}-b"
        runs = modal.Dict.from_name(f"{app_name}-runs")
        spec = {"format": 1, "session_id": sid, "base": "whisper-large-v3-turbo", "name": "v2", "max_seconds": 900}
        data = runs[f"dataset:{sid}"]["data"]
        runs[f"run:{run_b}"] = {**spec, "id": run_b, "data": data, "created_at": time.time(), "call_id": None}
        volumes = {"/session": modal.Volume.from_name(f"{app_name}-{sid}", version=2),
                   "/bases": modal.Volume.from_name(f"{app_name}-bases", version=2)}
        orphan = modal.Function.from_name(app_name, "_run").with_options(volumes=volumes, timeout=900).spawn(
            run_b, sid, spec["base"], spec["name"], data, app_name).object_id
        say("cut start: run recorded, call", orphan, "spawned, its ID never saved; GET:", call("GET", f"/v1/runs/{run_b}")["state"])
        say("PUT again:", call("PUT", f"/v1/runs/{run_b}", json=spec)["state"], "; spawned", runs[f"run:{run_b}"]["call_id"])
        wait(run_b, lambda r: r["state"] == "running")
        calls, claim = {orphan, runs[f"run:{run_b}"]["call_id"]}, runs[f"claim:{run_b}"]
        (other,) = calls - {claim}
        say("claimed by", claim, "; the other call", other, "returned", modal.FunctionCall.from_id(other).get(timeout=600),
            "without training")
        # A cancel cut after it was recorded, before Modal was asked to stop the call.
        runs[f"cancel:{run_b}"] = True
        before = call("GET", f"/v1/runs/{run_b}")
        time.sleep(15)
        after = call("GET", f"/v1/runs/{run_b}")
        say("cancel recorded, stop never sent:", before["state"], before["gpu_seconds"], "->", after["state"], after["gpu_seconds"])
        assert after["state"] == "running" and after["gpu_seconds"] > before["gpu_seconds"]
        t1 = time.monotonic()
        r = call("POST", f"/v1/runs/{run_b}/cancel")
        say("POST cancel:", r["state"], "gpu_seconds", r["gpu_seconds"], "in", round(time.monotonic() - t1, 1), "s")
        assert r["state"] == "cancelled"
        for c in calls:
            try:
                modal.FunctionCall.from_id(c).get(timeout=0)
                say(c, "returned")
            except modal.exception.FunctionTimeoutError:
                raise
            except TimeoutError:
                raise AssertionError(f"{c} still running") from None
            except (Exception, modal.exception.InputCancellation) as exc:
                say(c, "ended:", type(exc).__name__)
        time.sleep(20)
        r2 = call("GET", f"/v1/runs/{run_b}")
        say("20 s later:", r2["state"], "step", r2["step"], "gpu_seconds", r2["gpu_seconds"])
        assert r2["gpu_seconds"] == r["gpu_seconds"]
    if not args.skip_time_limit:
        run_c = f"{sid}-c"
        start(run_c, "v3", 60)
        r = wait(run_c, lambda r: r["state"] in ("succeeded", "failed", "cancelled", "no_improvement"))
        say("time limit:", r["state"], r["error"], "gpu_seconds", r["gpu_seconds"])
        assert r["error"]["code"] == "time_limit"

    if dead_link:  # a fresh link, so it is dead because of the delete, not its expiry
        dead_link = call("GET", f"/v1/runs/{run_a}/package")["files"][0]["url"]
    t1 = time.monotonic()
    say("delete:", call("DELETE", f"/v1/sessions/{sid}"), "in", round(time.monotonic() - t1, 1), "s")
    try:
        modal.Volume.from_name(f"{app_name}-{sid}").hydrate()
        say("volume still exists!")
        return 1
    except modal.exception.NotFoundError:
        say("volume", f"{app_name}-{sid}", "not found")
    say("run after delete:", call("GET", f"/v1/runs/{run_a}", 404)["error"]["code"])
    if dead_link:
        r = httpx.get(dead_link, headers={"range": "bytes=0-9"})
        say("package link after delete:", r.status_code)
        assert r.status_code == 404
    say("delete again:", call("DELETE", f"/v1/sessions/{sid}"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
