"""Exercise the public site and publisher through HTTP with an isolated database."""
import base64
from contextlib import contextmanager
import hashlib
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
from zipfile import ZipFile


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

    def policy(build, required, avatar=None):
        obj = json.loads(request("/api.php"))
        assert obj.keys() == {"schema", "appId", "release", "avatarURL"} and obj["schema"] == 1 and obj["appId"] == "com.YiChen.LDDMH"
        if avatar is None:
            avatar = "https://channel.qpic.cn/psc?/channel/NaDwC23LjvXqrn3RH.9z8f1r0EnouqGA4ZMut5L64COmUSWdL*oj19e8mHtJCUvBGfEtWEHmzSW8VYywc3EU1ObQ8nC2Zfy2LGPCNA.kci0!/c=&bo=QAZDBkAGQwYWADA!&ek=1&t=8&tl=1"
        assert obj["avatarURL"] == avatar
        row = obj["release"]
        assert (row is None if build == 0 else row["build"] == build and row["required"] is required and "revision" not in row)
        if client:
            subprocess.run([client, base + "/api.php", str(build), "required" if required else "optional", avatar], check=True, timeout=12)

    def fields():
        page = request("/admin.php", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("revision", "csrf", "avatar_revision")}

    def publish(data, expected=200):
        return request("/admin.php", data, authenticated=True, expected=expected)

    assert "尚未发布" in request("/")
    if client:
        subprocess.run([client, base + "/test-redirect", "error", "302"], check=True, timeout=12)
    request("/admin.php", expected=403, extra_headers={"Host": "updates.example.test", "X-Forwarded-Proto": "https"})
    assert "管理员登录" in request("/admin.php")
    policy(0, False)
    avatar = "https://images.example.test/portrait.jpg?size=48&crop=1"
    profile = dict(fields(), action="avatar", avatar_url=avatar)
    publish(dict(profile, avatar_url="file:///tmp/avatar"), 422)
    publish(dict(profile, csrf="invalid"), 403)
    assert "头像已保存" in publish(profile)
    policy(0, False, avatar)
    publish(profile, 409)
    publish(dict(fields(), action="avatar", avatar_url=""))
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
    publish(dict(fields(), action="avatar", avatar_url=avatar))
    policy(102, True, avatar)
    publish(dict(fields(), action="avatar", avatar_url=""))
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


@contextmanager
def serve(site, tmp, env):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    addr = f"127.0.0.1:{port}"
    router = tmp / "router.php"
    router.write_text("<?php if ($_SERVER['REQUEST_URI'] === '/test-redirect') { "
                      "header('Location: /api.php', true, 302); return true; } return false;")
    with (tmp / "php.log").open("ab") as log:
        server = subprocess.Popen(["php", "-d", f"session.save_path={tmp}", "-S", addr, "-t", str(site / "public"), str(router)],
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
            yield "http://" + addr
        finally:
            server.terminate()
            try:
                server.wait(timeout=2)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=2)


def check_browser_login(base, secret):
    browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
    url = base + "/admin.php"

    def page(form=None):
        data = urllib.parse.urlencode(form).encode() if form else None
        with browser.open(url, data, timeout=6) as response:
            return response.read().decode()

    def csrf(html):
        return re.search('name="csrf" value="([a-f0-9]+)"', html)[1]

    login = page()
    assert "管理员登录" in login and "配置发布密码" not in login
    admin = page(dict(user="admin", password=secret, action="login", csrf=csrf(login)))
    assert "发布版本" in admin and "关于页头像" in admin and csrf(admin) != csrf(login)
    assert "管理员登录" in page(dict(action="logout", csrf=csrf(admin)))


def main():
    root = Path(__file__).resolve().parents[1]
    with tempfile.TemporaryDirectory(prefix="ik-release-") as work:
        tmp = Path(work)
        database = tmp / "release.db"
        env = dict(os.environ, IK_UPDATE_DB=str(database))
        env.pop("IK_UPDATE_ADMIN_PASSWORD", None)
        if len(sys.argv) == 4 and sys.argv[1] == "--deployment":
            with ZipFile(sys.argv[2]) as archive:
                archive.extractall(tmp)
                assert not any(name.endswith(".sqlite3") or name.endswith(".txt") for name in archive.namelist())
            secret = re.search(r"^密码 (\S+)$", Path(sys.argv[3]).read_text(), re.M)[1]
            site = tmp / "update-site"
            assert secret not in (site / "deployment.php").read_text()
            env.pop("IK_UPDATE_DB")
            with serve(site, tmp, env) as base:
                check_browser_login(base, secret)
                with urllib.request.urlopen(base + "/api.php", timeout=6) as resp:
                    manifest = json.load(resp)
                item = manifest["release"]
                assert item["version"] == "0.7.81" and item["build"] == 103 and not item["required"]
                parsed = urllib.parse.urlsplit(item["downloadURL"])
                assert parsed.scheme == "https" and parsed.netloc == "sq.momowa.cn"
                with urllib.request.urlopen(base + parsed.path, timeout=6) as resp:
                    assert hashlib.sha256(resp.read()).hexdigest() == item["sha256"]
                legacy = tmp / "previous.sqlite3"
                with sqlite3.connect(legacy) as db:
                    db.executescript("""
                        CREATE TABLE release (id INTEGER PRIMARY KEY, revision INTEGER, version TEXT, build INTEGER,
                                              required INTEGER, downloadURL TEXT, notes TEXT, sha256 TEXT);
                        CREATE TABLE admin_failures (address TEXT PRIMARY KEY, failures INTEGER, expires INTEGER);
                        INSERT INTO release VALUES (1,7,'0.7.80',102,1,'https://sq.momowa.cn/previous.tipa','existing','');
                        PRAGMA user_version=1;
                    """)
                with serve(site, tmp, dict(env, IK_UPDATE_DB=str(legacy))) as upgraded:
                    with urllib.request.urlopen(upgraded + "/api.php", timeout=6) as resp:
                        old = json.load(resp)["release"]
                        assert old["build"] == 102 and old["required"] and old["notes"] == "existing"
                    check_browser_login(upgraded, secret)
                # Upgrading the PHP files cannot reset the existing publisher credential or release.
                (site / "deployment.php").unlink()
                check_browser_login(base, secret)
                with urllib.request.urlopen(base + "/api.php", timeout=6) as resp:
                    assert json.load(resp) == manifest
            print("Delivered ZIP, zero environment: admin form login/logout, seeded build 103, download SHA-256, 0.7.80 migration and credential persistence passed")
            return

        # Raw source remains usable on a fresh host without environment credentials.
        with serve(root / "update-site", tmp, env) as base:
            with urllib.request.urlopen(base + "/admin.php", timeout=6) as response:
                assert "管理员登录" in response.read().decode()
            path = Path(str(database) + ".first-login.php")
            assert path.stat().st_mode & 0o777 == 0o600
            check_browser_login(base, path.read_text().splitlines()[-1])
        print("Source-only installation: private first login, session rotation and logout passed")
        password = secrets.token_urlsafe(24)
        env["IK_UPDATE_ADMIN_PASSWORD"] = password
        database = tmp / "legacy.db"
        env["IK_UPDATE_DB"] = str(database)
        with sqlite3.connect(database) as db:
            db.execute("CREATE TABLE release (id INTEGER PRIMARY KEY, revision INTEGER NOT NULL, version TEXT NOT NULL,"
                       "build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL)")
            db.execute("INSERT INTO release VALUES (1, 4, '0.7.79', 101, 0, 'https://updates.example.test/a.tipa', 'previous')")
        with serve(root / "update-site", tmp, env) as base:
            with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                row = json.load(response)["release"]
                assert row["build"] == 101 and row["notes"] == "previous" and row["sha256"] == ""
            with sqlite3.connect(database) as db:
                assert db.execute("SELECT revision FROM release").fetchone() == (4,)
                db.execute("DELETE FROM release")
            exercise(base, password, sys.argv[1] if len(sys.argv) > 1 else None, database)


if __name__ == "__main__":
    main()
