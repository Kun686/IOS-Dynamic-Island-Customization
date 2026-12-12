"""Check raw portrait storage with GD decoding disabled on a disposable PHP server."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import runpy
import secrets
import subprocess
import tempfile
import urllib.request


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true",
                        help="Use real PHP cURL to fetch IK_TEST_AVATAR_URL instead of the offline fixtures")
    args = parser.parse_args()
    link = os.environ.get("IK_TEST_AVATAR_URL") if args.live else "https://images.example.test/portrait"
    if not link:
        parser.error("--live requires IK_TEST_AVATAR_URL")
    suite = runpy.run_path(str(Path(__file__).with_name("test-update-site.py")))
    with tempfile.TemporaryDirectory(prefix="ik-no-gd-") as folder:
        tmp = Path(folder)
        password = secrets.token_urlsafe(24)
        env = dict(os.environ, IK_UPDATE_DB=str(tmp / "test.db"), IK_UPDATE_ADMIN_PASSWORD=password)
        with suite["serve"](suite["ROOT"] / "update-site", tmp, env, mock_portraits=not args.live, no_gd=True) as base:
            request, _, avatar_fields = suite["publisher_session"](base, password)
            for fmt in ([None] if args.live else ["avif", "jpeg", "webp", "png"]):
                if fmt:
                    # The fixture encoder is separate from the server with its decoder disabled.
                    payload = subprocess.check_output([
                        "php", "-r", f"image{fmt}(imagecreatefrompng($argv[1]));", str(suite["AVATAR"])
                    ], timeout=5)
                    (tmp / "portrait.bin").write_bytes(payload)
                form = dict(avatar_fields(), action="avatar", avatar_url=link)
                status = request("/admin.php", form, authenticated=True)
                url = json.loads(request("/api.php"))["avatarURL"]
                if args.live and not url:
                    reasons = ("头像地址未通过校验", "域名解析失败", "主机缺少 cURL", "HTTP 403",
                               "头像下载失败", "图片超过 2 MiB", "返回的内容不是可用图片")
                    reason = next((item for item in reasons if item in status), "未保存图片")
                    raise SystemExit("Live portrait: " + reason)
                assert "已保存原图" in status and url, "PHP could not fetch a supported image"
                origin = "https://sq.momowa.cn"
                assert url.startswith(origin + "/avatar.php?file=")
                with urllib.request.urlopen(base + url[len(origin):], timeout=5) as response:
                    raw = response.read()
                    mime = response.headers.get_content_type()
                assert url == origin + "/avatar.php?file=" + hashlib.sha256(raw).hexdigest()
                assert raw and mime.startswith("image/")
                if fmt:
                    assert mime == "image/" + fmt and raw == payload
                print(f"{'Live cURL' if args.live else 'GD disabled'}: {mime}, {len(raw)} bytes, digest URL and MIME passed")


if __name__ == "__main__":
    main()
