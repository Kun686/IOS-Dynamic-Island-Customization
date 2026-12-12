"""Upgrade an isolated v4 database. Optionally use an original site and real TIPA files."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import secrets
import sqlite3
import tempfile
from io import BytesIO
from zipfile import ZipFile


def local(url):
    origin = "https://sq.momowa.cn"
    assert url.startswith(origin + "/")
    return url[len(origin):]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--old-site", type=Path, help="Unmodified 0.7.85 update-site directory")
    parser.add_argument("--packages", type=Path, help="Directory containing 灵动岛美化_0.7.84.tipa and 灵动岛美化_0.7.85.tipa")
    args = parser.parse_args()
    suite = runpy.run_path(str(Path(__file__).with_name("test-update-site.py")))
    site = suite["ROOT"] / "update-site"
    if args.packages:
        old, new = [(args.packages / f"灵动岛美化_0.7.{version}.tipa").read_bytes() for version in (84, 85)]
        with ZipFile(BytesIO(new)) as archive:
            resource = "Payload/TrollSpeed.app/Settings.bundle/AboutAvatar.png"
            assert archive.read(resource) == suite["AVATAR"].read_bytes()
            print("Build 107: bundled AboutAvatar.png matches the source asset")
    else:
        old, new = [suite["package_fixture"](build) for build in (106, 107)]
    with tempfile.TemporaryDirectory(prefix="ik-upgrade-") as folder:
        tmp = Path(folder)
        database = tmp / "upgrade.db"
        password = secrets.token_urlsafe(24)
        env = dict(os.environ, IK_UPDATE_ADMIN_PASSWORD=password, IK_UPDATE_DB=str(database))
        with suite["serve"](args.old_site or site, tmp, env) as base:
            request, fields, avatar_fields = suite["publisher_session"](base, password)
            request("/admin.php", dict(avatar_fields(), action="avatar"), authenticated=True,
                    files={"portrait": ("sample.png", suite["AVATAR"].read_bytes())})
            request("/admin.php", dict(fields(), mode="required", notes="原说明\n请勿串版", confirm_required="1"),
                    authenticated=True, files={"package": ("old.tipa", old)})
            before = json.loads(request("/api.php"))
            release = before["release"]
            assert release["build"] == 106 and release["required"]
            avatar = local(before["avatarURL"])
            png = request(avatar, binary=True)
            path = local(release["downloadURL"])
            assert request(path, binary=True) == old

        # Without an old checkout, reconstruct the v4 schema by removing the only v5 column.
        link_only = tmp / "link-only.db"
        with sqlite3.connect(database) as db, sqlite3.connect(link_only) as copy:
            if not args.old_site:
                db.executescript("ALTER TABLE release DROP COLUMN legacy_revision; PRAGMA user_version=4;")
            assert db.execute("PRAGMA user_version").fetchone() == (4,)
            db.backup(copy)
            copy.execute("DELETE FROM assets WHERE kind='avatar'")
            copy.execute("UPDATE site SET avatar_url='https://images.example.test/p.png'")
        with suite["serve"](site, tmp, dict(env, IK_UPDATE_DB=str(link_only)), mock_portraits=True) as base:
            request, _, avatar_fields = suite["publisher_session"](base, password)
            assert "重新保存头像链接" in request("/admin.php", authenticated=True)
            assert json.loads(request("/api.php"))["avatarURL"] is None
            assert not (tmp / "portrait-requests").exists()
            (tmp / "portrait.bin").write_bytes(png)
            request("/admin.php", dict(avatar_fields(), action="avatar", avatar_url="https://images.example.test/p.png"),
                    authenticated=True)
            assert "重新保存头像链接" not in request("/admin.php", authenticated=True)
            assert local(json.loads(request("/api.php"))["avatarURL"]).startswith("/avatar.php?file=")
            print("Link-only upgrade: publish page warned, no automatic fetch, re-saving restored a hosted avatar")

        with suite["serve"](site, tmp, env) as base:
            request, fields, _ = suite["publisher_session"](base, password)
            assert json.loads(request("/api.php")) == before and request(avatar, binary=True) == png
            with sqlite3.connect(database) as db:
                assert db.execute("PRAGMA user_version").fetchone() == (5,)
                assert db.execute("SELECT downloads FROM totals").fetchone() == (1,)
            print(f"{'Original' if args.old_site else 'Fixture'} schema 4 -> 5: avatar, package, policy and count retained")
            files = {"package": ("new.tipa", new)}
            for notes in ("", "原说明\r\n请勿串版", "　"):
                error = request("/admin.php", dict(fields(), mode="optional", build="106", notes=notes),
                                authenticated=True, expected=422, files=files)
                assert "新构建" in error and json.loads(request("/api.php")) == before
                assert request(path, binary=True) == old
            edit = release | fields() | {"mode": "required", "notes": "同一构建改说明"}
            request("/admin.php", edit, authenticated=True)
            assert json.loads(request("/api.php"))["release"]["notes"] == edit["notes"]
            assert request(path, binary=True) == old
            request("/admin.php", dict(fields(), mode="optional", notes="安装包 107 的测试说明"),
                    authenticated=True, files=files)
            current = json.loads(request("/api.php"))["release"]
            assert current["build"] == 107 and current["sha256"] == hashlib.sha256(new).hexdigest()
            assert request(local(current["downloadURL"]), binary=True) == new
            request(path, expected=410)
            print(f"{'Real' if args.packages else 'Fixture'} TIPA 106 -> 107: three 422s, same-build edit, SHA-256 and 410 passed")


if __name__ == "__main__":
    main()
