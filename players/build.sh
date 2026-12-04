#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
sdk=${IK_PLAYER_SDK:-$(xcrun --sdk iphoneos --show-sdk-path)}
version=$(plutil -extract CFBundleShortVersionString raw "$root/Resources/Info.plist")
out="$root/packages/IslandKit-$version"
mkdir -p "$out" "$root/.build/player-modules"
build_player() {
    name=$1
    shift
    xcrun --sdk iphoneos clang -miphoneos-version-min=16.0 -arch arm64e -isysroot "$sdk" \
        -arch arm64 -dynamiclib -fobjc-arc -fmodules -fmodules-cache-path="$root/.build/player-modules" -O2 \
        -I"$root/sources" "$root/players/IKPlaybackDiagnostics.m" "$root/sources/IKPlaybackDiagnostic.m" "$@" \
        -framework Foundation -framework MediaPlayer -framework AVFoundation -framework CoreMedia -framework UIKit \
        -install_name "@rpath/$name.dylib" -o "$out/$name.dylib"
    codesign --force -s - "$out/$name.dylib"
    xcrun lipo -archs "$out/$name.dylib"
}
for name in QQMusic NetEase; do
    case "$name" in
        QQMusic) bundle=com.tencent.QQMusic; format=qrc ;;
        NetEase) bundle=com.netease.cloudmusic; format=yrc ;;
    esac
    build_player "IslandKit-$name" "-DIK_PLAYER_BUNDLE=\"$bundle\"" "-DIK_PLAYER_FORMAT=\"$format\"" \
        "-DIK_PLUGIN_BUILD=\"$version\"" \
        "$root/players/IKPlayerLyrics.m" "$root/players/IKHostModel.m" "$root/sources/IKLyricsTimeline.m"
done
build_player IslandKit-PlaybackDiagnostics -DIK_DIAGNOSTICS_ONLY=1
