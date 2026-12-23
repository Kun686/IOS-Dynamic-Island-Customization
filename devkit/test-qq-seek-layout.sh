#!/bin/sh
# Replay QQ and system playback events through the real music center, controller and UIKit rows.
set -eu
cd "$(dirname "$0")/.."
out=.build/qq-seek-layout
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
xcrun --sdk macosx clang -target "$(uname -m)-apple-ios16.0-macabi" -isysroot "$sdk" \
    -iframework "$frameworks" -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" \
    -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources -Iheaders -Isupports \
    -include supports/hudapp-bridging-header.h -Wno-incomplete-implementation -Wno-deprecated-declarations \
    devkit/test-music-center.m sources/IKController.m sources/IKIslandView.m sources/HUDBackdropView.mm \
    sources/QLSClient.m sources/QLSProtocol.m sources/IKQQMusicLink.m sources/NLSProtocol.m sources/IKNeteaseLink.m sources/IKLyricsTimeline.m \
    sources/IKPlaybackDiagnostic.m sources/IKLocalAvatar.m sources/IKNetLyrics.m \
    -framework UIKit -framework Foundation -framework CoreGraphics -framework ImageIO -framework QuartzCore \
    -lc++ -o "$out/test-qq-layout"
"$out/test-qq-layout" --qq-layout
