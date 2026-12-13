from pathlib import Path
from contextlib import redirect_stdout
import io
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


module = runpy.run_path(str(Path(__file__).with_name("capture-notification-image.py")))
redact = module["redact"]


class CaptureTests(unittest.TestCase):
    def test_renamed_app(self):
        self.assertEqual(redact("23:10:11 灵动岛[543] <Notice>: IKAvatar request=42 app=wechat"),
                         "23:10:11 灵动岛 request=42 app=wechat pid=543")
        for domain in ("YcLDDAvatar", "IslandKitAvatar"):
            line = f"23:10:12 灵动岛[543] IKAvatar result=42 stage=service status=error domain={domain} code=1 source=42"
            self.assertIn("domain=" + domain, redact(line))

    def test_intents_error_only(self):
        line = 'Dec  1 19:20:26 intents_helper(Intents)[65] <Error>: INImageService failed to retrieve image "/private/secret" Error Domain=IntentsErrorDomain Code=6004'
        event = redact(line)
        self.assertIn("error=IntentsErrorDomain(6004)", event)
        self.assertIn("failed to retrieve image", event.partition(" detail=")[2])
        self.assertNotIn("/private", event)

    def test_explicit_reason(self):
        line = "19:20:27 intents_helper[20] <Error>: retrieve stored image: permission denied, NSPOSIXErrorDomain Code=13 secret"
        self.assertIn("error=NSPOSIXErrorDomain(13) reason=permission", redact(line))

    def test_nested_errors_keep_only_domains_and_codes(self):
        line = ('19:20:26 intents_helper[65] <Error>: INImageService retrieve image '
                'Error Domain=IntentsErrorDomain Code=6004 UserInfo={NSUnderlyingError='
                'Error Domain=NSCocoaErrorDomain Code=260 "/private/image" '
                'Error Domain=NSPOSIXErrorDomain Code=2 "No such file"}')
        self.assertIn("error=IntentsErrorDomain(6004)>NSCocoaErrorDomain(260)>NSPOSIXErrorDomain(2) reason=missing", redact(line))

    def test_unknown_wording_survives_only_for_image_processes(self):
        reason = "image lease belonged to an earlier session"
        for proc in ("intents_helper", "INImageService", "intentsd", "TrollSpeed", "灵动岛"):
            with self.subTest(proc=proc):
                self.assertIn(reason, redact(f"19:20:28 {proc}[19] <Error>: INRemoteImageProxy: {reason}"))
                self.assertIsNone(redact(f"19:20:28 {proc}[19] <Info>: private conversation"))
        for proc in ("SpringBoard", "usernotificationsd", "assistantd", "suggestd"):
            line = f"19:20:28 {proc}[19] <Notice>: INRemoteImageProxy {reason} title=secret"
            self.assertNotIn("detail=", redact(line))
            self.assertNotIn("secret", redact(line))
        self.assertIsNone(redact(f"19:20:28 mail[1] <Info>: 19:20:28 intentsd[19] INRemoteImageProxy: {reason}"))

    def test_sensitive_shapes_in_detail(self):
        prefix = "19:20:26 intents_helper[65] <Error>: INImageService fetch image: lease expired "
        sensitive = ('"a \\"private\\" phrase"', "'quoted note'", "「好友发来的消息」", "aabbccdd-1111-2222-3333-444455556666",
                     "1234567890123456", "AbCd1234_EfGh5678", "/private/var/pic", "~/Library/pic",
                     "folder/pic.jpeg", "https://host.example/p?name=alice", "intents-remote-image-proxy:?id=alice",
                     "www.example.com/a", "user@example.org", "body=short secret here", '"unfinished phrase')
        for value in sensitive:
            with self.subTest(value=value):
                event = redact(prefix + value)
                self.assertIn("lease expired", event)
                self.assertIn("<redacted>", event)
                self.assertNotIn(value, event)
        self.assertNotIn("private", redact(prefix + '"a \\"private\\" phrase"'))
        self.assertNotIn("secret", redact(prefix + "sender=secret name"))
        self.assertNotIn("unnamed", redact(prefix + "/private/folder\\ with\\ unnamed\\ spaces"))
        self.assertNotIn("Family Photo", redact(prefix + "/var/mobile/Family Photo.png; service closed the lease"))
        self.assertIn("service closed the lease", redact(prefix + "/var/mobile/Family Photo.png; service closed the lease"))
        self.assertIn("lease expired again", redact(prefix + "/var/mobile/pic.png lease expired again"))
        self.assertIn("lease expired again", redact(prefix + "UserInfo={name={private}} lease expired again"))
        long_event = redact(prefix + "reason " * 180 + "last lease was stale")
        self.assertLessEqual(len(long_event), 300)
        self.assertIn("lease expired", long_event)
        self.assertTrue(long_event.endswith("last lease was stale"))

    def test_reason_categories(self):
        for words in ("not entitled", "access denied", "unauthorized", "not allowed", "sandbox deny(1)"):
            self.assertIn("reason=permission", redact(f"19:20:27 intentsd[20] image request {words}"))
        self.assertIn("reason=invalid", redact("19:20:27 intentsd[20] image handle is invalid"))
        self.assertIn("reason=sandbox", redact("19:20:27 intentsd[20] image sandbox policy changed"))

    def test_nserror_reason_inside_userinfo(self):
        line = ('19:20:27 intentsd[20] image failed Error Domain=IntentsErrorDomain Code=6004 '
                'UserInfo={NSUnderlyingError={NSLocalizedFailureReason=cache lease ended early; title=secret}, '
                'NSDebugDescription="private message", contact=Alice}')
        event = redact(line)
        self.assertIn("cache lease ended early", event)
        for value in ("private message", "secret", "Alice"):
            self.assertNotIn(value, event)
        self.assertNotIn("personal note", redact("19:20:27 intentsd[20] image payload={reason=personal note}"))

    def test_result_marker_matches_request_and_keeps_only_schema(self):
        line = "19:20:26 TrollSpeed[17] <Notice>: IKAvatar result=42 stage=service status=error domain=IntentsErrorDomain code=6004 source=42"
        self.assertEqual(redact(line), "19:20:26 TrollSpeed result=42 stage=service status=error domain=IntentsErrorDomain code=6004 source=42 pid=17")
        self.assertIsNone(redact(line + " title=private"))
        self.assertIsNone(redact(line.replace("IntentsErrorDomain", "secret")))
        self.assertIsNone(redact(line.replace("TrollSpeed", "SpringBoard").replace("IntentsErrorDomain", "other")))

    def test_capture_writes_details_only_to_private_build_file(self):
        stream = ("19:20:26 TrollSpeed[17] IKAvatar request=42 app=wechat\n"
                  "19:20:26 TrollSpeed[17] IKAvatar result=42 stage=default status=error domain=IntentsErrorDomain code=6002 source=42\n"
                  "19:20:27 intentsd[20] <Error>: INImageService image lease has expired body=private text\n"
                  "19:20:27 TrollSpeed[17] IKAvatar result=42 stage=service status=error domain=IntentsErrorDomain code=6004 source=42")
        relay_code = f"import time; print({stream!r}, flush=True); time.sleep(2)"
        spawn = subprocess.Popen
        out = io.StringIO()
        with patch.object(subprocess, "Popen", side_effect=lambda argv, **kw: spawn([sys.executable, "-c", relay_code], **kw)):
            with redirect_stdout(out):
                self.assertEqual(module["capture"](1), 0)
        result = re.search(r"file=(\.build/[A-Za-z0-9._-]+)", out.getvalue())
        self.assertIsNotNone(result)
        path = Path(__file__).resolve().parents[1] / result[1]
        self.addCleanup(path.unlink)
        self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        content = path.read_text()
        self.assertIn("lease has expired", content)
        self.assertIn("request=42 app=wechat pid=17", content)
        for code in (6002, 6004):
            self.assertIn(f"code={code} source=42 pid=17", content)
        self.assertNotIn("private text", content)
        self.assertNotIn("lease has expired", out.getvalue())
        self.assertTrue(all(len(line) <= 300 for line in content.splitlines()))

    def test_symlink_cannot_redirect_capture(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            outside = root / "elsewhere"
            outside.mkdir()
            (root / ".build").symlink_to(outside, target_is_directory=True)
            capture = module["capture"]
            with patch.dict(capture.__globals__, {"__file__": str(root / "devkit" / "capture.py")}):
                with patch.object(subprocess, "Popen") as launch, self.assertRaises(OSError):
                    capture(1)
            launch.assert_not_called()
            self.assertEqual(list(outside.iterdir()), [])

    def test_correlation_marker(self):
        self.assertEqual(redact("19:20:25 TrollSpeed[543] <Notice>: IKAvatar request=42 app=wechat"),
                         "19:20:25 TrollSpeed request=42 app=wechat pid=543")
        self.assertEqual(redact("Dec  1 19:20:25.628 Phone TrollSpeed(Intents)[9] <Notice>: [default] IKAvatar request=42 app=wechat"),
                         "19:20:25.628 TrollSpeed request=42 app=wechat pid=9")

    def test_douyin_notification_is_redacted(self):
        self.assertEqual(redact("19:20:25 usernotificationsd[32] Bulletin com.ss.iphone.ugc.Aweme title=secret"),
                         "19:20:25 usernotificationsd douyin-notification")

    def test_ignore_unrelated_lines_and_contents(self):
        self.assertIsNone(redact("19:20:28 other[19] <Notice>: IntentsErrorDomain Code=6004"))
        self.assertIsNone(redact("19:20:28 SpringBoard[19] <Notice>: permission denied"))
        self.assertEqual(redact("19:20:25 SpringBoard[32] <Notice>: notification com.tencent.xin title=secret"),
                         "19:20:25 SpringBoard wechat-notification")


if __name__ == "__main__":
    unittest.main()
