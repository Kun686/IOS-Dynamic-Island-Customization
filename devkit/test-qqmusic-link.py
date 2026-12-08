import http.server
import subprocess
import sys
import threading
import time
from pathlib import Path

binary = sys.argv[1]


class Handler(http.server.BaseHTTPRequestHandler):
    requests = 0
    snapshot_times = []
    lyric_requests = 0

    def do_GET(self):
        assert self.path in ("/v1/local/snapshot", "/v1/local/lyrics")
        if self.path == "/v1/local/snapshot":
            type(self).requests += 1
            self.snapshot_times.append(time.monotonic())
        else:
            type(self).lyric_requests += 1
        if self.path == "/v1/local/snapshot" and self.requests <= 2:
            self.send_response(503)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = (Path("devkit/fixtures/qqmusic-link/characters.json").read_bytes()
                if self.path == "/v1/local/lyrics"
                else subprocess.check_output([binary, "--fixture"], timeout=5))
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_args):
        pass


with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        subprocess.run([binary, str(server.server_port)], timeout=12, check=True)
    finally:
        server.shutdown()
        worker.join(timeout=2)
        assert not worker.is_alive()

assert Handler.lyric_requests == 1
assert Handler.snapshot_times[1] - Handler.snapshot_times[0] >= 0.85
assert Handler.snapshot_times[2] - Handler.snapshot_times[1] >= 1.75
print("HTTP contract: one character request per binding; failures back off 0.9s then 1.8s")
