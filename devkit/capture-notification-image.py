"""Collect a bounded, content-free USB trace for one notification image request."""

import argparse
from collections import Counter
from datetime import datetime
import os
import re
import selectors
import subprocess
import sys
import time


PROCESSES = ("SpringBoard", "usernotificationsd", "intents_helper", "intentsd", "assistantd",
             "siriactionsd", "suggestd", "INImageService", "UserNotificationsUIThumbnailPro", "TrollSpeed")
HEADER = re.compile(r"\b(\d{2}:\d{2}:\d{2})(?:[.,]\d+)?\s+(?:(?:\S+)\s+)?("
                    + "|".join(PROCESSES) + r")(?:\([^)]*\))?\[\d+\]")
IMAGE = re.compile(r"INRemoteImageProxy|INImageService|intents-remote-image-proxy|"
                   r"IntentsErrorDomain.{0,100}\b600[0-9]\b|INIntentErrorImage", re.I)
IMAGE_ACTION = re.compile(r"(?:retriev(?:e|ing)|fetch(?:ing)?|load(?:ing)?|stor(?:e|ing)|resolv(?:e|ing)) "
                          r"(?:(?:the|a|remote|proxied|stored) )*image\b", re.I)
REASONS = (("permission", r"permission denied|operation not permitted|not authori[sz]ed|missing entitlement|lacks? (?:the )?entitlement"),
           ("missing", r"no such file|image (?:was )?not found|image does not exist|could not find (?:the |an? )?image"),
           ("timeout", r"timed out|request timeout|deadline exceeded"),
           ("connection", r"connection (?:was )?(?:invalidated|interrupted|refused)"),
           ("registration", r"service not registered|service is not available|no image service"),
           ("read", r"failed to read|could not read|unable to read"),
           ("decode", r"failed to decode|could not decode|unable to decode"))
ERROR = re.compile(r"\b(IntentsErrorDomain|NSPOSIXErrorDomain|NSCocoaErrorDomain|NSOSStatusErrorDomain|NSMachErrorDomain)"
                   r"[\s\x22:()=]*(?:(?:error|code)[\s:=]+)?(-?[0-9]{1,6})\b", re.I)


def redact(line):
    """Return only allowlisted tokens. Message bodies and object descriptions never leave this function."""
    header = HEADER.search(line)
    if not header:
        return None
    stamp, process = header.groups()
    body = line[header.end():]
    if process == "TrollSpeed":
        marker = re.search(r"\bIKAvatar request=(\d{1,20}) app=(wechat|douyin|other)\b", body)
        if marker:
            return f"{stamp} {process} request={marker[1]} app={marker[2]}"
    if IMAGE.search(body) or (process in ("INImageService", "intents_helper", "intentsd") and IMAGE_ACTION.search(body)):
        code = re.search(r"\b(?:code\s*[=: ]\s*|error\s+|IntentsErrorDomain\s+)(600[0-9])\b", body, re.I)
        domains = [f"{m[1]}({m[2]})" for m in ERROR.finditer(body)][:3]
        reason = next((label for label, pattern in REASONS if re.search(pattern, body, re.I)), "unspecified")
        operation = next((verb for verb in ("retrieve", "fetch", "store", "load", "resolve") if verb in body.lower()), "unspecified")
        error = ">".join(domains) or (code[1] if code else "-")
        return f"{stamp} {process} image op={operation} error={error} reason={reason}"
    if process in ("SpringBoard", "usernotificationsd") and re.search(r"notification|bulletin", body, re.I):
        for bundle, app in (("com.tencent.xin", "wechat"), ("com.ss.iphone.ugc.aweme", "douyin")):
            if bundle in body.lower():
                return f"{stamp} {process} {app}-notification"
    return None


def capture(seconds):
    start = datetime.now().astimezone()
    print(f"start={start.isoformat(timespec='seconds')} duration={seconds}s", flush=True)
    relay = subprocess.Popen(["idevicesyslog", "-x", "--no-colors", "-p", "|".join(PROCESSES)],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    deadline = time.monotonic() + seconds
    pending = b""
    oversized = False
    parsed = 0
    events = Counter()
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
                        parsed += bool(HEADER.search(line))
                        event = redact(line)
                        if event:
                            events[event] += 1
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
    for event, count in events.items():
        print(f"{event} count={count}")
    print(f"end={datetime.now().astimezone().isoformat(timespec='seconds')} "
          f"connected={int(connected or parsed > 0)} parsed={parsed} events={sum(events.values())} interrupted={int(interrupted)}")
    return int(interrupted or not (connected or parsed))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--seconds", type=int, default=50, choices=range(1, 56), metavar="1..55")
    args = parser.parse_args()
    try:
        sys.exit(capture(args.seconds))
    except FileNotFoundError:
        sys.exit("idevicesyslog unavailable")
