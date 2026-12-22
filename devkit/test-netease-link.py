"""Two temporary failures, then the real client's three-step binding check."""
import http.server
from pathlib import Path
import subprocess
import sys
import threading
import time


class Handler(http.server.BaseHTTPRequestHandler):
    calls = []

    def do_GET(self):
        last = self.path.rsplit("/", 1)[-1]
        assert self.path == "/v1/local/" + last and last in ("snapshot", "lyrics")
        self.calls.append((last, time.monotonic()))
        ok = len(self.calls) > 2
        fixture = "snapshot" if last == "snapshot" else "characters"
        body = (Path("devkit/fixtures/netease-link") / (fixture + ".json")).read_bytes() if ok else b""
        self.send_response(200 if ok else 503)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_):
        pass


with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        subprocess.run([sys.argv[1], str(server.server_port)], timeout=12, check=True)
    finally:
        server.shutdown()
        worker.join(timeout=2)
        assert not worker.is_alive()

calls = Handler.calls
assert [name for name, _ in calls] == ["snapshot", "snapshot", "snapshot", "lyrics", "snapshot"]
assert calls[1][1] - calls[0][1] >= 0.85 and calls[2][1] - calls[1][1] >= 1.75
print("NetEase HTTP: backoff 0.9s / 1.8s, snapshot -> lyrics (once) -> snapshot, shutdown passed")
