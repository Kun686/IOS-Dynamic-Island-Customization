#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/netease-link
mkdir -p "$out/modules"
xcrun --sdk macosx clang -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources devkit/test-netease-link.m sources/IKQQMusicLink.m sources/IKNeteaseLink.m sources/NLSProtocol.m sources/QLSClient.m sources/QLSProtocol.m sources/IKLyricsTimeline.m -framework Foundation -o "$out/test-link"
"$out/test-link"
python3 devkit/test-netease-link.py "$out/test-link"
