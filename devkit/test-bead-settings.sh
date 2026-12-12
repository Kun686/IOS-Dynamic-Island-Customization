#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/bead-settings
mkdir -p "$out/modules" "$out/Settings.bundle"
cp Resources/icon.png "$out/icon.png"
cp Resources/Settings.bundle/AboutAvatar.png "$out/Settings.bundle/"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
target="$(uname -m)-apple-ios16.0-macabi"
for file in sources/IKIslandView.m sources/HUDBackdropView.mm sources/IKPrefs.m sources/IKController.m \
            sources/IKLocalAvatar.m sources/IKLyricsTimeline.m devkit/sim-harness/HarnessStubs.m; do
    xcrun clang -target "$target" -isysroot "$sdk" -iframework "$frameworks" -F "$frameworks" \
        -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources -Iheaders -Isupports -Idevkit/sim-harness \
        -include supports/hudapp-bridging-header.h -Wno-incomplete-implementation -Wno-deprecated-declarations \
        -c "$file" -o "$out/$(basename "$file").o"
done
xcrun swiftc -target "$target" -sdk "$sdk" -module-cache-path "$out/modules" -F "$frameworks" \
    -L "$sdk/System/iOSSupport/usr/lib" -Xcc -iframework -Xcc "$frameworks" -Isources -Iheaders -Isupports \
    -import-objc-header supports/hudapp-bridging-header.h -parse-as-library \
    sources/IKStore.swift sources/IKComponents.swift sources/IKGlassControls.swift sources/IKViews.swift \
    devkit/test-bead-settings.swift "$out"/*.o -framework ImageIO -lc++ \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker devkit/sim-harness/Info.plist -o "$out/capture"
"$out/capture" "${1:-$out/settings.png}"
