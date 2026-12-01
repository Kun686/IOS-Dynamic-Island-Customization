from pathlib import Path
import runpy
import unittest


redact = runpy.run_path(str(Path(__file__).with_name("capture-notification-image.py")))["redact"]


class CaptureTests(unittest.TestCase):
    def test_intents_error_only(self):
        line = 'Dec  1 19:20:26 intents_helper(Intents)[65] <Error>: INImageService failed to retrieve image "/private/secret" Error Domain=IntentsErrorDomain Code=6004'
        self.assertEqual(redact(line), "19:20:26 intents_helper image op=retrieve error=IntentsErrorDomain(6004) reason=unspecified")

    def test_explicit_reason(self):
        line = "19:20:27 intents_helper[20] <Error>: retrieve stored image: permission denied, NSPOSIXErrorDomain Code=13 secret"
        self.assertEqual(redact(line), "19:20:27 intents_helper image op=retrieve error=NSPOSIXErrorDomain(13) reason=permission")

    def test_nested_errors_keep_only_domains_and_codes(self):
        line = ('19:20:26 intents_helper[65] <Error>: INImageService retrieve image '
                'Error Domain=IntentsErrorDomain Code=6004 UserInfo={NSUnderlyingError='
                'Error Domain=NSCocoaErrorDomain Code=260 "/private/image" '
                'Error Domain=NSPOSIXErrorDomain Code=2 "No such file"}')
        self.assertEqual(redact(line), "19:20:26 intents_helper image op=retrieve "
                         "error=IntentsErrorDomain(6004)>NSCocoaErrorDomain(260)>NSPOSIXErrorDomain(2) reason=missing")

    def test_correlation_marker(self):
        self.assertEqual(redact("19:20:25 TrollSpeed[543] <Notice>: IKAvatar request=42 app=wechat"),
                         "19:20:25 TrollSpeed request=42 app=wechat")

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
