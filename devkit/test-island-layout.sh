#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/island-layout
mkdir -p "$out/modules"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
target="$(uname -m)-apple-ios16.0-macabi"
compile_catalyst() {
    xcrun --sdk macosx clang -target "$target" -isysroot "$sdk" \
        -iframework "$frameworks" -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" \
        -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -Isources "$@"
}
compile_catalyst \
    devkit/test-island-layout.m sources/IKIslandView.m sources/HUDBackdropView.mm -framework Foundation -framework CoreGraphics \
    -framework UIKit -framework QuartzCore -lc++ -o "$out/test-layout"
"$out/test-layout"
xcrun --sdk macosx swiftc -target "$target" -sdk "$sdk" \
    -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" -Xcc -iframework -Xcc "$frameworks" \
    -module-cache-path "$out/modules" -Isources -Iheaders -Isupports \
    -import-objc-header supports/hudapp-bridging-header.h sources/IKStore.swift \
    devkit/test-appearance-settings.swift -o "$out/test-settings"
"$out/test-settings"
compile_catalyst -Iheaders -Isupports -Idevkit/sim-harness -include supports/hudapp-bridging-header.h \
    -Wno-incomplete-implementation -Wno-nullability-completeness -Wno-deprecated-declarations \
    devkit/test-appearance-controller.m sources/IKController.m sources/IKIslandView.m sources/HUDBackdropView.mm sources/HUDMainWindow.mm \
    sources/IKLyricsTimeline.m sources/IKLocalAvatar.m devkit/sim-harness/HarnessStubs.m \
    -framework UIKit -framework CoreGraphics -framework ImageIO -framework QuartzCore -lc++ \
    -Wl,-sectcreate,__TEXT,__info_plist,devkit/sim-harness/Info.plist -o "$out/test-controller"
"$out/test-controller" "$PWD/$out"
