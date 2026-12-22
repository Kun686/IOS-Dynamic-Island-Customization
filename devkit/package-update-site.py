"""Build a ready-to-upload site and a separate owner-only login file."""
import argparse
import hashlib
from io import BytesIO
import json
import os
from pathlib import Path
import re
import secrets
import subprocess
import tempfile
import time
from zipfile import ZIP_DEFLATED, ZIP_STORED, ZipFile

from tipa import verify


def package(app, output):
    payload = app.read_bytes()
    with ZipFile(BytesIO(payload)) as archive:
        info = verify(archive)
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    if (info["CFBundleIdentifier"] != "com.YiChen.LDDMH" or info["IKUpdateManifestURL"] != "https://sq.momowa.cn/api.php"
            or not re.fullmatch(r"[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}", version)
            or not re.fullmatch(r"[1-9][0-9]{0,9}", build) or int(build) > 2147483647):
        raise ValueError("安装包的应用标识、官方接口或版本无效")
    secret = secrets.token_urlsafe(30)
    passphrase = secrets.token_hex(8).upper()
    digest = hashlib.sha256(payload).hexdigest()
    release = {"version": version, "build": build, "mode": "optional",
               "published_at": int(time.time()),
               "downloadURL": "https://sq.momowa.cn/download.php?file=" + digest,
               "notes": "修复网易云音乐切回已播歌曲时，歌名显示成歌词、整首歌词不同步的问题。\n插件列表不全时也能找到 QQ 音乐和网易云音乐的下载入口。", "sha256": digest}
    php = """$data=json_decode(stream_get_contents(STDIN), true, 512, JSON_THROW_ON_ERROR);
             $hash=password_hash($data['password'], PASSWORD_DEFAULT);
             echo "<?php\\nreturn ",var_export(['adminHash'=>$hash, 'accessHash'=>password_hash($data['passphrase'], PASSWORD_DEFAULT), 'release'=>$data['release'], 'seedPackage'=>true], true),";\\n";"""
    config = subprocess.run(["php", "-r", php], input=json.dumps({"password": secret, "passphrase": passphrase, "release": release}),
                            text=True, capture_output=True, check=True, timeout=10).stdout
    output.mkdir(parents=True, exist_ok=True)
    site = Path(__file__).resolve().parents[1] / "update-site"
    plugin_files = """require 'plugins.php'; $files = [];
        foreach (PLAYER_PLUGINS as $id => $item) {
            $files[plugin_filename($id, $item['version'])] = $item['sha256'];
        }
        echo json_encode($files, JSON_THROW_ON_ERROR);"""
    plugins = json.loads(subprocess.check_output(["php", "-r", plugin_files],
                                                cwd=site, timeout=10))
    files = ["README.md", "releases.php", "admin-auth.php", "uploads.php", "activity.php", "activity-report.php",
             "access.php", "access-panel.php", "public/authorize.php", "plugin-panel.php", "plugins.php", "public/plugin.php", "public/about-default.png",
             "data/.htaccess", "public/admin.php", "public/admin.js", "public/api.php", "public/download.php", "public/avatar.php",
             "public/index.php", "public/style.css", "public/icon.png", "public/download-qr.png"]
    for filename, checksum in plugins.items():
        name = "plugins/" + filename
        if hashlib.sha256((site / name).read_bytes()).hexdigest() != checksum:
            raise ValueError("联动插件校验失败")
        files.append(name)
    with tempfile.TemporaryDirectory(dir=output) as work:
        login = Path(work) / f"更新站管理员_{version}.txt"
        zipped = Path(work) / f"更新站部署包_{version}.zip"
        login.write_text(f"管理页 https://sq.momowa.cn/admin.php\n账号 admin\n密码 {secret}\n"
                         "管理员密码仅全新部署使用。升级现有站点沿用原管理员密码。\n"
                         f"初始使用口令 {passphrase}\n"
                         "全新部署或首次升级到授权版时生效，最多绑定 50 台，永久有效。后台「授权」可管理。再次覆盖不重置。\n"
                         "仅站主留存此文件，上传网站时只上传 ZIP。不要向用户发送整份文件或管理员密码。\n", encoding="utf-8")
        login.chmod(0o600)
        with ZipFile(zipped, "x", compression=ZIP_DEFLATED) as archive:
            for name in files:
                archive.write(site / name, "update-site/" + name)
            archive.write(site.parent / "players/QQMusic-LICENSE.md", "update-site/plugins/QQMusic-LICENSE.md")
            archive.write(site.parent / "players/NetEase-LICENSE.md", "update-site/plugins/NetEase-LICENSE.md")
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
