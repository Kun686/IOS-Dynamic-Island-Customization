"""Exercise the public site and publisher through HTTP with an isolated database."""
import base64
from contextlib import contextmanager
import hashlib
from io import BytesIO
import http.cookiejar
import json
import os
import plistlib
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

ROOT = Path(__file__).resolve().parents[1]
# The review checkout can contain an older application alongside the 0.7.85 sources.
APP = ROOT if "IKUpdateManifestURL" in plistlib.loads((ROOT / "Resources/Info.plist").read_bytes()) else ROOT / "devkit/0.7.85"
AVATAR = APP / "Resources/Settings.bundle/AboutAvatar.png"


def package_fixture(build, *, xml=False, app_id="com.YiChen.LDDMH"):
    info = dict(CFBundleIdentifier=app_id, CFBundleExecutable="TrollSpeed",
                CFBundleVersion=str(build), CFBundleShortVersionString="0.8.0")
    buffer = BytesIO()
    with ZipFile(buffer, "w") as archive:
        archive.writestr("Payload/TrollSpeed.app/Info.plist",
                         plistlib.dumps(info, fmt=plistlib.FMT_XML if xml else plistlib.FMT_BINARY))
        archive.writestr("Payload/TrollSpeed.app/TrollSpeed", b"fixture")
    return buffer.getvalue()


def multipart(fields, files):
    boundary = secrets.token_hex(24)
    lines = []
    for name, value in fields.items():
        lines.extend([f"--{boundary}".encode(), f'Content-Disposition: form-data; name="{name}"'.encode(),
                      b"", str(value).encode()])
    for name, (filename, content) in files.items():
        lines.extend([f"--{boundary}".encode(),
                      f'Content-Disposition: form-data; name="{name}"; filename="{filename}"'.encode(),
                      b"Content-Type: application/octet-stream", b"", content])
    lines.append(f"--{boundary}--\r\n".encode())
    return b"\r\n".join(lines), "multipart/form-data; boundary=" + boundary


def publisher_session(base, password):
    jar = http.cookiejar.CookieJar()
    browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))
    auth = "Basic " + base64.b64encode(("admin:" + password).encode()).decode()

    def request(path, form=None, authenticated=False, expected=200, extra_headers=None,
                files=None, binary=False, method=None):
        headers = {"Authorization": auth} if authenticated else {}
        headers.update(extra_headers or {})
        data = urllib.parse.urlencode(form).encode() if form is not None else None
        if files:
            data, headers["Content-Type"] = multipart(form, files)
        req = urllib.request.Request(base + path, headers=headers, data=data, method=method)
        try:
            response = browser.open(req, timeout=6)
        except urllib.error.HTTPError as error:
            response = error
        with response:
            body = response.read()
            assert response.status == expected, (path, response.status, expected)
            if expected == 429:
                assert 0 < int(response.headers["Retry-After"]) <= 300
            return body if binary else body.decode()

    def fields():
        page = request("/admin.php", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("revision", "csrf")}

    def avatar_fields():
        page = request("/admin.php?tab=avatar", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("avatar_revision", "csrf")}

    return request, fields, avatar_fields


def exercise(base, password, client, database, legacy=None):
    request, fields, avatar_fields = publisher_session(base, password)

    def policy(build, required, avatar=None):
        obj = json.loads(request("/api.php"))
        assert obj.keys() == {"schema", "appId", "release", "avatarURL"} and obj["schema"] == 1 and obj["appId"] == "com.YiChen.LDDMH"
        assert obj["avatarURL"] == avatar
        row = obj["release"]
        assert (row is None if build == 0 else row["build"] == build and row["required"] is required and "revision" not in row)
        if client:
            subprocess.run([client, base + "/api.php", str(build), "required" if required else "optional", avatar or ""], check=True, timeout=12)

    def publish(data, expected=200):
        return request("/admin.php", data, authenticated=True, expected=expected)

    if legacy:
        old = "download.php?r=4"
        check_handoff(base, old, legacy["downloadURL"])
        edit = dict(legacy, mode="optional", notes="只改说明")
        publish(edit | fields())
        check_handoff(base, old, legacy["downloadURL"])
        publish(edit | fields() | {"downloadURL": "https://updates.example.test/b.tipa"})
        request("/" + old, expected=410)
        print("Upgrade: pre-upgrade revision survived a notes edit and expired on replacement")
        with sqlite3.connect(database) as db:
            db.execute("DELETE FROM release")

    assert "尚未发布" in request("/")
    assert "admin.php" not in request("/") and "管理员登录" in request("/admin.php?tab=stats")
    request("/data/releases.sqlite3", expected=404)
    if client:
        subprocess.run([client, base + "/test-redirect", "error", "302"], check=True, timeout=12)
    request("/admin.php", expected=403, extra_headers={"Host": "updates.example.test", "X-Forwarded-Proto": "https"})
    assert "管理员登录" in request("/admin.php")
    for tab, field in [("publish", "package"), ("avatar", "portrait"), ("account", "logout"), ("stats", "q")]:
        page = request("/admin.php?tab=" + tab, authenticated=True)
        assert page.count('aria-current="page"') == 1 and f'?tab={tab}" aria-current="page"' in page
        assert f'"{field}"' in page and ('name="package"' in page) == (tab == "publish")
        assert ('name="portrait"' in page) == (tab == "avatar")
    policy(0, False)
    avatar = "https://images.example.test/portrait.jpg?size=48&crop=1"
    profile = dict(avatar_fields(), action="avatar", avatar_url=avatar)
    publish(dict(profile, avatar_url="file:///tmp/avatar"), 422)
    publish(dict(profile, csrf="invalid"), 403)
    first_failure = publish(profile)
    assert "头像下载失败" in first_failure and "使用随包默认头像" in first_failure
    policy(0, False)
    fetched = database.parent / "portrait-requests"
    assert fetched.read_bytes() == b"1"
    publish(profile, 409)
    assert fetched.read_bytes() == b"1", "Stale avatar form triggered another outbound request"
    assert "重新保存头像链接" in request("/admin.php", authenticated=True)
    publish(dict(avatar_fields(), action="avatar", avatar_url=""))
    assert "重新保存头像链接" not in request("/admin.php", authenticated=True)
    policy(0, False)
    draft = dict(fields(), version="0.7.80", build="102", mode="optional",
                 downloadURL="https://downloads.example.test/app-102.tipa", notes="深色外观 & <新版>\n第二行", sha256="ab" * 32)
    assert "更新说明" in publish(dict(draft, notes=""), 422)
    assert "更新说明" in publish(dict(draft, notes=b"\xff"), 422)
    publish(dict(draft, csrf="invalid"), 403)
    publish(dict(draft, downloadURL="http://downloads.example.test/app.tipa"), 422)
    publish(dict(draft, build="0"), 422)
    publish(dict(draft, sha256="invalid"), 422)
    publish(dict(draft, device_support=" "), 422)
    publish(dict(draft, system_support="x" * 201), 422)
    assert "请勾选确认" in publish(dict(draft, mode="required"), 422)
    assert json.loads(request("/api.php"))["release"] is None
    assert "已发布" in publish(draft)
    assert "「跳过此版本」按构建号记录" in request("/admin.php", authenticated=True)
    assert "补填或更改校验值" in request("/admin.php", authenticated=True)
    policy(102, False)
    page = request("/")
    assert "&lt;新版&gt;" in page and draft["sha256"] in page
    assert "<time datetime=" in page and "data-bytes=" not in page
    assert "构建 102" not in page and "可选更新" not in page and "重要更新" not in page
    assert "覆盖，设置会保留" in page and "隐私说明" in page and "自动发送随机安装标识" in page
    publish(draft, 409)
    with sqlite3.connect(database) as db:
        assert abs(db.execute("SELECT published_at FROM release").fetchone()[0] - time.time()) < 60
        db.execute("UPDATE release SET published_at=1704067200")
    mandatory = draft | fields() | {"mode": "required", "device_support": "iPhone & TrollStore <iPhone 14 Pro Max>",
                                    "system_support": "适配的系统版本"}
    rejected = publish(mandatory, 422)
    assert "低于构建 102" in rejected and 'name="confirm_required"' in rejected and 'value="required" checked' in rejected
    for value in ["0", "yes", ""]:
        assert "请勾选确认" in publish(dict(mandatory, confirm_required=value), 422)
    assert fields()["revision"] == mandatory["revision"] and "重要更新" not in request("/")
    publish(dict(mandatory, confirm_required="1"))
    publish(dict(mandatory, confirm_required="1"), 409)
    policy(102, True)
    publish(mandatory | fields() | {"notes": "修订说明"})
    edited = request("/")
    assert all(s in edited for s in ["重要更新", "修订说明", "iPhone &amp; TrollStore", "适配的系统版本", "2024 年 1 月 1 日",
                                     '&lt;<span class="keep">iPhone 14 Pro Max</span>&gt;'])
    assert "请勾选确认" in publish(mandatory | fields() | {"build": "103"}, 422)
    policy(102, True)
    publish(dict(avatar_fields(), action="avatar", avatar_url=avatar))
    policy(102, True)
    publish(dict(avatar_fields(), action="avatar", avatar_url=""))
    publish(dict(draft, **fields()) | {"build": "101"}, 422)
    publish(dict(draft, **fields()))
    policy(102, False)
    new_build = dict(draft, **fields()) | {"version": "0.7.81", "build": "103", "mode": "required", "confirm_required": "1"}
    correction_error = publish(dict(draft, **fields()) | {"build": "103"}, 422)
    assert "更正构建号" in correction_error and "更新说明" in correction_error
    assert "更新说明" in publish(new_build, 422)
    publish(dict(new_build, notes="版本 103"))
    policy(103, True)
    large = dict(draft, **fields()) | {"build": "1030", "version": "0.8.0", "notes": "版本 1030"}
    assert "再次输入要发布的构建号" in publish(large, 422)
    publish(dict(large, confirm_build="1030"))
    correction = dict(draft, **fields())
    assert "再次输入要发布的构建号" in publish(correction, 422)
    publish(dict(correction, confirm_build="102"))
    policy(102, False)
    test_files_and_stats(base, request, fields, avatar_fields, draft, database, client)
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


def check_handoff(base, path, target, method="HEAD"):
    class StopRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None

    req = urllib.request.Request(base + "/" + path, method=method)
    try:
        urllib.request.build_opener(StopRedirect()).open(req, timeout=5)
        raise AssertionError("missing file handoff")
    except urllib.error.HTTPError as error:
        with error:
            assert error.status == 302 and error.headers["Location"] == target


def test_files_and_stats(base, request, fields, avatar_fields, draft, database, client):
    def manifest():
        return json.loads(request("/api.php"))

    def local(url):
        parts = urllib.parse.urlsplit(url)
        assert parts.scheme == "https" and parts.netloc == "sq.momowa.cn"
        return parts.path + "?" + parts.query

    page = request("/")
    assert page.count('class="action"') == 1 and "admin.php" not in page and "发布管理" not in page
    assert page.index("本版更新") < page.index("如何安装") < page.index("SHA-256")
    external = "download.php?file=" + draft["sha256"]
    assert f'href="{external}"' in page
    request("/admin.php", draft | fields() | {"notes": "只改说明"}, authenticated=True)
    check_handoff(base, external, draft["downloadURL"], "GET")
    no_hash = dict(draft, sha256="")
    request("/admin.php", no_hash | fields(), authenticated=True)
    fallback = re.search(r'href="(download.php\?file=[a-f0-9]{64})"', request("/"))[1]
    request("/admin.php", no_hash | fields() | {"notes": "校验值留空，修改说明"}, authenticated=True)
    check_handoff(base, fallback, draft["downloadURL"])
    request("/" + external, expected=410)
    request("/admin.php", no_hash | fields() | {"downloadURL": "https://downloads.example.test/new.tipa"}, authenticated=True)
    request("/" + fallback, expected=410)
    request("/admin.php", draft | fields(), authenticated=True)
    print("External downloads: with and without SHA-256, notes kept links live, package change returned 410")

    def upload(data, f, expected=200):
        return request("/admin.php", data, authenticated=True, files=f, expected=expected)

    first = dict(draft, **fields())
    pkg = package_fixture(105)
    upload(dict(first, csrf="bad"), {"package": ("test.tipa", pkg)}, 403)
    broken = {"package": ("test.tipa", b"broken archive")}
    retry = upload(dict(first, notes=first["notes"].replace("\n", "\r\n")), broken, 422)
    assert "data-online" in retry, "Retry did not recognize the prefilled multiline release notes"
    handwritten = upload(dict(first, notes="手写草稿"), broken, 422)
    assert "data-online" not in handwritten and "手写草稿</textarea>" in handwritten
    upload(first, {"package": ("other.ipa", package_fixture(105, app_id="another.app"))}, 422)
    before = manifest()
    for notes in ["", " \r\n　", first["notes"], " " + first["notes"].replace("\n", "\r\n") + "　"]:
        rejected = upload(dict(first, notes=notes), {"package": ("test.tipa", pkg)}, 422)
        assert "新构建" in rejected and 'name="expect_package"' in rejected
        assert re.search(r'<textarea name="notes"[^>]*></textarea>', rejected)
        assert manifest() == before and fields()["revision"] == first["revision"]
    assert "已发布" in upload(dict(first, notes="安装包 105"), {"package": ("test.tipa", pkg)})
    data = manifest()["release"]
    assert data["build"] == 105 and data["version"] == "0.8.0" and data["sha256"] == hashlib.sha256(pkg).hexdigest()
    assert f'data-bytes="{len(pkg)}"' in request("/") and "<time datetime=" in request("/")
    assert set(data) == {"version","build","required","sha256","downloadURL","notes"}
    path = local(data["downloadURL"])
    edit = data | fields() | {"mode": "optional", "notes": "仅修改说明"}
    edit.pop("required")
    assert "已发布" in upload(edit, {})
    data = manifest()["release"]
    assert data["notes"] == "仅修改说明" and local(data["downloadURL"]) == path
    print("Release notes: blank, whitespace and stale notes rejected with 422, same-build edit kept the package")
    assert request(path, binary=True, method="HEAD") == b""
    assert request(path, binary=True, extra_headers={"User-Agent": "iPhone; CPU iPhone OS 16_6 like Mac OS X"}) == pkg
    assert request(path, binary=True, expected=206, extra_headers={"Range": "bytes=10-19"}) == pkg[10:20]
    request(path, expected=416, extra_headers={"Range": "bytes=999999-"})
    request("/" + external, expected=410)
    upload(first, {"package": ("stale.tipa", package_fixture(106))}, 409)
    change = dict(fields(), mode="required", notes="核对构建")
    high = {"package": ("high.ipa", package_fixture(305, xml=True))}
    assert "再次输入" in upload(change, high, 422)
    assert "再次输入" in upload(dict(change, confirm_required="1"), high, 422)
    missing = upload(dict(change, confirm_build="305"), high, 422)
    assert 'data-online' not in missing
    assert "核对构建</textarea>" in missing
    assert "低于构建 305" in missing and 'name="expect_package"' in missing and 'name="confirm_build"' in missing
    assert manifest()["release"] == data
    upload(dict(change, confirm_build="305", confirm_required="1"), high)
    required = manifest()["release"]
    assert required["required"] and required["build"] == 305
    # The uploaded bundle, not the posted value from the existing forced release, defines the threshold.
    next_package = {"package": ("new.tipa", package_fixture(306))}
    posted = dict(fields(), mode="required", build="305", notes="新包")
    preview = dict(action='inspect_package', csrf=posted['csrf'])
    upload(dict(preview, csrf='invalid'), next_package, 403)
    upload(preview, {'package': ('wrong.tipa', package_fixture(306, app_id='another.app'))}, 422)
    upload(preview, {'package': ('empty.tipa', package_fixture(0))}, 422)
    assert json.loads(upload(preview, next_package)) == {'build': 306}
    confirmed = dict(posted, reviewed_build='306', confirm_required='1')
    assert '与预览时不同' in upload(confirmed, {'package': ('changed.tipa', package_fixture(307))}, 422)
    print('Mandatory package preview: CSRF, bundle ID, invalid build, actual build 306 and changed file rejected before commit')
    assert "低于构建 306" in upload(posted, next_package, 422)
    assert manifest()["release"] == required and fields()["revision"] == posted["revision"]
    assert request(local(required['downloadURL']), binary=True, extra_headers={"Range": "bytes=1-8"}, expected=206) == high["package"][1][1:9]
    upload(confirmed, next_package)
    assert manifest()["release"]["build"] == 306
    print("Mandatory confirmation: first publish, optional switch, unchanged mandate, build jump, package override, atomic rejection and stale replay passed")
    request(path, expected=410)

    avatar = avatar_fields() | {"action": "avatar"}
    png = AVATAR.read_bytes()
    upload(avatar, {"portrait": ("sample.png", b"not an image")}, 422)
    upload(avatar, {"portrait": ("sample.png", png)})
    portrait = local(manifest()["avatarURL"])
    assert request(portrait, binary=True).startswith(b"\x89PNG\r\n\x1a\n")
    upload(avatar, {"portrait": ("other.png", png)}, 409)
    self_link = dict(avatar_fields(), action="avatar", avatar_url=manifest()["avatarURL"])
    assert "已失效" in upload(dict(self_link, avatar_url=self_link["avatar_url"] + "0"), {}, 422)
    assert "头像已保存" in upload(self_link, {}) and local(manifest()["avatarURL"]) == portrait
    # Simulate the response bytes at the QQ transport boundary without requesting an external URL.
    channel = 'https://channel.qpic.cn/psc?local-fixture'
    source = Path(__file__).resolve().parents[1]
    conversion = '''
        require 'update-site/releases.php';
        require 'update-site/uploads.php';
        $db = release_db();
        $portrait = imagecreatefrompng($argv[2]);
        ob_start();
        if (function_exists('imageavif')) { imageavif($portrait); }
        else { imagejpeg($portrait); }
        $bytes = ob_get_clean();
        $png = portrait_png($bytes);
        $image = imagecreatefromstring($png);
        $colors = [];
        for ($i=0; $i<100; ++$i) { $colors[imagecolorat($image, $i, $i)] = true; }
        if (count($colors) < 5) { throw new Exception('Solid avatar after conversion'); }
        $form = ['avatar_url'=>$argv[1], 'avatar_revision'=>about_profile($db)['avatar_revision']];
        save_avatar($db, $form, $png, fromLink: true);
        // A repeat save during a failed refresh must retain the good copy.
        $form['avatar_revision']++;
        save_avatar($db, $form, null, fromLink: true);
        echo getimagesizefromstring($bytes)['mime'], ' to PNG, colors=', count($colors), PHP_EOL;
    '''
    subprocess.run(['php', '-r', conversion, channel, str(AVATAR)], cwd=source, env=dict(os.environ, IK_UPDATE_DB=str(database)),
                   timeout=6, check=True)
    assert channel in request('/admin.php?tab=avatar', authenticated=True)
    replacement = local(manifest()['avatarURL'])
    assert request(replacement, binary=True).startswith(b'\x89PNG\r\n\x1a\n')
    def save_link(link):
        return request('/admin.php', avatar_fields() | {'action': 'avatar', 'avatar_url': link}, authenticated=True)

    response = database.parent / "portrait.bin"
    for link in [channel, channel + "-changed"]:
        failed = save_link(link)
        assert "头像下载失败" in failed and "已沿用" in failed and local(manifest()["avatarURL"]) == replacement
    response.write_bytes(b"<html>access denied</html>")
    refused = save_link(channel)
    assert "返回的内容不是可用图片" in refused and "已沿用" in refused and local(manifest()["avatarURL"]) == replacement
    response.write_bytes(png)
    assert "头像已保存" in save_link("https://images.example.test/portrait")
    assert request(local(manifest()["avatarURL"]), binary=True).startswith(b"\x89PNG")
    denied = save_link("https://images.example.test/denied")
    assert "头像下载失败" in denied and "HTTP 403" in denied and "已沿用" in denied
    # Valid JPEGs larger than the GD conversion limit but within the app's decoder limits.
    last = None
    for color in ["red", "blue"]:
        raw = subprocess.check_output(["php", "-r", """
            $image = imagecreatetruecolor(2100, 80);
            imagefilledrectangle($image, 0, 0, 2099, 79, $argv[1] === "red" ? 0xff0000 : 0xff);
            imagejpeg($image);
        """, color], timeout=5)
        response.write_bytes(raw)
        status = save_link(channel)
        assert "已保存原图" in status and "已沿用" not in status
        url = manifest()["avatarURL"]
        assert url != last and local(url) == "/avatar.php?file=" + hashlib.sha256(raw).hexdigest()
        with urllib.request.urlopen(base + local(url), timeout=5) as image:
            assert image.headers.get_content_type() == "image/jpeg" and image.read() == raw
        if client:
            subprocess.run([client, base + "/api.php", "306", "required", url], check=True, timeout=12)
        last = url
    log = database.parent / "portrait-requests"
    before = log.read_bytes()
    for link in ["https://private.example.test/p", "https://127.0.0.1/p", "https://images.example.test:444/p"]:
        rejected = save_link(link)
        assert "头像地址未通过校验" in rejected and "已沿用" in rejected and manifest()["avatarURL"] == last
    assert "域名解析失败" in save_link("https://missing.example.test/p")
    assert log.read_bytes() == before
    response.write_bytes(raw + b"x" * (2 * 1024 * 1024))
    oversized = save_link(channel)
    assert "图片超过 2 MiB" in oversized and "已沿用" in oversized and manifest()["avatarURL"] == last
    print("Portrait errors: rejected address, DNS, transfer, HTTP 403, non-image and oversized responses distinguished")
    response.unlink()
    assert "已沿用" in save_link(channel) and manifest()["avatarURL"] == last
    assert "头像已保存" in save_link("") and manifest()["avatarURL"] is None
    request(local(last), expected=404)
    print("Avatars: two raw JPEG digests and MIME passed, failed refresh retained the last asset, reset stayed local")
    request(portrait, expected=404)
    restored = draft | fields() | {"confirm_build": "102"}
    request("/admin.php", restored, authenticated=True)
    assert manifest()["release"]["downloadURL"] == draft["downloadURL"]

    headers = {"X-IK-Installation": "98d008fd-6b86-418c-ba12-b8ae2ffa3acf", "X-IK-Model": "iPhone15,3",
               "X-IK-iOS": "16.6.1", "X-IK-Version": "0.7.82", "X-IK-Build": "104"}
    request("/api.php", extra_headers=headers)
    request("/api.php", extra_headers=headers)
    request("/api.php", extra_headers=dict(headers, **{"X-IK-Installation": "invalid"}))
    request("/api.php", extra_headers=headers, method="HEAD")
    if client:
        subprocess.run([client, base + "/api.php", "usage", "106"], check=True, timeout=12)
    stats = request("/admin.php?tab=stats", authenticated=True)
    assert all(label in stats for label in ["累计下载开始", "累计使用安装数", "近 7 天活跃安装", "近 90 天下载来源 IP", "127.0.0.1", "iPhone15,3", "16.6.1"])
    model_links = request("/admin.php?tab=stats&q=iPhone15%2C3", authenticated=True)
    assert "<td>打开 App" in model_links and "iPhone 14 Pro Max" in model_links and "q=127.0.0.1#recent" in model_links
    code = hashlib.sha256(headers["X-IK-Installation"].encode()).hexdigest()[:8].upper()
    assert code == "1DAC654C"
    for q in [code, code.lower(), "iPhone+14+Pro+Max"]:
        selected = request("/admin.php?tab=stats&q=" + q, authenticated=True)
        assert selected.count("<td>打开 App") == 2 and "<td>开始下载" not in selected
    assert stats.count('<time datetime=') >= 14 and stats.count(' 次"><span>') == 14
    assert f"共 {4 if client else 2} 次" in stats and "卸载重装" in stats
    assert code not in request("/") and code not in request("/api.php") and headers["X-IK-Installation"] not in stats
    assert "暂无符合条件的记录" in request("/admin.php?tab=stats&q=192.0.2.1", authenticated=True)
    assert "管理员登录" in request("/admin.php?tab=stats")
    assert "iPhone15,3" not in request("/") and "127.0.0.1" not in request("/api.php")
    with sqlite3.connect(database) as db:
        assert db.execute("SELECT downloads FROM totals").fetchone() == (2,)
        assert db.execute("SELECT COUNT(*) FROM installations").fetchone() == (2 if client else 1,)
        assert db.execute("SELECT COUNT(*) FROM activity WHERE kind='open'").fetchone() == (4 if client else 2,)
        assert db.execute("SELECT address,model,os FROM activity WHERE kind='download' ORDER BY id DESC LIMIT 1").fetchone() == ("127.0.0.1", "iPhone", "16.6")
        first_day = (int(time.time()) + 28800) // 86400 * 86400 - 28800 - 13 * 86400
        colliding = code.lower() + "0" * 56
        for stamp in [first_day - 1, first_day]:
            db.execute("INSERT INTO activity (stamp,kind,installation,model,version,build) VALUES (?,'open',?,'other','0.7.82',104)", (stamp, colliding))
    collision = request("/admin.php?tab=stats&q=" + code, authenticated=True)
    first_label = time.strftime("%Y-%m-%d", time.gmtime(first_day + 28800))
    assert "该短编号对应多个安装" in collision and f'aria-label="{first_label}，1 次"' in collision
    assert f"共 {5 if client else 3} 次" in collision
    with sqlite3.connect(database) as db:
        db.execute("UPDATE activity SET stamp=0 WHERE model='iPhone15,3'")
    assert "暂无符合条件的记录" in request("/admin.php?tab=stats&q=iPhone15%2C3", authenticated=True)
    with sqlite3.connect(database) as db:
        assert db.execute("SELECT COUNT(*) FROM activity WHERE stamp=0").fetchone() == (0,)
        db.execute("CREATE TRIGGER stats_failure BEFORE INSERT ON activity BEGIN SELECT RAISE(ABORT,'test'); END")
    assert json.loads(request("/api.php", extra_headers=headers))["release"]["build"] == 102
    print("HTTP: release date preserved, actual byte size, editable compatibility, diagnostic code/model/IP filters, 14-day chart, ranges and 90-day purge passed")


@contextmanager
def serve(site, tmp, env, *, mock_portraits=False, no_gd=False):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    addr = f"127.0.0.1:{port}"
    router = tmp / "router.php"
    # Offline fixtures still use a real cURL handle and pass every option to libcurl.
    # Only DNS and the remote response are simulated. --live bypasses this router code.
    transport = """
        function gethostbynamel($host) {
            if ($host === 'missing.example.test') { return false; }
            return [in_array($host, ['images.example.test','channel.qpic.cn']) ? '93.184.216.34' : '127.0.0.1'];
        }
        function curl_setopt_array($request, $options) {
            $host = parse_url($_POST['avatar_url'], PHP_URL_HOST);
            if ($options[CURLOPT_RESOLVE] !== ["$host:443:93.184.216.34"] || $options[CURLOPT_PROXY] !== ''
                || $options[CURLOPT_FOLLOWLOCATION] !== false || $options[CURLOPT_TIMEOUT] !== 5) {
                throw new RuntimeException('Unexpected portrait transport options');
            }
            foreach ($options as $key => $value) {
                if (!curl_setopt($request, $key, $value)) { return false; }
            }
            $GLOBALS['writePortrait'] = $options[CURLOPT_WRITEFUNCTION];
            return true;
        }
        function curl_exec($request) {
            file_put_contents(__DIR__ . '/portrait-requests', '1', FILE_APPEND);
            $bytes = @file_get_contents(__DIR__ . '/portrait.bin');
            if ($bytes === false) { return false; }
            return ($GLOBALS['writePortrait'])($request, $bytes) === strlen($bytes);
        }
        function curl_getinfo($request, $option) { return str_ends_with($_POST['avatar_url'], '/denied') ? 403 : 200; }
    """ if mock_portraits else ""
    router.write_text("<?php " + transport + "if ($_SERVER['REQUEST_URI'] === '/test-redirect') { "
                      "header('Location: /api.php', true, 302); return true; } return false;")
    with (tmp / "php.log").open("ab") as log:
        disabled = ["gethostbynamel", "curl_setopt_array", "curl_exec", "curl_getinfo"] if mock_portraits else []
        if no_gd:
            disabled.extend(["imagecreatefromstring", "imagecreatetruecolor", "imagepng"])
        options = ["-d", "disable_functions=" + ",".join(disabled)] if disabled else []
        server = subprocess.Popen(["php", *options, "-d", f"session.save_path={tmp}", "-d", f"upload_tmp_dir={tmp}",
                                   "-S", addr, "-t", str(site / "public"), str(router)],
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
            else:
                raise RuntimeError("PHP test server did not become ready")
            yield "http://" + addr
        finally:
            server.terminate()
            try:
                server.wait(timeout=2)
            except subprocess.TimeoutExpired:
                server.kill()
                server.wait(timeout=2)


def check_browser_login(base, secret, rotate=False):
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
    if rotate:
        replacement = secrets.token_urlsafe(30)
        admin = page(dict(action="password", current_password=secret, new_password=replacement,
                          confirm_password=replacement, csrf=csrf(admin)))
        assert "管理员密码已修改" in admin
        login = page(dict(action="logout", csrf=csrf(admin)))
        try:
            page(dict(user="admin", password=secret, action="login", csrf=csrf(login)))
            raise AssertionError("previous password still accepted")
        except urllib.error.HTTPError as error:
            assert error.code == 401
            error.close()
        admin = page(dict(user="admin", password=replacement, action="login", csrf=csrf(login)))
        assert "发布版本" in admin
    assert "管理员登录" in page(dict(action="logout", csrf=csrf(admin)))


def upgrade_deployed_site(tmp, env, old_zip, old_login, new_zip):
    target = tmp / "upgrade"
    target.mkdir()
    site = target / "update-site"
    secret = re.search(r"^密码 (\S+)$", Path(old_login).read_text(), re.M)[1]
    with ZipFile(old_zip) as old:
        old.extractall(target)
    with serve(site, target, env) as base:
        check_browser_login(base, secret)
        with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
            before = json.load(response)["release"]
            old_build = before["build"]
            assert old_build in (103, 104, 105, 106)
        with sqlite3.connect(site / "data/releases.sqlite3") as db:
            assert db.execute("PRAGMA user_version").fetchone() == ({103: 2, 104: 3, 105: 4, 106: 4}[old_build],)
            published = db.execute("SELECT published_at FROM release").fetchone()[0] if old_build >= 105 else None
            db.execute("UPDATE site SET avatar_url='https://images.example.test/p.png', avatar_revision=4")
            db.execute("UPDATE release SET required=1")
        if old_build >= 104:
            usage = {"X-IK-Installation": "98d008fd-6b86-418c-ba12-b8ae2ffa3acf","X-IK-Model":"iPhone15,3",
                     "X-IK-Version":"0.7.82","X-IK-Build":"104","X-IK-iOS":"16.6"}
            with urllib.request.urlopen(urllib.request.Request(base+"/api.php", headers=usage), timeout=6) as resp:
                assert json.load(resp)["release"]["required"]
    with ZipFile(new_zip) as new:
        new.extractall(target)
    with serve(site, target, env) as base:
        check_browser_login(base, secret)
        with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
            after = json.load(response)
            assert after["release"]["required"] and after["release"]["build"] == old_build
            assert after["release"]["sha256"] == before["sha256"] and after["avatarURL"] is None
        with sqlite3.connect(site / "data/releases.sqlite3") as db:
            assert db.execute("PRAGMA user_version").fetchone() == (5,)
            assert db.execute("SELECT avatar_url FROM site").fetchone() == ("https://images.example.test/p.png",)
            assert db.execute("SELECT published_at FROM release").fetchone() == (published,)
            if old_build >= 104:
                assert db.execute("SELECT COUNT(*) FROM installations").fetchone() == (1,)
                stored = db.execute("SELECT content FROM assets WHERE kind='package'").fetchone()[0]
            else:
                stored = (site / "public" / urllib.parse.urlsplit(before["downloadURL"]).path.lstrip("/")).read_bytes()
        assert hashlib.sha256(stored).hexdigest() == before["sha256"]
        with urllib.request.urlopen(base + "/", timeout=6) as resp:
            page = resp.read().decode()
            assert f'data-bytes="{len(stored)}"' in page and ('<time datetime=' in page) == bool(published)
    print(f"Actual upgrade from build {old_build}: credentials, mandatory policy, avatar, package, history and publication date preserved")


def main():
    root = Path(__file__).resolve().parents[1]
    info = plistlib.loads((APP / 'Resources/Info.plist').read_bytes())
    version, build = info['CFBundleShortVersionString'], int(info['CFBundleVersion'])
    with tempfile.TemporaryDirectory(prefix="ik-release-") as work:
        tmp = Path(work)
        database = tmp / "release.db"
        env = dict(os.environ, IK_UPDATE_DB=str(database))
        env.pop("IK_UPDATE_ADMIN_PASSWORD", None)
        if len(sys.argv) == 5 and sys.argv[1] == "--layout":
            source = sys.argv[2] == "--source"
            site = (root if source else tmp) / "update-site"
            if not source:
                with ZipFile(sys.argv[2]) as archive:
                    archive.extractall(tmp)
            # The static QR was verified module by module against https://sq.momowa.cn/ in 0.7.83.
            qr = (site / 'public/download-qr.png').read_bytes()
            assert hashlib.sha256(qr).hexdigest() == '39b3cbaf0fa489a249b11570ab158bcffc1b728a18e813032c7542ed023c85fb'
            password = secrets.token_urlsafe(24)
            with serve(site, tmp, dict(env, IK_UPDATE_ADMIN_PASSWORD=password)) as base:
                if source:
                    request, fields, _ = publisher_session(base, password)
                    request("/admin.php", dict(fields(), mode="optional", notes="线上说明\n第二行"),
                            authenticated=True, files={"package": ("layout.tipa", package_fixture(build))})
                headers = {"X-IK-Installation": "98d008fd-6b86-418c-ba12-b8ae2ffa3acf", "X-IK-Model": "iPhone15,3",
                           "X-IK-Version": version, "X-IK-Build": str(build), "X-IK-iOS": "16.6"}
                with urllib.request.urlopen(urllib.request.Request(base+"/api.php", headers=headers), timeout=6) as resp:
                    assert json.load(resp)["release"]["build"] == build
                with sqlite3.connect(database) as db:
                    now = int(time.time())
                    for age, count in enumerate([7, 12, 9, 5, 8, 6, 4, 7, 3, 4, 6, 2, 4, 1]):
                        for item in range(count):
                            identifier = hashlib.sha256(f'layout-{item}'.encode()).hexdigest()
                            db.execute("INSERT OR IGNORE INTO installations VALUES (?)", (identifier,))
                            db.execute("INSERT INTO activity (stamp,kind,installation,address,model,os,version,build) "
                                       "VALUES (?, 'open', ?, ?, ?, '16.6', ?, ?)",
                                       (now - age * 86400, identifier, f'192.0.2.{item + 1}', 'iPhone15,2' if item % 2 else 'iPhone15,3',
                                        version if age < 2 else '0.7.84', build if age < 2 else 106))
                    db.execute("INSERT INTO activity (stamp,kind,address,model,os,version,build) "
                               "VALUES (?, 'download', '192.0.2.10', 'iPhone', '17.0', ?, ?)", (now, version, build))
                    db.execute("UPDATE totals SET downloads=1")
                fixture = base64.b64encode(package_fixture(111)).decode()
                subprocess.run([sys.argv[3], base + "/", sys.argv[4]],
                               env=dict(os.environ, IK_LAYOUT_PASSWORD=password, IK_LAYOUT_PACKAGE=fixture),
                               check=True, timeout=50)
            return
        if len(sys.argv) in (4, 6) and sys.argv[1] == "--deployment":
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
                assert item["version"] == version and item["build"] == build and not item["required"]
                parsed = urllib.parse.urlsplit(item["downloadURL"])
                assert parsed.scheme == "https" and parsed.netloc == "sq.momowa.cn"
                with urllib.request.urlopen(base + parsed.path + "?" + parsed.query, timeout=6) as resp:
                    package = resp.read()
                    assert hashlib.sha256(package).hexdigest() == item["sha256"]
                with sqlite3.connect(site / "data/releases.sqlite3") as db:
                    assert db.execute("SELECT downloads FROM totals").fetchone() == (1,)
                assert not (site / "public/downloads").exists()
                publisher = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
                auth = {"Authorization": "Basic " + base64.b64encode(("admin:" + secret).encode()).decode()}
                url = base + "/admin.php"
                with publisher.open(urllib.request.Request(url, headers=auth), timeout=5) as response:
                    html = response.read().decode()
                form = {k: re.search(f'name="{k}" value="([^"]+)"', html)[1] for k in ["csrf", "revision"]}
                data, mime = multipart(form | {"notes": item["notes"], "mode": "optional"}, {"package": ("release.tipa", package)})
                with publisher.open(urllib.request.Request(url, data, auth | {"Content-Type": mime}), timeout=8) as response:
                    assert "已发布" in response.read().decode()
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
                check_browser_login(base, secret, rotate=True)
                with urllib.request.urlopen(base + "/api.php", timeout=6) as resp:
                    assert json.load(resp) == manifest
            print(f"Delivered ZIP, zero environment: seeded build {build}, counted download SHA-256, legacy migration, credential persistence and password rotation passed")
            if len(sys.argv) == 6:
                upgrade_deployed_site(tmp, env, sys.argv[4], sys.argv[5], sys.argv[2])
            return

        # Raw source remains usable on a fresh host without environment credentials.
        with serve(root / "update-site", tmp, env) as base:
            with urllib.request.urlopen(base + "/admin.php", timeout=6) as response:
                assert "管理员登录" in response.read().decode()
            path = Path(str(database) + ".first-login.php")
            assert path.stat().st_mode & 0o777 == 0o600
            check_browser_login(base, path.read_text().splitlines()[-1])
        print("Source-only installation: private first login, session rotation and logout passed")
    test_legacy(sys.argv[1] if len(sys.argv) > 1 else None)


def test_legacy(client=None):
    root = ROOT
    with tempfile.TemporaryDirectory(prefix="ik-legacy-") as folder:
        tmp = Path(folder)
        env = dict(os.environ)
        password = secrets.token_urlsafe(24)
        env["IK_UPDATE_ADMIN_PASSWORD"] = password
        database = tmp / "legacy.db"
        env["IK_UPDATE_DB"] = str(database)
        with sqlite3.connect(database) as db:
            db.execute("CREATE TABLE release (id INTEGER PRIMARY KEY, revision INTEGER NOT NULL, version TEXT NOT NULL,"
                       "build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL)")
            db.execute("INSERT INTO release VALUES (1, 4, '0.7.79', 101, 0, 'https://updates.example.test/a.tipa', 'previous')")
        with serve(root / "update-site", tmp, env, mock_portraits=True) as base:
            with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                row = json.load(response)["release"]
                assert row["build"] == 101 and row["notes"] == "previous" and row["sha256"] == ""
            with sqlite3.connect(database) as db:
                assert db.execute("SELECT revision FROM release").fetchone() == (4,)
            exercise(base, password, client, database, legacy=row)


if __name__ == "__main__":
    main()
