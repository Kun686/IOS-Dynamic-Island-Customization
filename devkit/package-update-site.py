"""Build a ready-to-upload site and a separate owner-only login file."""
import argparse
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import subprocess
import tempfile
import time
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile


def package(app, output):
    payload = app.read_bytes()
    with ZipFile(BytesIO(payload)) as archive:
        info = plistlib.loads(archive.read("Payload/TrollSpeed.app/Info.plist"))
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if (info["CFBundleIdentifier"] != "com.YiChen.LDDMH" or info["IKUpdateManifestURL"] != "https://sq.momowa.cn/api.php"
            or not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}", version)
            or not re.fullmatch(r"[1-9][0-9]{0,9}", build) or int(build) > 2147483647):
        raise ValueError("安装包的应用标识、官方接口或版本无效")
    secret = secrets.token_urlsafe(30)
    digest = hashlib.sha256(payload).hexdigest()
    release = {"version": version, "build": build, "mode": "optional",
               "published_at": int(time.time()),
               "downloadURL": "https://sq.momowa.cn/download.php?file=" + digest,
               "notes": "更新提示默认展开，方便选择稍后或跳过。\n修复更换头像后显示黑图的问题。\n打开 App 时自动发送使用诊断，可在「关于」复制诊断编号。", "sha256": digest}
    php = """$data=json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
             $hash=password_hash($data['password'], PASSWORD_DEFAULT);
             echo "<?php\\nreturn ",var_export(['adminHash'=>$hash, 'release'=>$data['release'], 'seedPackage'=>true], true),";\\n";"""
    config = subprocess.run(["php", "-r", php], input=json.dumps({"password": secret, "release": release}),
                            text=True, capture_output=True, check=True, timeout=10).stdout
    output.mkdir(parents=True, exist_ok=True)
    site = Path(__file__).resolve().parents[1] / "update-site"
    files = ["README.md", "releases.php", "admin-auth.php", "uploads.php", "activity.php", "activity-report.php",
             "data/.htaccess", "public/admin.php", "public/admin.js", "public/api.php", "public/download.php", "public/avatar.php",
             "public/index.php", "public/style.css", "public/icon.png", "public/download-qr.png"]
    with tempfile.TemporaryDirectory(dir=output) as work:
        login = Path(work) / f"更新站管理员_{version}.txt"
        zipped = Path(work) / f"更新站部署包_{version}.zip"
        login.write_text(f"管理页 https://sq.momowa.cn/admin.php\n账号 admin\n密码 {secret}\n"
                         "仅全新部署使用；升级现有站点沿用原管理员密码。仅站主留存此文件，上传网站时只上传 ZIP。\n", encoding="utf-8")
        login.chmod(0o600)
        with ZipFile(zipped, "x", compression=ZIP_DEFLATED) as archive:
            for name in files:
                archive.write(site / name, "update-site/" + name)
            archive.writestr("update-site/deployment.php", config)
            archive.writestr("update-site/data/seed.tipa", payload, compress_type=ZIP_STORED)
        # Publish the matching pair without replacing a previous owner's password.
        os.link(login, output / login.name)
        try:
            os.link(zipped, output / zipped.name)
        except OSError:
            (output / login.name).unlink()
            raise
        print(f"已生成 {zipped.name} 和 {login.name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    package(args.app, args.output)
