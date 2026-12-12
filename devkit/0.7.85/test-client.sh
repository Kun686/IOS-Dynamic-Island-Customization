#!/bin/sh
# Run the update service tests even when the enclosing project is the 2.0 checkout.
set -eu
cd "$(dirname "$0")/../.."
app="$PWD/devkit/0.7.85"
out="$PWD/.build/updates-107"
mkdir -p "$out/modules" "$out/tmp"
export TMPDIR="$out/tmp/"
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
swiftbin=$(dirname "$(xcrun --find swift-frontend)")
target="$(uname -m)-apple-ios16.0-macabi"

if [ "$#" -eq 0 ]; then
    # The release service precedes the HUD code, which requires the full project's headers.
    python3 - "$app/sources/IKStore.swift" "$out/Updates.swift" <<'PY'
from pathlib import Path
import sys

service, marker, _ = Path(sys.argv[1]).read_text().partition("\n@MainActor\nfinal class HUDRunStatus:")
assert marker and "final class IKUpdateCenter:" in service
Path(sys.argv[2]).write_text(service)
PY
    set -- "$out/Updates.swift"
else
    base=$1
    xcrun --sdk macosx clang -fobjc-arc -I"$base/sources" "$base/devkit/test-hud-update-gate.m" \
        -framework Foundation -o "$out/hud-gate"
    "$out/hud-gate"
    set -- -I"$base/sources" -I"$base/headers" -I"$base/supports" \
        -import-objc-header "$base/supports/hudapp-bridging-header.h" "$app/sources/IKStore.swift"
fi
xcrun swift-frontend -c -parse-as-library -target "$target" -sdk "$sdk" -module-name IKUpdateTests \
    -F "$frameworks" -Xcc -iframework -Xcc "$frameworks" -module-cache-path "$out/modules" \
    "$@" devkit/test-updates.swift -o "$out/client.o"
xcrun --sdk macosx clang -target "$target" -isysroot "$sdk" -F "$frameworks" \
    -L "$sdk/System/iOSSupport/usr/lib" -L "$sdk/usr/lib/swift" -L "$swiftbin/../lib/swift/maccatalyst" \
    "$out/client.o" -o "$out/client"
(cd "$app" && "$out/client")
python3 devkit/test-legacy.py "$out/client"
