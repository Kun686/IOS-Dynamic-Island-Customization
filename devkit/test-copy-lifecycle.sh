#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=.build/copy-lifecycle
mkdir -p "$out/modules"
# Only the two Swift declarations referenced by the production app delegate
# are needed by the headless lifecycle fixture.
cat > "$out/TrollSpeed-Swift.h" <<'HEADER'
#import <UIKit/UIKit.h>
@protocol TSSettingsControllerDelegate <NSObject>
@end
@interface IKSettingsFactory : NSObject
+ (UIViewController *)makeSettingsViewController;
+ (void)prepareSettingsSurface:(UIView *)surface page:(UIViewController *)page;
@end
HEADER
sdk=$(xcrun --sdk macosx --show-sdk-path)
frameworks="$sdk/System/iOSSupport/System/Library/Frameworks"
xcrun --sdk macosx clang -target "$(uname -m)-apple-ios16.0-macabi" -isysroot "$sdk" \
    -iframework "$frameworks" -F "$frameworks" -L "$sdk/System/iOSSupport/usr/lib" \
    -fobjc-arc -fmodules -fmodules-cache-path="$out/modules" -I"$out" -Isources -Iheaders -Isupports \
    -include supports/hudapp-prefix.pch devkit/test-copy-lifecycle.m sources/IKLyricsTimeline.m \
    -framework Foundation -framework UIKit -o "$out/test-copy-lifecycle"
"$out/test-copy-lifecycle"
