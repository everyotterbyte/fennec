#!/usr/bin/env python3
"""Opens a scenario run for review in the browser; comments are saved to the run folder as comments.json.
    python3 Scenarios/review.py [run-folder]      (the newest run when omitted)"""
import json
import re
import sys
import webbrowser
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

here = Path(__file__).resolve().parent
done = sorted((here.parent / ".build" / "scenarios").glob("*/video.mp4"))
run = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else done[-1].parent if done else None
if not run or not (run / "video.mp4").is_file():
    sys.exit("Give a scenario run folder with a video.mp4, or run a scenario first: sh Scenarios/run.sh voice-test --audio <folder>")


class Review(SimpleHTTPRequestHandler):
    def do_GET(self):
        name = self.path.split("?")[0].lstrip("/")
        path = here / "review.html" if name == "" else run / name
        # Only the run folder's own files.
        if name and not re.fullmatch(r"[\w-][\w.-]*", name) or not path.is_file():
            return self.send_error(404)
        # Range requests let the browser seek the video.
        size = path.stat().st_size
        asked = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range", ""))
        start, end = (int(asked[1]), min(int(asked[2] or size - 1), size - 1)) if asked else (0, size - 1)
        self.send_response(206 if asked else 200)
        if asked:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.send_header("Content-Type", self.guess_type(str(path)))
        self.send_header("Content-Length", str(end - start + 1))
        self.end_headers()
        with open(path, "rb") as file:
            file.seek(start)
            try:
                self.wfile.write(file.read(end - start + 1))
            except (BrokenPipeError, ConnectionResetError):
                pass

    def do_POST(self):
        # The whole list of comments, after every change.
        try:
            comments = json.loads(self.rfile.read(int(self.headers["Content-Length"])))["comments"]
            assert self.path == "/comments" and isinstance(comments, list)
        except (ValueError, KeyError, TypeError, AssertionError):
            return self.send_error(400)
        (run / "comments.json").write_text(json.dumps({"run": run.name, "comments": comments}, indent=2))
        self.send_response(204)
        self.end_headers()

    def log_message(self, format, *args):
        pass


server = ThreadingHTTPServer(("127.0.0.1", 0), Review)
url = f"http://127.0.0.1:{server.server_address[1]}/"
print(f"Reviewing {run}\n{url}\nStop with Ctrl-C.")
webbrowser.open(url)
try:
    server.serve_forever()
except KeyboardInterrupt:
    pass
