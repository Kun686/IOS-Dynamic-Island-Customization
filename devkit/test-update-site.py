"""Exercise the public site and publisher through HTTP with an isolated database."""
import base64
import http.cookiejar
import json
import os
from pathlib import Path
import re
import secrets
import socket
import sqlite3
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

    def request(path, form=None, authenticated=False, expected=200, extra_headers=None):
        headers = {"Authorization": auth} if authenticated else {}
        headers.update(extra_headers or {})
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        req = urllib.request.Request(base + path, headers=headers, data=data)
        try:
            response = browser.open(req, timeout=6)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            body = response.read().decode()
            assert response.status == expected, (path, response.status, expected)
            if expected == 429:
                assert 0 < int(response.headers["Retry-After"]) <= 300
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
    if client:
        subprocess.run([client, base + "/test-redirect", "error", "302"], check=True, timeout=12)
    request("/admin.php", expected=403, extra_headers={"Host": "updates.example.test", "X-Forwarded-Proto": "https"})
    request("/admin.php", expected=401)
    policy(0, False)
    draft = dict(fields(), version="0.7.80", build="102", mode="optional",
                 downloadURL="https://downloads.example.test/app-102.tipa", notes="深色外观 & <新版>", sha256="ab" * 32)
    publish(dict(draft, csrf="invalid"), 403)
    publish(dict(draft, downloadURL="http://downloads.example.test/app.tipa"), 422)
    publish(dict(draft, build="0"), 422)
    publish(dict(draft, sha256="invalid"), 422)
    assert "已发布" in publish(draft)
    policy(102, False)
    page = request("/")
    assert "&lt;新版&gt;" in page and draft["sha256"] in page
    publish(draft, 409)
    publish(dict(draft, **fields()) | {"mode": "required"})
    policy(102, True)
    publish(dict(draft, **fields()) | {"build": "101"}, 422)
    publish(dict(draft, **fields()))
    policy(102, False)
    publish(dict(draft, **fields()) | {"version": "0.7.81", "build": "103", "mode": "required"})
    policy(103, True)
    large = dict(draft, **fields()) | {"build": "1030", "version": "0.8.0"}
    assert "再次输入要发布的构建号" in publish(large, 422)
    publish(dict(large, confirm_build="1030"))
    correction = dict(draft, **fields())
    assert "再次输入要发布的构建号" in publish(correction, 422)
    publish(dict(correction, confirm_build="102"))
    policy(102, False)
    wrong = "Basic " + base64.b64encode(b"admin:incorrect").decode()
    for _ in range(8):
        request("/admin.php", expected=401, extra_headers={"Authorization": wrong})
    request("/admin.php", authenticated=True, expected=429)
    policy(102, False)
    with sqlite3.connect(database) as db:
        db.execute("UPDATE admin_failures SET expires=0")
    request("/admin.php", authenticated=True)
    database.rename(database.with_suffix(".saved"))
    database.mkdir()
    assert json.loads(request("/api.php", expected=503)) == {"error": "release_unavailable"}
    if client:
        subprocess.run([client, base + "/api.php", "error", "503"], check=True, timeout=12)
    print("HTTP publisher: TLS guard, auth throttle and expiry, CSRF, conflicts, build correction, SHA-256, optional/required edits and 503 passed")


def main():
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="ik-release-") as tmp:
        password = secrets.token_urlsafe(24)
        env = dict(os.environ, IK_UPDATE_DB=str(Path(tmp) / "release.db"), IK_UPDATE_ADMIN_PASSWORD=password)
        # Start with the 0.7.79 schema and an existing release, then exercise first-time migration.
        with sqlite3.connect(env["IK_UPDATE_DB"]) as db:
            db.execute("CREATE TABLE release (id INTEGER PRIMARY KEY, revision INTEGER NOT NULL, version TEXT NOT NULL,"
                       "build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL)")
            db.execute("INSERT INTO release VALUES (1, 4, '0.7.79', 101, 0, 'https://updates.example.test/a.tipa', 'previous')")
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        addr = f"127.0.0.1:{port}"
        router = Path(tmp) / "router.php"
        router.write_text("<?php if ($_SERVER['REQUEST_URI'] === '/test-redirect') { "
                          "header('Location: /api.php', true, 302); return true; } return false;")
        with open(Path(tmp) / "php.log", "wb") as log:
            server = subprocess.Popen(["php", "-d", f"session.save_path={tmp}", "-S", addr, "-t", str(root / "update-site/public"), str(router)],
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
                base = "http://" + addr
                with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                    row = json.load(response)["release"]
                    assert row["build"] == 101 and row["notes"] == "previous" and row["sha256"] == ""
                with sqlite3.connect(env["IK_UPDATE_DB"]) as db:
                    assert db.execute("SELECT revision FROM release").fetchone() == (4,)
                    db.execute("DELETE FROM release")
                exercise(base, password, sys.argv[1] if len(sys.argv) > 1 else None, Path(env["IK_UPDATE_DB"]))
            finally:
                server.terminate()
                try:
                    server.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    server.kill()
                    server.wait(timeout=2)


if __name__ == "__main__":
    main()
