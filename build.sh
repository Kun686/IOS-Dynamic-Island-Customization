#!/bin/sh

set -eu

# Build the signed 灵动岛 TIPA. The project/scheme keep their internal names.
APP_NAME=$(plutil -extract CFBundleExecutable raw -o - Resources/Info.plist)
APP_VERSION=$(plutil -extract CFBundleShortVersionString raw -o - Resources/Info.plist)
echo "Building $APP_NAME $APP_VERSION"

# Set GITHUB_WORKSPACE to home directory if not set
if [ -z "${GITHUB_WORKSPACE:-}" ]; then
    GITHUB_WORKSPACE="$HOME"
fi

# Set THEOS to the correct path
THEOS="$GITHUB_WORKSPACE/theos-roothide"
if [ ! -d "$THEOS" ]; then
    THEOS="$GITHUB_WORKSPACE/theos"
fi

# Build using Xcode. Keep the complete output so archive failures are not
# hidden by an optional formatter that may not be installed.
BUILD_DIR=".build"
BUILD_LOG="$BUILD_DIR/xcodebuild.log"
mkdir -p "$BUILD_DIR"

ARCHIVE="$BUILD_DIR/IslandKit.xcarchive"
rm -rf "$ARCHIVE"

# Headless hosts may not have the simulator service actool uses even for iphoneos.
# In that case package explicit device-sized PNG icons from the same master.
set --
if [ "${IK_PNG_ICONS:-0}" = 1 ]; then
    set -- "EXCLUDED_SOURCE_FILE_NAMES=Assets.xcassets" "ASSETCATALOG_COMPILER_GENERATE_SWIFT_ASSET_SYMBOL_EXTENSIONS=NO"
fi

BUILD_STATUS=0
if xcodebuild archive \
-scheme TrollSpeed \
-project TrollSpeed.xcodeproj \
-configuration Release \
-sdk iphoneos \
-destination 'generic/platform=iOS' \
-archivePath "$ARCHIVE" \
-derivedDataPath "$BUILD_DIR/DerivedData" \
CODE_SIGNING_ALLOWED=NO \
IPHONEOS_DEPLOYMENT_TARGET=16.0 \
THEOS="$THEOS" "$@" >"$BUILD_LOG" 2>&1; then
    :
else
    BUILD_STATUS=$?
fi
cat "$BUILD_LOG"
APP_PATH="$ARCHIVE/Products/Applications/$APP_NAME.app"
if [ "$BUILD_STATUS" -ne 0 ]; then
    echo "Error: xcodebuild failed with status $BUILD_STATUS" >&2
    exit "$BUILD_STATUS"
fi

if [ "${IK_PNG_ICONS:-0}" = 1 ]; then
    python3 - "$APP_PATH" <<'PYICONS'
import pathlib
import plistlib
import subprocess
import sys

app = pathlib.Path(sys.argv[1])
icons = {"Island60@2x": 120, "Island60@3x": 180, "Island76": 76,
         "Island76@2x": 152, "Island83.5@2x": 167}
for name, size in icons.items():
    subprocess.run(["sips", "-z", str(size), str(size), "Resources/icon.png", "--out",
                    str(app / (name + ".png"))], check=True, stdout=subprocess.DEVNULL)
path = app / "Info.plist"
info = plistlib.loads(path.read_bytes())
info.pop("CFBundleIconName", None)
for key, names in [("CFBundleIcons", ["Island60"]), ("CFBundleIcons~ipad", ["Island76", "Island83.5"])]:
    info[key] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": names}}
path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
PYICONS
fi
codesign --remove-signature "$APP_PATH" 2>/dev/null || true
chmod 0644 "$APP_PATH/Info.plist"
ldid -Ssupports/entitlements.plist "$APP_PATH"
if ! ldid -e "$APP_PATH/$APP_NAME" | grep -q "com.apple.springboard.accessibility-window-hosting"; then
    echo "Error: entitlements are missing from the signed binary" >&2
    exit 1
fi
python3 devkit/tipa.py "$APP_PATH" packages
