#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/notification-image-tests
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
xcrun --sdk macosx clang -target "$(uname -m)-apple-ios16.0-macabi" -isysroot "$sdk" \
    -iframework "$frameworks" -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" \
    -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources -Wno-incomplete-implementation \
    -Wno-objc-property-implementation devkit/test-notification-image.m sources/IKLocalAvatar.m sources/IKNetLyrics.m sources/IKLyricsTimeline.m \
    -framework Foundation -framework UIKit -framework ImageIO -framework Intents -framework IntentsUI \
    -framework UserNotifications -o "$out/test-notification-image"
"$out/test-notification-image" "$PWD/$out"
