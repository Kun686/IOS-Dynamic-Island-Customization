import http.server
import subprocess
import sys
import threading

binary = sys.argv[1]


class Handler(http.server.BaseHTTPRequestHandler):
    requests = 0

    def do_GET(self):
        assert self.path == "/v1/local/snapshot"
        type(self).requests += 1
        if self.requests == 1:
            self.send_response(503)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        body = subprocess.check_output([binary, "--fixture"], timeout=5)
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
