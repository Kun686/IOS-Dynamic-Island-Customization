#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/update-tests
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
xcrun --sdk macosx clang -fobjc-arc -Isources devkit/test-hud-update-gate.m -framework Foundation -o "$out/hud-gate"
"$out/hud-gate"
xcrun swiftc -target "$(uname -m)-apple-ios16.0-macabi" -sdk "$sdk" \
    -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" -Xcc -iframework -Xcc "$frameworks" \
    -module-cache-path "$out/modules" -Isources -Iheaders -Isupports \
    -import-objc-header supports/hudapp-bridging-header.h sources/IKStore.swift devkit/test-updates.swift \
    -o "$out/client"
"$out/client"
python3 devkit/test-update-site.py "$out/client"
