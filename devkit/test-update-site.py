"""Exercise the public site and publisher through HTTP with an isolated database."""
import base64
import http.cookiejar
import json
import os
from pathlib import Path
import re
import secrets
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request


def exercise(base, password, client, database):
    jar = http.cookiejar.CookieJar()
    browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    auth = "Basic " + base64.b64encode(("admin:" + password).encode()).decode()

    def request(path, form=None, authenticated=False, expected=200):
        headers = {"Authorization": auth} if authenticated else {}
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        req = urllib.request.Request(base + path, headers=headers, data=data)
        try:
            response = browser.open(req, timeout=6)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            body = response.read().decode()
            assert response.status == expected, (path, response.status, expected)
            return body

    def policy(build, required):
        obj = json.loads(request("/api.php"))
        assert obj.keys() == {"schema", "appId", "release"} and obj["schema"] == 1 and obj["appId"] == "com.YiChen.LDDMH"
        row = obj["release"]
        assert (row is None if build == 0 else row["build"] == build and row["required"] is required and "revision" not in row)
        if client:
            subprocess.run([client, base + "/api.php", str(build), "required" if required else "optional"], check=True, timeout=12)

    def fields():
        page = request("/admin.php", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("revision", "csrf")}

    def publish(data, expected=200):
        return request("/admin.php", data, authenticated=True, expected=expected)

    assert "尚未发布" in request("/")
    request("/admin.php", expected=401)
    policy(0, False)
    draft = dict(fields(), version="0.7.80", build="102", mode="optional",
                 downloadURL="https://downloads.example.test/app-102.tipa", notes="深色外观 & <新版>")
    publish(dict(draft, csrf="invalid"), 403)
    publish(dict(draft, downloadURL="http://downloads.example.test/app.tipa"), 422)
    publish(dict(draft, build="0"), 422)
    assert "已发布" in publish(draft)
    policy(102, False)
    assert "&lt;新版&gt;" in request("/")
    publish(draft, 409)
    publish(dict(draft, **fields()) | {"mode": "required"})
    policy(102, True)
    publish(dict(draft, **fields()) | {"build": "101"}, 422)
    publish(dict(draft, **fields()))
    policy(102, False)
    publish(dict(draft, **fields()) | {"version": "0.7.81", "build": "103", "mode": "required"})
    policy(103, True)
    database.rename(database.with_suffix(".saved"))
    database.mkdir()
    assert json.loads(request("/api.php", expected=503)) == {"error": "release_unavailable"}
    print("HTTP publisher: auth, CSRF, validation, stale revision, monotonic build, live optional/required edits and download page passed")


def main():
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="ik-release-") as tmp:
        password = secrets.token_urlsafe(24)
        env = dict(os.environ, IK_UPDATE_DB=str(Path(tmp) / "release.db"), IK_UPDATE_ADMIN_PASSWORD=password)
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        addr = f"127.0.0.1:{port}"
        with open(Path(tmp) / "php.log", "wb") as log:
            server = subprocess.Popen(["php", "-d", f"session.save_path={tmp}", "-S", addr, "-t", str(root / "update-site/public")],
                                      env=env, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
            try:
                for _ in range(50):
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=.2):
                            break
                    except OSError:
                        if server.poll() is not None:
                            raise RuntimeError("PHP test server exited before startup")
                        time.sleep(.05)
                exercise("http://" + addr, password, sys.argv[1] if len(sys.argv) > 1 else None, Path(env["IK_UPDATE_DB"]))
            finally:
                server.terminate()
                try:
                    server.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)


if __name__ == "__main__":
    main()
