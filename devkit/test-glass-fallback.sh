#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/glass-fallback
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
target="$(uname -m)-apple-ios16.0-macabi"
xcrun --sdk macosx clang -target "$target" -isysroot "$sdk" -iframework "$frameworks" -F "$frameworks" \
    -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources -c sources/IKPrefs.m -o "$out/IKPrefs.o"
xcrun --sdk macosx swiftc -target "$target" -sdk "$sdk" -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" \
    -Xcc -iframework -Xcc "$frameworks" -Isources -Iheaders -Isupports -module-cache-path "$out/modules" \
    -import-objc-header supports/hudapp-bridging-header.h sources/IKStore.swift sources/IKGlassControls.swift \
    devkit/test-glass-fallback.swift "$out/IKPrefs.o" -o "$out/test-fallback"
"$out/test-fallback"
