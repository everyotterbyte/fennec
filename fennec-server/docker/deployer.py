"""The deployer (compose.yaml): deploys the training code this server shipped with to the user's
Modal account, and removes it again. Reached only by the Convex functions inside the Docker network
(settings.ts), with the shared secret in /secrets/deployer; it publishes no port.

  GET  /version     {"version"}: fennec-trainer's version and a digest of its code, made at build time
  POST /jobs        {"action": "deploy" | "remove", "app", "token_id", "token_secret", "trainer_secret"}
                    starts a job; 202 {"job"}; 409 {"error": "busy"} while a job for that app runs
  GET  /jobs/<id>   {"state": "running" | "done" | "failed", "url"?, "version"?, "error"?}

Deploying runs `python -m fennec_trainer.deploy --app NAME` (fennec-trainer/docs/fine-tuning.md#deploying)
with the token in MODAL_TOKEN_ID and MODAL_TOKEN_SECRET and the trainer's secret in
FENNEC_TRAINER_SECRET, never on a command line. Removing stops the app and deletes its Dict and every
volume named after it. Nothing secret is logged or returned: errors are the tool's last lines with
every secret replaced.
"""

import hmac
import json
import os
import re
import subprocess
import threading
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

SECRET = open("/secrets/deployer").read().strip()
VERSION = open("/trainer/VERSION").read().strip()
APP = re.compile(r"fennec-[0-9a-f]{10}")  # the names settings.ts makes: never the CLI's or the dev instance's
TOKEN_ID = re.compile(r"ak-[A-Za-z0-9]{10,64}")
TOKEN_SECRET = re.compile(r"as-[A-Za-z0-9]{10,64}")
jobs: dict[str, dict] = {}
running: set[str] = set()  # the apps with a job going: one at a time, so a removal never overlaps a deploy
lock = threading.Lock()


def run(args: list[str], env: dict, secrets: list[str], timeout: int = 1800) -> str:
    home = f"/tmp/{uuid.uuid4().hex}"  # no profile file: credentials come from the environment only
    os.makedirs(home)
    full = {"PATH": os.environ["PATH"], "HOME": home, "PYTHONPATH": "/trainer", "PYTHONUNBUFFERED": "1", **env}
    p = subprocess.run(args, env=full, cwd="/trainer", capture_output=True, text=True, timeout=timeout)
    if p.returncode != 0:
        tail = "\n".join((p.stderr or p.stdout).strip().splitlines()[-5:])
        for s in secrets:
            tail = tail.replace(s, "…")
        raise RuntimeError(tail[-500:] or f"exit {p.returncode}")
    return p.stdout


def job(job_id: str, body: dict) -> None:
    secrets = [body["token_id"], body["token_secret"], body["trainer_secret"]]
    env = {"MODAL_TOKEN_ID": body["token_id"], "MODAL_TOKEN_SECRET": body["token_secret"]}
    app = body["app"]
    try:
        if body["action"] == "deploy":
            out = run(["python", "-m", "fennec_trainer.deploy", "--app", app], {**env, "FENNEC_TRAINER_SECRET": body["trainer_secret"]}, secrets)
            urls = [line.strip() for line in out.splitlines() if line.strip().startswith("https://")]
            if not urls:
                raise RuntimeError("the deploy printed no URL")
            jobs[job_id] = {"state": "done", "url": urls[-1], "version": VERSION}
        else:
            modal = ["python", "-m", "modal"]
            try:
                run([*modal, "app", "stop", "-y", app], env, secrets, 300)
            except RuntimeError as e:
                if "not found" not in str(e).lower():
                    raise
            run([*modal, "dict", "delete", "--allow-missing", "-y", f"{app}-runs"], env, secrets, 300)
            for v in json.loads(run([*modal, "volume", "list", "--json"], env, secrets, 300)):
                name = v.get("name") or ""
                if name.startswith(f"{app}-"):
                    run([*modal, "volume", "delete", "--allow-missing", "-y", name], env, secrets, 300)
            jobs[job_id] = {"state": "done"}
        print(f"job {job_id}: {body['action']} {app} done", flush=True)
    except Exception as e:  # noqa: BLE001: the job's error is its answer
        message = str(e) if isinstance(e, RuntimeError) else type(e).__name__
        jobs[job_id] = {"state": "failed", "error": message}
        print(f"job {job_id}: {body['action']} {app} failed", flush=True)
    finally:
        with lock:
            running.discard(app)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args) -> None:  # no request log
        pass

    def answer(self, status: int, body: dict) -> None:
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def authorized(self) -> bool:
        return hmac.compare_digest(self.headers.get("Authorization", "").encode(), f"Bearer {SECRET}".encode())

    def do_GET(self) -> None:
        if not self.authorized():
            return self.answer(401, {"error": "unauthorized"})
        if self.path == "/version":
            return self.answer(200, {"version": VERSION})
        m = re.fullmatch(r"/jobs/([0-9a-f]{32})", self.path)
        if m and m.group(1) in jobs:
            return self.answer(200, jobs[m.group(1)])
        return self.answer(404, {"error": "not_found"})

    def do_POST(self) -> None:
        if not self.authorized():
            return self.answer(401, {"error": "unauthorized"})
        if self.path != "/jobs":
            return self.answer(404, {"error": "not_found"})
        try:
            body = json.loads(self.rfile.read(min(int(self.headers.get("Content-Length", "0")), 10_000)))
            ok = (body.get("action") in ("deploy", "remove") and APP.fullmatch(str(body.get("app"))) and TOKEN_ID.fullmatch(str(body.get("token_id")))
                  and TOKEN_SECRET.fullmatch(str(body.get("token_secret"))) and len(str(body.get("trainer_secret", ""))) >= 32)
        except ValueError:
            ok = False
        if not ok:
            return self.answer(400, {"error": "invalid"})
        job_id = uuid.uuid4().hex
        with lock:
            if body["app"] in running:
                return self.answer(409, {"error": "busy"})
            running.add(body["app"])
            jobs[job_id] = {"state": "running"}
        threading.Thread(target=job, args=(job_id, body), daemon=True).start()
        return self.answer(202, {"job": job_id})


if __name__ == "__main__":
    print(f"deployer: fennec-trainer {VERSION}", flush=True)
    ThreadingHTTPServer(("0.0.0.0", 8000), Handler).serve_forever()
