#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/qqmusic-link
mkdir -p "$out/modules"
xcrun --sdk macosx clang -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources devkit/test-qqmusic-link.m sources/IKQQMusicLink.m sources/QLSClient.m sources/QLSProtocol.m sources/IKLyricsTimeline.m -framework Foundation -o "$out/test-link"
"$out/test-link"
python3 devkit/test-qqmusic-link.py "$out/test-link"
