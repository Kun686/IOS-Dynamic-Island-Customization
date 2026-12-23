"""Collect a bounded, redacted notification image trace in the project's .build directory."""

import argparse
from datetime import datetime
import os
from pathlib import Path
import re
import selectors
import subprocess
import sys
import time


APP_PROCESSES = ("灵动岛", "TrollSpeed")
PROCESSES = ("SpringBoard", "usernotificationsd", "intents_helper", "intentsd", "assistantd",
             "siriactionsd", "suggestd", "INImageService", "UserNotificationsUIThumbnailPro", *APP_PROCESSES)
DETAIL_PROCESSES = {"intents_helper", "INImageService", "intentsd", *APP_PROCESSES}
HEADER = re.compile(r"^\s*(?:[A-Za-z]{3}\s+\d{1,2}\s+|\d{4}-\d\d-\d\d[T ])?"
                    r"(\d{2}:\d{2}:\d{2}(?:[.,]\d{1,9})?)\s+(?:[\w.-]+\s+)?("
                    + "|".join(PROCESSES) + r")(?:\([^)]*\))?\[(\d{1,12})\](?:\s+<\w+>)?:?\s*")
IMAGE = re.compile(r"INRemoteImageProxy|INImageService|intents-remote-image-proxy|"
                   r"IntentsErrorDomain.{0,100}\b600[0-9]\b|INIntentErrorImage", re.I)
IMAGE_ACTION = re.compile(r"(?:retriev(?:e|ing)|fetch(?:ing)?|load(?:ing)?|stor(?:e|ing)|resolv(?:e|ing)) "
                          r"(?:(?:the|a|remote|proxied|stored) )*image\b", re.I)
REASONS = (("permission", r"\b(?:denied|unauthori[sz]ed|not (?:entitled|allowed|authori[sz]ed|permitted)|missing entitlement|lacks? (?:the )?entitlement)\b|sandbox.{0,32}\bdeny"),
           ("missing", r"no such file|image (?:was )?not found|image does not exist|could not find (?:the |an? )?image"),
           ("timeout", r"timed out|request timeout|deadline exceeded"),
           ("connection", r"connection (?:was )?(?:invalidated|interrupted|refused)"),
           ("registration", r"service not registered|service is not available|no image service"),
           ("read", r"failed to read|could not read|unable to read"),
           ("decode", r"failed to decode|could not decode|unable to decode"),
           ("invalid", r"\binvalid\b"), ("sandbox", r"\bsandbox(?:ed)?\b"))
ERROR = re.compile(r"\b(IntentsErrorDomain|NSPOSIXErrorDomain|NSCocoaErrorDomain|NSOSStatusErrorDomain|NSMachErrorDomain)"
                   r"[\s\x22:()=]*(?:(?:error|code)[\s:=]+)?(-?[0-9]{1,6})\b", re.I)
REQUEST = re.compile(r"IKAvatar request=(\d{1,20}) app=(wechat|douyin|other)")
RESULT = re.compile(r"IKAvatar result=(\d{1,20}) stage=(input|local|publicFetch|default|service|resolvedFetch|"
                    r"serviceFetch|resolvedData|serviceData|wait) status=(ok|error|empty|skipped|busy|joined|shared|"
                    r"unavailable|unsupported|sameProxy|returnedImage|exception|timeout) "
                    r"domain=(-|other|IntentsErrorDomain|NSPOSIXErrorDomain|NSCocoaErrorDomain|NSOSStatusErrorDomain|"
                    r"NSMachErrorDomain|NSURLErrorDomain|YcLDDAvatar|IslandKitAvatar) code=(-?\d{1,20}) source=(\d{1,20})")
QUOTED = re.compile(r'"(?:\\.|[^"\\])*(?:"|\\?$)' r"|(?<!\w)'(?:\\.|[^'\\])*(?:'|\\?$)"
                    r"|“[^”]*(?:”|$)|‘[^’]*(?:’|$)|「[^」]*(?:」|$)|『[^』]*(?:』|$)|«[^»]*(?:»|$)"
                    r"|\x60[^\x60]*(?:\x60|$)")
FILE_END = r"\.(?:png|jpe?g|heic|gif|tiff?|webp|plist|json|sqlite|db|cache|bin)\b"
PATH_CHAR = r"(?:(?![,;:]\s)[^<>{}\]\)])"
LOCATION = re.compile(r"(?<![\w.+%@~-])(?:(?:[a-z][a-z0-9.+-]*:(?://|\?)|(?:https?|file|mailto|data|tel):|www\.)[^\s<>]*"
                      r"|(?:~[\w.-]*/|\.{0,2}/|[A-Z]:\\|\\\\|[\w.@%+-]+[/\\])(?:" + PATH_CHAR + r"*?"
                      + FILE_END + r"(?=\s|[,;:)]|$)|" + PATH_CHAR + r"*)|[\w.%+-]+" + FILE_END +
                      r"|[\w.+%-]+@[\w.-]+\.[\w-]+)", re.I)
IDENTIFIER = re.compile(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}|[\w.+~=-]{16,}", re.I)
PRIVATE_FIELD = re.compile(r"\b(?:title|subtitle|body|message|sender|recipient|handle|contact|userInfo|payload|"
                           r"identifier|proxyIdentifier|token)\s*[:=]\s*(?:<redacted>|.*)", re.I)
IMAGE_WORD = re.compile(r"\b(?:image|avatar|thumbnail)\b", re.I)
ERROR_PROSE = re.compile(r"\b(?:NSLocalizedFailureReason|NSLocalizedDescription|NSDebugDescription|reason|cause)"
                         r"\s*[:=]\s*([^,;{}\]]+?)(?=\s+[\w.]+\s*[:=]|[,;{}\]]|$)", re.I)


def image_detail(body):
    text = "".join(char if char.isprintable() else " " for char in body)
    text = QUOTED.sub("<redacted>", text)
    # Structured object dumps may contain unquoted notification text or nested values.
    parts = []
    depth = 0
    start = 0
    error_info = False
    has_error = ERROR.search(body) is not None
    for index, char in enumerate(text):
        if char == "{":
            if depth == 0:
                parts.append("<redacted>")
                start = index + 1
                error_info = re.search(r"\bUserInfo\s*=\s*$", text[max(0, index - 32):index], re.I) is not None
            depth += 1
        elif depth:
            if char == "}":
                depth -= 1
                if depth == 0 and error_info and has_error:
                    # NSError often puts the only explanation inside UserInfo. Preserve its wording
                    # after quote masking; path, identifier and private-field redaction still follows.
                    for match in ERROR_PROSE.finditer(text, start, index):
                        reason = match[1].strip()
                        if reason and reason != "<redacted>":
                            parts.extend((" (", reason, ")"))
        else:
            parts.append(char)
    text = "".join(parts)
    text = PRIVATE_FIELD.sub("<redacted>", text)
    text = LOCATION.sub("<redacted>", text)
    return " ".join(IDENTIFIER.sub("<redacted>", text).split())


def redact(line):
    """Produce one local record. Only image events from the listed render/service processes get prose."""
    header = HEADER.match(line)
    if not header:
        return None
    stamp, process, pid = header.groups()
    body = line[header.end():].strip()
    marker_text = re.sub(r"^\[[\w.:-]{1,96}\]\s*", "", body)
    if marker_text.startswith("IKAvatar "):
        if process in APP_PROCESSES and (REQUEST.fullmatch(marker_text) or RESULT.fullmatch(marker_text)):
            return f"{stamp} {process} {marker_text[9:]} pid={pid}"
        return None
    detail = process in DETAIL_PROCESSES
    if IMAGE.search(body) or (detail and (IMAGE_ACTION.search(body) or IMAGE_WORD.search(body))):
        code = re.search(r"\b(?:code\s*[=: ]\s*|error\s+|IntentsErrorDomain\s+)(600[0-9])\b", body, re.I)
        domains = [f"{m[1]}({m[2]})" for m in ERROR.finditer(body)][:3]
        reason = next((label for label, pattern in REASONS if re.search(pattern, body, re.I)), "unspecified")
        operation = next((verb for verb in ("retrieve", "fetch", "store", "load", "resolve") if verb in body.lower()), "unspecified")
        error = ">".join(domains) or (code[1] if code else "-")
        record = f"{stamp} {process} image op={operation} error={error} reason={reason}"
        if detail:
            record += " detail="
            message = image_detail(body)
            room = 300 - len(record)
            if len(message) > room:
                head = (room - 3) // 2
                message = message[:head] + " … " + message[-(room - head - 3):]
            record += message
        return record
    if process in ("SpringBoard", "usernotificationsd") and re.search(r"notification|bulletin", body, re.I):
        for bundle, app in (("com.tencent.xin", "wechat"), ("com.ss.iphone.ugc.aweme", "douyin")):
            if bundle in body.lower():
                return f"{stamp} {process} {app}-notification"
    return None


def capture(seconds):
    directory = Path(__file__).resolve().parents[1] / ".build"
    directory.mkdir(mode=0o700, exist_ok=True)
    name = f"notification-image-{datetime.now():%Y%m%d-%H%M%S-%f}-{os.getpid()}.log"
    directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory_fd)
    finally:
        os.close(directory_fd)
    with os.fdopen(fd, "w", encoding="utf-8") as output:
        print(f"file=.build/{name}", flush=True)
        return capture_to(seconds, output)


def capture_to(seconds, output):
    start = datetime.now().astimezone()
    begin = f"start={start.isoformat(timespec='seconds')} duration={seconds}s"
    print(begin, flush=True)
    print(begin, file=output)
    relay = subprocess.Popen(["idevicesyslog", "-x", "--no-colors", "-p", "|".join(PROCESSES)],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    deadline = time.monotonic() + seconds
    pending = b""
    oversized = False
    parsed = 0
    events = 0
    connected = False
    try:
        with selectors.DefaultSelector() as selector:
            selector.register(relay.stdout, selectors.EVENT_READ)
            while (remaining := deadline - time.monotonic()) > 0:
                if not selector.select(remaining):
                    break
                chunk = os.read(relay.stdout.fileno(), 16384)
                if not chunk:
                    break
                lines = (pending + chunk).split(b"\n")
                pending = lines.pop()
                for raw in lines:
                    if not oversized and len(raw) <= 65536:
                        line = raw.decode("utf-8", errors="replace")
                        connected |= line.lower().startswith("[connected")
                        parsed += bool(HEADER.match(line))
                        event = redact(line)
                        if event:
                            print(event, file=output)
                            events += 1
                    oversized = False
                if len(pending) > 65536:
                    oversized = True
                    pending = b""
        interrupted = time.monotonic() < deadline - 0.1
    finally:
        if relay.poll() is None:
            relay.terminate()
        try:
            relay.wait(timeout=2)
        except subprocess.TimeoutExpired:
            relay.kill()
            relay.wait(timeout=2)
        relay.stdout.close()
    end = (f"end={datetime.now().astimezone().isoformat(timespec='seconds')} "
           f"connected={int(connected or parsed > 0)} parsed={parsed} events={events} interrupted={int(interrupted)}")
    print(end, file=output)
    print(end)
    return int(interrupted or not (connected or parsed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=50, choices=range(1, 56), metavar="1..55")
    args = parser.parse_args()
    try:
        sys.exit(capture(args.seconds))
    except FileNotFoundError:
        sys.exit("idevicesyslog unavailable")
