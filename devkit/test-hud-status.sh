#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/hud-status
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-ios16.0-macabi" -sdk "$sdk" \
    -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" -Xcc -iframework -Xcc "$frameworks" \
    -module-cache-path "$out/modules" -Isources -Iheaders -Isupports \
    -Xcc -include -Xcc "$PWD/sources/IKHUDRunState.h" \
    -import-objc-header supports/hudapp-bridging-header.h sources/IKStore.swift \
    devkit/test-hud-status.swift -o "$out/test-hud-status"
"$out/test-hud-status"
