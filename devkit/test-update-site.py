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


def package_fixture(build, *, xml=False, app_id="com.YiChen.LDDMH", name="灵动岛", binary=None,
                    executable=b"fixture", extra_app=False):
    info = dict(CFBundleIdentifier=app_id, CFBundleExecutable=binary or name,
                CFBundleVersion=str(build), CFBundleShortVersionString="0.8.0")
    buffer = BytesIO()
    with ZipFile(buffer, "w") as archive:
        archive.writestr(f"Payload/{name}.app/Info.plist",
                         plistlib.dumps(info, fmt=plistlib.FMT_XML if xml else plistlib.FMT_BINARY))
        if executable is not None:
            archive.writestr(f"Payload/{name}.app/{name}", executable)
        if extra_app:
            archive.writestr("Payload/Other.app/Info.plist", plistlib.dumps(info))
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


def exercise(base, password, client, database):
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

    def policy(build, required, avatar=None):
        obj = json.loads(request("/api.php"))
        assert obj.keys() == {"schema", "appId", "release", "avatarURL","about","access","plugins"} and obj["schema"] == 1 and obj["appId"] == "com.YiChen.LDDMH"
        if avatar is None:
            avatar = "https://sq.momowa.cn/about-default.png"
        assert obj["avatarURL"] == avatar
        row = obj["release"]
        assert (row is None if build == 0 else row["build"] == build and row["required"] is required and "revision" not in row)
        if client:
            subprocess.run([client, base + "/api.php", str(build), "required" if required else "optional", avatar], check=True, timeout=12)

    def fields():
        page = request("/admin.php", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("revision", "csrf")}

    def avatar_fields():
        page = request("/admin.php?tab=avatar", authenticated=True)
        return {key: re.search(f'name="{key}" value="([^"]+)"', page)[1] for key in ("avatar_revision", "csrf")}

    def publish(data, expected=200):
        return request("/admin.php", data, authenticated=True, expected=expected)

    assert "尚未发布" in request("/")
    assert 'href="plugin.php?id=qqmusic"' in request("/")
    assert "QM-YcLDD-0.6.7.deb" in request("/")
    assert json.loads(request("/api.php"))["plugins"][0]["file"] == "QM-YcLDD-0.6.7.deb"
    assert 'href="plugin.php?id=netease"' in request("/") and "NE-YcLDD-0.1.1.deb" in request("/")
    check_plugin(base)
    request("/plugin.php?id=other", expected=404)
    request("/plugin.php?id=qqmusic", method="POST", expected=405)
    assert "admin.php" not in request("/") and "管理员登录" in request("/admin.php?tab=stats")
    request("/data/releases.sqlite3", expected=404)
    if client:
        subprocess.run([client, base + "/test-redirect", "error", "302"], check=True, timeout=12)
    request("/admin.php", expected=403, extra_headers={"Host": "updates.example.test", "X-Forwarded-Proto": "https"})
    assert "管理员登录" in request("/admin.php")
    for tab, field in [("publish", "package"), ("access", "access_settings"), ("plugins","deb"), ("avatar", "portrait"), ("account", "logout"), ("stats", "q")]:
        page = request("/admin.php?tab=" + tab, authenticated=True)
        assert page.split("</nav>")[0].count('aria-current="page"') == 1 and f'?tab={tab}" aria-current="page"' in page
        assert f'"{field}"' in page and ('name="package"' in page) == (tab == "publish")
        assert ('name="portrait"' in page) == (tab == "avatar")
    policy(0, False)
    request("/avatar.php?current=initial", expected=204)
    avatar = "https://images.example.test/portrait.jpg?size=48&crop=1"
    profile = dict(avatar_fields(), action="avatar", avatar_url=avatar)
    publish(dict(profile, avatar_url="file:///tmp/avatar"), 422)
    publish(dict(profile, csrf="invalid"), 403)
    assert "当前头像未更改" in publish(profile, 422)
    policy(0, False)
    publish(dict(avatar_fields(), action="avatar", avatar_url=""))
    publish(dict(profile, avatar_url=""), 409)
    policy(0, False)
    about_page = request("/admin.php?tab=avatar", authenticated=True)
    about_form = dict(action="about", csrf=fields()["csrf"], author="测试", wechat="sample", intro="说明 <b>123</b>",
                      announcement="新公告", about_revision=re.search('name="about_revision" value="([0-9]+)"', about_page)[1])
    publish(dict(about_form, announcement="长"*501), 422)
    publish(dict(about_form, csrf="invalid"), 403)
    publish(about_form)
    publish(about_form, 409)
    assert '说明 &lt;b&gt;123&lt;/b&gt;' in request('/admin.php?tab=avatar', authenticated=True)
    assert json.loads(request('/api.php'))['about']['announcement'] == "新公告"
    draft = dict(fields(), version="0.7.80", build="102", mode="optional",
                 downloadURL="https://downloads.example.test/app-102.tipa", notes="深色外观 & <新版>", sha256="ab" * 32)
    publish(dict(draft, csrf="invalid"), 403)
    publish(dict(draft, downloadURL="http://downloads.example.test/app.tipa"), 422)
    publish(dict(draft, build="0"), 422)
    publish(dict(draft, sha256="invalid"), 422)
    publish(dict(draft, device_support=" "), 422)
    publish(dict(draft, system_support="x" * 201), 422)
    assert "请勾选确认" in publish(dict(draft, mode="required"), 422)
    assert json.loads(request("/api.php"))["release"] is None
    assert "已发布" in publish(draft)
    old_external = re.search(r'href="(download.php\?file=[0-9a-f]{64})"', request("/"))[1]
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
    assert old_external in edited and "复制下载链接" in request("/admin.php", authenticated=True)
    assert all(s in edited for s in ["重要更新", "修订说明", "iPhone &amp; TrollStore", "适配的系统版本", "2024 年 1 月 1 日",
                                     '&lt;<span class="keep">iPhone 14 Pro Max</span>&gt;'])
    assert "请勾选确认" in publish(mandatory | fields() | {"build": "103"}, 422)
    policy(102, True)
    publish(dict(avatar_fields(), action="avatar", avatar_url=avatar), 422)
    policy(102, True)
    publish(dict(avatar_fields(), action="avatar", avatar_url=""))
    publish(dict(draft, **fields()) | {"build": "101"}, 422)
    publish(dict(draft, **fields()))
    policy(102, False)
    publish(dict(draft, **fields()) | {"version": "0.7.81", "build": "103", "mode": "required",
                                     "notes": "第二版", "confirm_required": "1"})
    assert json.loads(request('/api.php'))['about']['history'][0] == {"version":"0.7.80","build":102,"notes":draft["notes"]}
    publish(dict(about_form, about_revision="1"), 409)
    policy(103, True)
    large = dict(draft, **fields()) | {"build": "1030", "version": "0.8.0", "notes": "临时构建"}
    assert "再次输入要发布的构建号" in publish(large, 422)
    publish(dict(large, confirm_build="1030"))
    correction = dict(draft, **fields())
    assert "再次输入要发布的构建号" in publish(correction, 422)
    publish(dict(correction, confirm_build="102"))
    policy(102, False)
    test_files_and_stats(base, request, fields, avatar_fields, draft, database, client)
    check_management(base, request, fields, database, draft)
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


def check_plugin(base):
    path = base + "/plugin.php?id=qqmusic"
    with urllib.request.urlopen(path, timeout=5) as response:
        data = response.read()
        assert response.headers.get_filename() == "QM-YcLDD-0.6.7.deb", response.headers.get_filename()
        assert data.startswith(b'!<arch>\n')
        assert hashlib.sha256(data).hexdigest() == "6585ea7121e9595477f587e302bf0dbca29eb58710af664d2c52c43e5a1ee5c0"
    with urllib.request.urlopen(urllib.request.Request(path, method='HEAD'), timeout=5) as response:
        assert not response.read() and int(response.headers["Content-Length"]) == len(data)
        assert response.headers.get_filename() == "QM-YcLDD-0.6.7.deb"
    print(f"QQ music DEB: GET, HEAD, filename and original SHA-256 passed, {len(data)} bytes")
    path = base + "/plugin.php?id=netease"
    name = "NE-YcLDD-0.1.1.deb"
    digest = "b8c3dc75e363130163668785cc3d4700ba9935efb54f4885dcc853298fad936b"
    for method in ("GET", "HEAD"):
        with urllib.request.urlopen(urllib.request.Request(path, method=method), timeout=5) as response:
            assert response.headers.get_filename() == name and int(response.headers["Content-Length"]) == 130180
            body = response.read()
            assert (hashlib.sha256(body).hexdigest() == digest if method == "GET" else body == b"")
    with urllib.request.urlopen(base + "/api.php", timeout=5) as response:
        plugin = next(p for p in json.load(response)["plugins"] if p["id"] == "netease")
        assert plugin["file"] == name and plugin["version"] == "0.1.1" and plugin["sha256"] == digest
    print("NetEase DEB: GET, HEAD, manifest, original SHA-256 and filename passed, 130180 bytes")


def activate(base, code, status=200, key="a", device="98d008fd-6b86-418c-ba12-b8ae2ffa3acf"):
    body = json.dumps(dict(code=code, installation=device, model="iPhone15,3")).encode()
    req = urllib.request.Request(base+"/authorize.php",body,{"X-IK-Grant":key*64,"Content-Type":"application/json"})
    try:
        response = urllib.request.urlopen(req,timeout=8)
    except urllib.error.HTTPError as exc:
        response = exc
    with response:
        assert response.status == status, (response.status, status)
        return json.load(response)


def check_management(base, request, fields, database, draft):
    def publish(data, status=200, files=None):
        return request("/admin.php", data, True, status, files=files)
    def feed(key=""):
        return json.loads(request("/api.php", extra_headers={"X-IK-Grant":key*64}))
    def panel(tab):
        return request("/admin.php?tab="+tab, authenticated=True)
    def access(action, **kwargs):
        rev = re.search('name="access_revision" value="([0-9]+)"',panel("access"))[1]
        return dict(csrf=fields()["csrf"],access_revision=rev,action="access_"+action,**kwargs)

    assert not feed()["access"]["enabled"]
    assert "管理员登录" in request("/admin.php?tab=access")
    request("/authorize.php",expected=405)
    publish(access("settings", enabled=1), 422)
    publish(access("create", label="x", days=1, slots=0), 422)
    create = access("create", label="测试", days=1, slots=1)
    publish(dict(create, csrf="bad"), 403)
    issued = publish(create)
    code = re.search(r"<code>([A-F0-9]{20})</code>",issued)[1]
    assert code not in panel("access") and code not in request("/api.php")
    publish(create,409)
    qr = (Path(__file__).resolve().parents[1]/"update-site/public/download-qr.png").read_bytes()
    settings = access("settings",enabled=1,account="示例",keyword="测试",help="说明")
    publish(settings,422,{"qr_image":("x.png",b"invalid")})
    publish(settings,files={"qr_image":("x.png",qr)})
    policy = feed()["access"]
    assert policy["account"]=="示例" and not policy["allowed"] and policy["enabled"]
    image = request("/avatar.php?qr=1&file="+policy["qr"],binary=True)
    assert hashlib.sha256(image).hexdigest()==policy["qr"]
    for _ in range(8):
        activate(base,"wrong-value",422)
    activate(base,code,429)
    with sqlite3.connect(database) as db:
        db.execute("UPDATE access_failures SET expires=0")
    first = activate(base,code)
    assert first["allowed"] and first["expires"] > time.time() and activate(base,code.lower()) == first
    assert feed("a")["access"]==first and not feed("b")["access"]["allowed"]
    other = "98d008fd-6b86-418c-ba12-b8ae2ffa3ace"
    activate(base,code,409,"b",other)
    with sqlite3.connect(database) as db:
        row = db.execute("SELECT installation,issued,code_id FROM grants").fetchone()
        db.execute("UPDATE grants SET expires=1")
    assert row[0][:8].upper() in panel("access")
    assert not feed("a")["access"]["allowed"]
    activate(base,code,409)
    unbind = access("unbind",installation=row[0],issued=row[1],code_id=row[2])
    publish(unbind)
    publish(unbind,409)
    assert activate(base,code,200,"b",other)["allowed"]
    publish(access("revoke",code_id=row[2]),422)
    publish(access("revoke",code_id=row[2],confirm=1))
    assert not feed("b")["access"]["allowed"]
    activate(base,code,422)
    phrase = secrets.token_hex(10)
    publish(access("create",label="共享",days=0,slots=2,passphrase=phrase))
    assert phrase not in panel("access")
    assert activate(base,phrase)["expires"]==0
    assert activate(base,phrase,200,"b",other)["allowed"]
    publish(access("settings",clear_qr=1))
    assert not feed()["access"]["enabled"] and not feed()["access"]["qr"]
    request("/avatar.php?qr=1&file="+policy["qr"],expected=404)
    print("Access: CSRF, one-time display, QR, 429, binding limit, retry, expiry, unbind, revoke, shared password and disable passed")

    plugin = dict(action="plugin",csrf=fields()["csrf"],plugin_id="qqmusic",name="QQ 音乐",version="0.6.8",
                  revision=0,notes="新说明",help="新教程")
    original = request("/plugin.php?id=qqmusic",binary=True)
    publish(plugin,422)
    publish(plugin,422,{"deb":("bad.deb",b"!<arch>\n")})
    publish(plugin,422,{"deb":("same.deb",original)})
    # Only change the timestamp in the fixture ar header. No plugin code is run.
    updated = original[:24] + b"1700000000  " + original[36:]
    upload = {"deb":("updated.deb",updated)}
    publish(plugin,files=upload)
    publish(plugin,409,upload)
    assert request("/plugin.php?id=qqmusic",binary=True)==updated
    def downloaded_name(player):
        with urllib.request.urlopen(base+"/plugin.php?id="+player,timeout=5) as response:
            return response.headers.get_filename()
    assert downloaded_name("qqmusic") == "QM-YcLDD-0.6.8.deb"
    assert feed()["plugins"][0]["file"] == "QM-YcLDD-0.6.8.deb"
    assert feed()["plugins"][0]["sha256"]==hashlib.sha256(updated).hexdigest()
    publish(dict(plugin,revision=1,notes="文字修订"))
    assert "文字修订" in request("/") and "QM-YcLDD-0.6.8.deb" in request("/")
    assert downloaded_name("qqmusic") == "QM-YcLDD-0.6.8.deb"
    publish(dict(plugin,plugin_id="newplayer",name="测试播放器",revision=-1),files=upload)
    assert len(feed()["plugins"])==3 and request("/plugin.php?id=newplayer",binary=True)==updated
    assert downloaded_name("newplayer") == "newplayer-0.6.8.deb"
    original_ne = request("/plugin.php?id=netease", binary=True)
    updated_ne = original_ne[:24] + b"1700000000  " + original_ne[36:]
    publish(dict(plugin, plugin_id="netease", name="网易云音乐", version="0.1.2"),
            files={"deb": ("different-name.deb", updated_ne)})
    assert downloaded_name("netease") == "NE-YcLDD-0.1.2.deb" and request("/plugin.php?id=netease", binary=True) == updated_ne
    assert downloaded_name("qqmusic") == "QM-YcLDD-0.6.8.deb"
    print("Plugin updates: invalid/same file, conflicts, notes, QQ, NetEase, third player passed")

    assert "编辑与撤回" in panel("publish") and 'name="version" value="0.7.81"' in panel("publish")
    pkg = package_fixture(103)
    publish(dict(fields(),mode="optional",notes="用于回滚"),files={"package":("first.tipa",pkg)})
    publish(dict(fields(),mode="optional",notes="待撤回"),files={"package":("second.tipa",package_fixture(104))})
    page = panel("publish&view=manage")
    rev = re.search('name="about_revision" value="([0-9]+)"',page)[1]
    history = {"action":"history","about_revision":rev,"history[103]":"历史修订","csrf":fields()["csrf"]}
    publish(history)
    publish(history,409)
    assert feed()["about"]["history"][0]["notes"] == "历史修订"
    withdraw = dict(fields(),action="withdraw")
    publish(withdraw,422)
    publish(dict(withdraw,confirm_withdraw=1))
    publish(dict(withdraw,confirm_withdraw=1),409)
    restored = feed()["release"]
    assert restored["build"]==103 and restored["notes"]=="历史修订"
    assert request("/download.php?file="+restored["sha256"],binary=True)==pkg
    publish(dict(fields(),action="withdraw",confirm_withdraw=1))
    assert feed()["release"]["build"]==102
    stale = fields()
    publish(dict(stale,action="withdraw",confirm_withdraw=1))
    assert feed()["release"] is None
    publish(draft | stale,409)
    publish(draft | fields())
    print("Release history: external defaults, edit, stale revision, TIPA restore, external restore, unpublish and republish passed")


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
    external = re.search(r'href="(download.php\?file=[0-9a-f]{64})"', page)[1]

    class StopRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None

    try:
        urllib.request.build_opener(StopRedirect()).open(base + "/" + external, timeout=5)
        raise AssertionError("missing file handoff")
    except urllib.error.HTTPError as error:
        with error:
            assert error.status == 302 and error.headers["Location"] == draft["downloadURL"]

    def upload(data, f, expected=200):
        return request("/admin.php", data, authenticated=True, files=f, expected=expected)

    first = dict(draft, **fields())
    pkg = package_fixture(105)
    upload(dict(first, csrf="bad"), {"package": ("test.tipa", pkg)}, 403)
    upload(first, {"package": ("test.tipa", b"broken archive")}, 422)
    upload(first, {"package": ("other.ipa", package_fixture(105, app_id="another.app"))}, 422)
    inspect = dict(action="inspect_package", csrf=first["csrf"])
    for xml in (True, False):
        preview = upload(inspect, {"package": ("test.tipa", package_fixture(104, xml=xml))})
        assert json.loads(preview)["build"] == 104
        legacy = {"package": ("灵动岛.tipa", package_fixture(106, xml=xml, name="TrollSpeed"))}
        assert "旧目录名" in json.loads(upload(inspect, legacy, 422))["error"]
        upload(dict(first, notes="误传旧包"), legacy, 422)
        assert manifest()["release"]["build"] == 102 and fields()["revision"] == first["revision"]
    for bad in (package_fixture(105, executable=None), package_fixture(105, executable=b""),
                package_fixture(105, binary="Other"), package_fixture(105, binary="../灵动岛"),
                package_fixture(105, extra_app=True), package_fixture(105, name="Other")):
        upload(inspect, {"package": ("bad.tipa", bad)}, 422)
    print("App identity: Chinese binary/XML accepted, retired bundle blocked on preview & publish, missing/empty executable, path and extra app rejected")
    for copied in ["", "   \r\n", first["notes"], " \r\n" + first["notes"].replace(" ", "　") + "\u200b"]:
        rejected = upload(dict(first, notes=copied), {"package": ("test.tipa", pkg)}, 422)
        assert '请填写本次更新说明' in rejected and 'name="expect_package"' in rejected
        assert manifest()['release']['build'] == 102 and fields()['revision'] == first['revision']
    first['notes'] = '新包说明'
    assert "已发布" in upload(first, {"package": ("test.tipa", pkg)})
    print("Fresh notes: blank, whitespace, repeated and reformatted rejected without publishing. New notes accepted.")
    data = manifest()["release"]
    assert data["build"] == 105 and data["version"] == "0.8.0" and data["sha256"] == hashlib.sha256(pkg).hexdigest()
    assert f'data-bytes="{len(pkg)}"' in request("/") and "<time datetime=" in request("/")
    assert set(data) == {"version","build","required","sha256","downloadURL","notes"}
    path = local(data["downloadURL"])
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
    inspected = json.loads(upload(preview, next_package))
    sha = hashlib.sha256(next_package['package'][1]).hexdigest()
    assert inspected == {'build':306,'version':'0.8.0','bytes':len(next_package['package'][1]),'sha256':sha,
                         'downloadURL':'https://sq.momowa.cn/download.php?file=' + sha}
    assert '与预览时不同' in upload(dict(posted, mode='optional', reviewed_sha='a'*64), next_package, 422)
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
    png = (Path(__file__).resolve().parents[1] / "Resources/Settings.bundle/AboutAvatar.png").read_bytes()
    upload(avatar, {"portrait": ("sample.png", b"not an image")}, 422)
    upload(avatar, {"portrait": ("sample.png", png)})
    portrait = local(manifest()["avatarURL"])
    assert request(portrait, binary=True).startswith(b"\x89PNG\r\n\x1a\n")
    upload(avatar, {"portrait": ("other.png", png)}, 409)
    # Simulate the response bytes at the QQ transport boundary without requesting an external URL.
    channel = 'https://channel.qpic.cn/psc?local-fixture'
    source = Path(__file__).resolve().parents[1]
    conversion = '''
        require 'update-site/releases.php';
        require 'update-site/uploads.php';
        $db = release_db();
        $portrait = imagecreatefrompng('Resources/Settings.bundle/AboutAvatar.png');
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
        foreach (['127.0.0.1','192.168.0.2','169.254.169.254','100.64.0.1','::1','224.0.0.1'] as $local) {
            if (public_portrait_ip($local)) { throw new Exception('Non-public address accepted'); }
        }
        try { imported_portrait('<html>403</html>'); throw new Exception('HTML accepted'); }
        catch (InvalidArgumentException $e) {}
        echo getimagesizefromstring($bytes)['mime'], ' to PNG, colors=', count($colors), PHP_EOL;
    '''
    subprocess.run(['php', '-r', conversion, channel], cwd=source, env=dict(os.environ, IK_UPDATE_DB=str(database)),
                   timeout=6, check=True)
    assert channel in request('/admin.php?tab=avatar', authenticated=True)
    replacement = local(manifest()['avatarURL'])
    assert request(replacement, binary=True).startswith(b'\x89PNG\r\n\x1a\n')
    # Same source address, new JPEG response, and this time the host lacks GD.
    original = '''
        require 'update-site/releases.php';
        require 'update-site/uploads.php';
        $db = release_db();
        $portrait = imagecreatefrompng('Resources/Settings.bundle/AboutAvatar.png');
        ob_start(); imagejpeg($portrait); $bytes=ob_get_clean();
        $form=['avatar_url'=>$argv[1], 'avatar_revision'=>about_profile($db)['avatar_revision']];
        save_avatar($db, $form, imported_portrait($bytes), fromLink:true);
        echo hash('sha256', $bytes);
    '''
    digest = subprocess.check_output(['php', '-d', 'disable_functions=imagecreatetruecolor', '-r', original, channel],
              cwd=source, env=dict(os.environ, IK_UPDATE_DB=str(database)), timeout=6).decode()
    changed = local(manifest()['avatarURL'])
    assert replacement != changed and changed.endswith(digest)
    with urllib.request.urlopen(base + changed, timeout=5) as response:
        assert response.headers['Content-Type'] == 'image/jpeg' and hashlib.sha256(response.read()).hexdigest() == digest
    with urllib.request.urlopen(base + '/avatar.php?current=after', timeout=5) as response:
        assert response.headers['X-IK-Avatar'] == digest and 'no-store' in response.headers['Cache-Control']
        assert hashlib.sha256(response.read()).hexdigest() == digest
    request(replacement, expected=404)
    def save_link(link, expected=422):
        return request('/admin.php', avatar_fields() | {'action': 'avatar', 'avatar_url': link},
                       authenticated=True, expected=expected)

    # The HTTP test host runs with curl disabled. The saved address and bytes must survive.
    retained = save_link(channel)
    assert '当前头像未更改' in retained and local(manifest()['avatarURL']) == changed
    other = channel + '-changed'
    failed = save_link(other)
    assert '当前头像未更改' in failed and '上传 PNG 或 JPEG' in failed and local(manifest()['avatarURL']) == changed
    remote = 'https://images.example.test/new.jpg?revision=2'
    assert '当前头像未更改' in save_link(remote)
    assert local(manifest()['avatarURL']) == changed and channel not in request('/api.php')
    assert '头像已保存' in save_link('', 200)
    assert manifest()['avatarURL'].endswith('/about-default.png')
    request(changed, expected=404)
    request('/avatar.php?current=reset', expected=204)
    print('Avatar: same source, changed content hash, raw JPEG fallback, correct MIME, failed import retention and reset passed')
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
def serve(site, tmp, env, *, disable_curl=False):
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
    addr = f"127.0.0.1:{port}"
    router = tmp / "router.php"
    router.write_text("<?php if ($_SERVER['REQUEST_URI'] === '/test-redirect') { "
                      "header('Location: /api.php', true, 302); return true; } return false;")
    with (tmp / "php.log").open("ab") as log:
        options = ["-d", "disable_functions=curl_init"] if disable_curl else []
        server = subprocess.Popen(["php", *options, "-d", f"session.save_path={tmp}", "-S", addr, "-t", str(site / "public"), str(router)],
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
    assert "发布版本" in admin and "关于页" in admin and csrf(admin) != csrf(login)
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
            assert old_build in (103, 104, 105, 106, 107, 108, 109, 110, 111, 112)
        with sqlite3.connect(site / "data/releases.sqlite3") as db:
            assert db.execute("PRAGMA user_version").fetchone() == ({103: 2, 104: 3, 105: 4, 106: 4, 107: 4, 108: 5, 109: 6, 110: 6, 111: 6, 112: 6}[old_build],)
            published = db.execute("SELECT published_at FROM release").fetchone()[0] if old_build >= 105 else None
            if old_build == 111:
                # The last QQ-only site allowed eleven custom players alongside QQ.
                package = (site / "plugins/QM-YcLDD-0.6.7.deb").read_bytes()
                db.executemany("INSERT INTO plugins(id,name,version,help,notes,digest,content,published,revision) "
                               "VALUES (?,?,?,?,?,?,?,?,?)",
                               [(f"player{i}", "测试播放器", "1", "测试", "更新", hashlib.sha256(package).hexdigest(),
                                 package, 1, 1) for i in range(11)])
            db.execute("UPDATE site SET avatar_url='https://images.example.test/p.png', avatar_revision=4")
            db.execute("UPDATE release SET required=1")
        if old_build == 111:
            with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                old_ids = {p["id"] for p in json.load(response)["plugins"]}
                assert len(old_ids) == 12 and "qqmusic" in old_ids and "netease" not in old_ids
        if old_build >= 109:
            old_phrase = re.search(r"^初始使用口令 (\S+)$", Path(old_login).read_text(), re.M)[1]
            assert activate(base, old_phrase)["allowed"]
        if old_build >= 104:
            usage = {"X-IK-Installation": "98d008fd-6b86-418c-ba12-b8ae2ffa3acf","X-IK-Model":"iPhone15,3",
                     "X-IK-Version":"0.7.82","X-IK-Build":"104","X-IK-iOS":"16.6"}
            with urllib.request.urlopen(urllib.request.Request(base+"/api.php", headers=usage), timeout=6) as resp:
                assert json.load(resp)["release"]["required"]
    with ZipFile(new_zip) as new:
        new.extractall(target)
        next_package = new.read("update-site/data/seed.tipa")
    with serve(site, target, env) as base:
        check_browser_login(base, secret)
        with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
            after = json.load(response)
            assert any(p["file"] == "NE-YcLDD-0.1.1.deb" for p in after["plugins"])
            if old_build == 111:
                assert len(after["plugins"]) == 13 and {p["id"] for p in after["plugins"]} == old_ids | {"netease"}
                print("Upgrade from full 111 catalog: all 12 players retained, NetEase added as 13th")
            assert after["access"]["enabled"] and not after["access"]["allowed"]
            if old_build >= 109:
                assert activate(base, old_phrase)["allowed"]
            assert after["release"]["required"] and after["release"]["build"] == old_build
            assert after["release"]["sha256"] == before["sha256"] and after["avatarURL"].endswith("/about-default.png")
        with sqlite3.connect(site / "data/releases.sqlite3") as db:
            assert db.execute("PRAGMA user_version").fetchone() == (6,)
            assert db.execute("SELECT avatar_url,avatar_revision FROM site").fetchone() == ('https://images.example.test/p.png',4)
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
        # Upload this release over the real earlier one. Previewing and rejection must not change the live asset.
        browser = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
        auth = {"Authorization": "Basic " + base64.b64encode(("admin:" + secret).encode()).decode()}
        admin = base + "/admin.php"
        with browser.open(urllib.request.Request(admin, headers=auth), timeout=6) as response:
            html = response.read().decode()
        form = {k: re.search(f'name="{k}" value="([^"]+)"', html)[1] for k in ["csrf", "revision"]}

        def post_package(file=next_package, **kwargs):
            data, content_type = multipart(form | kwargs, {"package": ("actual.tipa", file)})
            req = urllib.request.Request(admin, data, auth | {"Content-Type":content_type})
            try:
                with browser.open(req, timeout=8) as response:
                    return response.status, response.read().decode()
            except urllib.error.HTTPError as exc:
                with exc:
                    return exc.status, exc.read().decode()

        if old_build >= 109:
            status, payload = post_package(action="inspect_package", file=stored)
            if old_build == 109:
                assert status == 422
            else:
                assert status == 200 and json.loads(payload)["build"] == old_build
        status, payload = post_package(action="inspect_package")
        preview = json.loads(payload)
        assert status == 200 and preview["bytes"] == len(next_package)
        assert preview["sha256"] == hashlib.sha256(next_package).hexdigest()
        assert post_package(notes=before["notes"], mode="optional")[0] == 422
        with urllib.request.urlopen(base + "/api.php", timeout=5) as response:
            assert json.load(response)["release"] == after["release"]
        status, body = post_package(notes="本次发布新的使用说明", mode="optional",
                                    reviewed_build=str(preview["build"]), reviewed_sha=preview["sha256"])
        assert status == 200 and preview["downloadURL"] in body
        with urllib.request.urlopen(base + "/api.php", timeout=5) as response:
            payload = json.load(response)
            assert payload["release"]["downloadURL"] == preview["downloadURL"]
            assert payload["about"]["history"][0]["build"] == old_build
        print(f"Real TIPA {old_build} -> {preview['build']}: inspection, stale notes 422, unchanged mandate, new notes, archive and URL passed")
        if old_build >= 109:
            # New uploads require a Chinese app directory. Restoring an existing
            # snapshot must also work for 0.7.87 and retain its exact bytes.
            with browser.open(urllib.request.Request(admin, headers=auth), timeout=6) as response:
                page = response.read().decode()
            rollback = {k: re.search(f'name="{k}" value="([^"]+)"', page)[1] for k in ["csrf", "revision"]}
            rollback.update(action="withdraw", confirm_withdraw="1")
            req = urllib.request.Request(admin, urllib.parse.urlencode(rollback).encode(), auth)
            with browser.open(req, timeout=8) as response:
                assert response.status == 200
            with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                restored = json.load(response)["release"]
            assert restored["build"] == old_build and restored["required"]
            ref = urllib.parse.urlsplit(restored["downloadURL"])
            with urllib.request.urlopen(base + ref.path + "?" + ref.query, timeout=6) as response:
                assert response.read() == stored
            print(f"Withdrawal: original {old_build} TIPA restored byte-for-byte, prior policy preserved")
    print(f"Actual upgrade from build {old_build}: credentials, mandatory policy, avatar, package, history and publication date preserved")


def main():
    root = Path(__file__).resolve().parents[1]
    info = plistlib.loads((root / 'Resources/Info.plist').read_bytes())
    version, build = info['CFBundleShortVersionString'], int(info['CFBundleVersion'])
    with tempfile.TemporaryDirectory(prefix="ik-release-") as work:
        tmp = Path(work)
        database = tmp / "release.db"
        env = dict(os.environ, IK_UPDATE_DB=str(database))
        env.pop("IK_UPDATE_ADMIN_PASSWORD", None)
        if len(sys.argv) == 5 and sys.argv[1] == "--layout":
            with ZipFile(sys.argv[2]) as archive:
                archive.extractall(tmp)
                # The static QR was verified module by module against https://sq.momowa.cn/ in 0.7.83.
                qr = archive.read('update-site/public/download-qr.png')
                assert hashlib.sha256(qr).hexdigest() == '39b3cbaf0fa489a249b11570ab158bcffc1b728a18e813032c7542ed023c85fb'
            password = secrets.token_urlsafe(24)
            with serve(tmp / "update-site", tmp, dict(env, IK_UPDATE_ADMIN_PASSWORD=password)) as base:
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
                fixture = base64.b64encode(package_fixture(114)).decode()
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
                check_plugin(base)
                with urllib.request.urlopen(base + "/api.php", timeout=6) as resp:
                    manifest = json.load(resp)
                phrase = re.search(r"^初始使用口令 (\S+)$", Path(sys.argv[3]).read_text(), re.M)[1]
                assert phrase != secret and phrase not in (site / "deployment.php").read_text()
                assert manifest["access"]["enabled"] and not manifest["access"]["allowed"]
                assert activate(base, phrase)["allowed"]
                item = manifest["release"]
                assert item["version"] == version and item["build"] == build and not item["required"]
                parsed = urllib.parse.urlsplit(item["downloadURL"])
                assert parsed.scheme == "https" and parsed.netloc == "sq.momowa.cn"
                with urllib.request.urlopen(base + parsed.path + "?" + parsed.query, timeout=6) as resp:
                    name = "灵动岛_" + version + ".tipa"
                    assert 'filename="YcLDD-' in resp.headers["Content-Disposition"]
                    assert "filename*=UTF-8''" + urllib.parse.quote(name) in resp.headers["Content-Disposition"]
                    package = resp.read()
                    with ZipFile(BytesIO(package)) as delivered:
                        from tipa import verify
                        assert verify(delivered)["CFBundleVersion"] == str(build)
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
        password = secrets.token_urlsafe(24)
        env["IK_UPDATE_ADMIN_PASSWORD"] = password
        database = tmp / "legacy.db"
        env["IK_UPDATE_DB"] = str(database)
        with sqlite3.connect(database) as db:
            db.execute("CREATE TABLE release (id INTEGER PRIMARY KEY, revision INTEGER NOT NULL, version TEXT NOT NULL,"
                       "build INTEGER NOT NULL, required INTEGER NOT NULL, downloadURL TEXT NOT NULL, notes TEXT NOT NULL)")
            db.execute("INSERT INTO release VALUES (1, 4, '0.7.79', 101, 0, 'https://updates.example.test/a.tipa', 'previous')")
        with serve(root / "update-site", tmp, env, disable_curl=True) as base:
            with urllib.request.urlopen(base + "/api.php", timeout=6) as response:
                row = json.load(response)["release"]
                assert row["build"] == 101 and row["notes"] == "previous" and row["sha256"] == ""
            with sqlite3.connect(database) as db:
                assert db.execute("SELECT revision FROM release").fetchone() == (4,)
                db.execute("DELETE FROM release")
            exercise(base, password, sys.argv[1] if len(sys.argv) > 1 else None, database)


if __name__ == "__main__":
    main()
