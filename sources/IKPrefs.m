#import <sys/stat.h>
#import <unistd.h>
#import "IKPrefs.h"
#import "IKBeadCopy.h"
#import "IKIslandView.h"

static UIColor *IKColorFromHex(NSString *hex, UIColor *fallback) {
    if (![hex isKindOfClass:[NSString class]]) return fallback;
    NSString *s = [hex stringByReplacingOccurrencesOfString:@"#" withString:@""];
    if (s.length != 6) return fallback;
    unsigned int v = 0;
    if (![[NSScanner scannerWithString:s] scanHexInt:&v]) return fallback;
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0
                           green:((v >> 8) & 0xFF) / 255.0
                            blue:(v & 0xFF) / 255.0
                           alpha:1.0];
}

@implementation IKPrefs

+ (instancetype)shared {
    static IKPrefs *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        s = [IKPrefs new];
        [s reload];
    });
    return s;
}

+ (BOOL)writeValue:(id)value forKey:(NSString *)key {
    if (!value || !key.length) return NO;
    NSString *path = IKPrefsPath;
    NSMutableDictionary *d = [[NSDictionary dictionaryWithContentsOfFile:path] mutableCopy] ?: [NSMutableDictionary dictionary];
    if ([d[key] isEqual:value]) return YES;
    d[key] = value;
    struct stat before;
    BOOL had = lstat(path.fileSystemRepresentation, &before) == 0 && S_ISREG(before.st_mode);
    if (![d writeToFile:path atomically:YES]) return NO;
    // 不是 root 时 lchown 会失败，那时文件本来就是自己的，不用管
    lchown(path.fileSystemRepresentation, had ? before.st_uid : 501, had ? before.st_gid : 501);
    chmod(path.fileSystemRepresentation, had ? (before.st_mode & 0777) : 0644);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(IKPrefsHUDChangedDarwin), NULL, NULL, true);
    return YES;
}

+ (void)log:(NSString *)message {
    NSString *path = [IKDataDir stringByAppendingPathComponent:@"island.log"];
    [[NSFileManager defaultManager] createDirectoryAtPath:IKDataDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], message];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!h) { [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil]; return; }
    if ([h seekToEndOfFile] > 200 * 1024) [h truncateFileAtOffset:0];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

// 开孔（系统岛待机时的黑色胶囊）的位置和大小。
// 能装巨魔的灵动岛机型只有 393 和 430 两种屏宽，这两种直接用系统自己的数值
// （iOS 16.6 的 SBUISystemApertureLayoutMetrics：sensorRegionSize 为 125 或 125.33 × 36.67，距屏幕顶部 11.33）。
// 其他尺寸先问系统的私有接口 -[UIScreen _exclusionArea]，问不到再用备用值
+ (CGRect)detectedIslandRect {
    UIScreen *screen = [UIScreen mainScreen];
    CGSize ss = screen.bounds.size;
    CGFloat sw = MIN(ss.width, ss.height), sh = MAX(ss.width, ss.height);
    BOOL (^near)(CGFloat) = ^BOOL(CGFloat w) { return fabs(sw - w) < 0.6; };

    NSString *source = @"table";
    CGSize size = CGSizeMake(126, 37.33);
    CGFloat top = 11.33;
    if (near(393)) {
        size = CGSizeMake(125.0, 36.67);
    } else if (near(430)) {
        size = CGSizeMake(125.33, 36.67);
    } else {
        // 备用值。402、440、420 宽的三组是在 iOS 26.5 模拟器（iPhone 17 Pro、17 Pro Max、Air）里
        // 用 _exclusionArea 读到的，没有在真机上核实；这些机型出厂就是 iOS 18 以上，本来也装不了巨魔。
        // 再其他的尺寸用稍大一点的默认值
        if (near(402))      { size = CGSizeMake(125.0, 36.67);  top = 14.0; }
        else if (near(440)) { size = CGSizeMake(125.33, 36.67); top = 14.0; }
        else if (near(420)) { size = CGSizeMake(125.33, 36.67); top = 20.0; }
        source = @"fallback";
        CGRect r = CGRectZero;
        @try {
            if ([screen respondsToSelector:NSSelectorFromString(@"_exclusionArea")]) {
                id area = [screen valueForKey:@"_exclusionArea"];
                if (area && [area respondsToSelector:NSSelectorFromString(@"rect")]) {
                    id v = [area valueForKey:@"rect"];
                    if ([v isKindOfClass:[NSValue class]]) r = [v CGRectValue];
                }
            }
        } @catch (__unused NSException *e) {}
        BOOL sane = r.size.width >= 80 && r.size.width <= 200 && r.size.height >= 25 && r.size.height <= 50
            && r.origin.y >= 0 && r.origin.y < 40;
        if (sane) {
            source = @"system";
            size = r.size;
            top = r.origin.y;
        }
    }
    CGRect rect = CGRectMake((sw - size.width) / 2, top, size.width, size.height);

    static NSString *lastLogged;
    NSString *line = [NSString stringWithFormat:@"geometry screen=%.0fx%.0f scale=%.0f island=%@ source=%@",
                      sw, sh, screen.scale, NSStringFromCGRect(rect), source];
    if (![line isEqualToString:lastLogged]) {
        lastLogged = line;
        [IKPrefs log:line];
    }
    return rect;
}

+ (double)windowLevelFromFile {
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:IKPrefsPath];
    NSInteger boost = [d[@"windowLevelBoost"] integerValue];
    // 覆盖系统岛时，自动档必须压过系统岛的遮罩。用户在真机上确认过，
    // 标准层级虽然高于系统岛内容，但启动时仍可能被系统岛场景压住。
    BOOL coveringIsland = [d[@"placement"] integerValue] != 0;
    if (coveringIsland && boost == 0) return IKWindowLevelHighest;
    if (boost == 1) return IKWindowLevelHigher;
    if (boost >= 2) return IKWindowLevelHighest;
    return IKWindowLevelStandard;
}

- (void)reload {
    // 直接读文件，避开 cfprefsd 缓存；配置 App 也是直接写这个文件
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:IKPrefsPath] ?: @{};
    BOOL (^b)(NSString *, BOOL) = ^BOOL(NSString *k, BOOL def) {
        id v = d[k];
        return v ? [v boolValue] : def;
    };
    double (^n)(NSString *, double) = ^double(NSString *k, double def) {
        id v = d[k];
        return v ? [v doubleValue] : def;
    };
    double (^clamp)(double, double, double) = ^double(double v, double lo, double hi) {
        return MIN(hi, MAX(lo, v));
    };

    self.enabled        = b(@"enabled", YES);
    self.notifEnabled   = b(@"notif", YES);
    NSArray *legacyApps = [d[@"notifApps"] isKindOfClass:NSArray.class] ? d[@"notifApps"] : nil;
    NSArray *selected = [d[@"beadSources"] isKindOfClass:NSArray.class] ? d[@"beadSources"] :
        (legacyApps ?: @[@"com.apple.mobilesms", @"com.apple.mobilemail"]);
    NSMutableSet *sources = [NSMutableSet new];
    for (id app in selected) {
        if ([app isKindOfClass:NSString.class] && [IKBeadSourceIDs() containsObject:[app lowercaseString]])
            [sources addObject:[app lowercaseString]];
    }
    self.beadSources = sources;
    self.beadsEnabled = b(@"beadsEnabled", self.notifEnabled && legacyApps.count > 0 && sources.count > 0);
    self.beadHaptics = b(@"beadHaptics", YES);
    self.beadHideCaptured = b(@"beadHideCaptured", YES);
    self.beadTapCopy = b(@"beadTapCopy", YES);
    self.beadCopyInForeground = b(@"beadCopyInForeground", NO);
    _beadCopyVerified = [IKBeadCopyEnvironment() isEqual:d[@"beadCopyVerifiedEnvironment"]];
    NSNumber *savedCodeStyle = d[@"codeStyle"];
    self.codeStyle = [savedCodeStyle isKindOfClass:NSNumber.class] && [savedCodeStyle isEqualToNumber:@(savedCodeStyle.integerValue)]
        ? IKCodeStyleForValue(savedCodeStyle.integerValue) : IKCodeDisplayStyleBeads;
    NSNumber *placement = d[@"codePlacement"];
    self.codePlacement = [placement isKindOfClass:NSNumber.class] && [placement isEqualToNumber:@(placement.integerValue)]
        ? IKCodePlacementForValue(placement.integerValue) : IKCodePlacementAutomatic;
    NSNumber *stay = d[@"beadStay"], *mode = d[@"beadColorMode"];
    self.beadStay = [@[@0, @5, @8, @12] containsObject:stay ?: @(-1)] ? stay.integerValue : 8;
    self.beadColorMode = [@[@1, @2] containsObject:mode ?: @0] ? mode.integerValue : 0;
    self.beadColor = IKColorFromHex(d[@"beadColor"], UIColor.systemTealColor);
    self.lyricEnabled   = b(@"lyric", YES);
    self.spinEnabled    = b(@"spin", YES);
    self.pauseStopsSpin = b(@"pauseStops", YES);
    self.lyricLines     = n(@"lyricLines", 2) >= 2 ? 2 : 1;
    self.showPastLyrics = [d[@"showPastLyrics"] isKindOfClass:NSNumber.class] ? [d[@"showPastLyrics"] boolValue] : YES;
    NSNumber *alignment = d[@"lyricAlignment"];
    NSInteger value = [alignment isKindOfClass:NSNumber.class] ? alignment.integerValue : 0;
    self.lyricAlignment = value >= 1 && value <= 3 ? value : 0;
    self.lyricOffsetX   = clamp(n(@"lyricOffsetX", 0), -120, 120);
    self.lyricOffsetY   = clamp(n(@"lyricOffsetY", 0), -12, 12);
    NSInteger style = [d[@"defaultMusicView"] isKindOfClass:NSNumber.class] ? [d[@"defaultMusicView"] integerValue] : 0;
    self.musicStyle     = style >= 0 && style <= 2 ? style : 0;
    self.defaultCompact = (self.musicStyle == 1);
    self.recordIndicator = b(@"recordIndicator", YES);
    self.landscapeFly   = b(@"landscapeFly", YES);
    NSInteger flyStyle = [d[@"landscapeFlyStyle"] isKindOfClass:NSNumber.class] ? [d[@"landscapeFlyStyle"] integerValue] : 1;
    self.landscapeFlyStyle = flyStyle >= 0 && flyStyle <= 5 ? flyStyle : 1;
    double (^bounded)(NSString *, double, double, double) = ^double(NSString *key, double fallback, double lo, double hi) {
        NSNumber *value = d[key];
        return [value isKindOfClass:NSNumber.class] && isfinite(value.doubleValue)
            ? clamp(value.doubleValue, lo, hi) : fallback;
    };
    self.landscapeFlyOpacity = bounded(@"landscapeFlyOpacity", 100, 0, 100);
    self.liquidGlass = [d[@"liquidGlass"] isKindOfClass:NSNumber.class] && [d[@"liquidGlass"] boolValue];
    double legacyTint = bounded(@"glassTintPercent", 12, 0, 60);
    self.glassTintPercent = bounded(@"glassTintPercent", 3, 0, 60);
    self.landscapeGlassTintPercent = bounded(@"landscapeGlassTintPercent", legacyTint == 12 ? 55 : legacyTint, 0, 60);
    IKGlassOptics optics = IKDefaultGlassOptics();
    if ([d[@"glassRefractionWidth"] isKindOfClass:NSNumber.class]) optics.edgeWidth = [d[@"glassRefractionWidth"] doubleValue];
    if ([d[@"glassThickness"] isKindOfClass:NSNumber.class]) optics.thickness = [d[@"glassThickness"] doubleValue];
    if ([d[@"glassRefractiveIndex"] isKindOfClass:NSNumber.class]) optics.refractiveIndex = [d[@"glassRefractiveIndex"] doubleValue];
    if ([d[@"glassStrength"] isKindOfClass:NSNumber.class]) optics.strength = [d[@"glassStrength"] doubleValue];
    if ([d[@"glassDispersion"] isKindOfClass:NSNumber.class]) optics.dispersion = [d[@"glassDispersion"] doubleValue];
    self.glassOptics = IKValidatedGlassOptics(optics);
    NSDictionary *layouts = [d[@"capsuleLayouts"] isKindOfClass:NSDictionary.class] ? d[@"capsuleLayouts"] : nil;
    NSMutableDictionary *adjustments = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"lyric", @"hang", @"compact", @"notification"]) {
        NSDictionary *values = layouts[key];
        if (![values isKindOfClass:NSDictionary.class]) continue;
        CGFloat (^delta)(NSString *, CGFloat) = ^CGFloat(NSString *field, CGFloat limit) {
            NSNumber *v = values[field];
            return [v isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)v) != CFBooleanGetTypeID() &&
                   isfinite(v.doubleValue) ? clamp(v.doubleValue, -limit, limit) : 0;
        };
        BOOL edges = values[@"left"] || values[@"right"] || values[@"top"] || values[@"bottom"];
        CGFloat x = delta(@"x", 120), y = delta(@"y", 120);
        CGFloat left = edges ? delta(@"left", 80) : delta(@"width", 160) / 2;
        CGFloat right = edges ? delta(@"right", 80) : left;
        CGFloat top = edges ? delta(@"top", 80) : 0;
        CGFloat bottom = delta(edges ? @"bottom" : @"height", 80);
        if (left || right || top || bottom || x || y) {
            IKCapsuleAdjustment adjustment = {top, left, bottom, right, x, y};
            adjustments[key] = [NSValue valueWithBytes:&adjustment objCType:@encode(IKCapsuleAdjustment)];
        }
    }
    self.capsuleLayouts = adjustments;
    self.fitSystemIsland  = b(@"fitSystemIsland", YES);
    self.netLyrics      = b(@"networkFallbackWhenMissing", NO);
    self.netUpcomingLyrics = b(@"networkForUpcomingLyrics", NO);
    self.wechatWorkLinkedAvatar = b(@"wechatWorkLinkedAvatar", NO);
    self.wechatLinkedAvatar = b(@"wechatLinkedAvatar", NO);
    self.douyinAvatarHost = [d[@"douyinAvatarHost"] isKindOfClass:NSString.class] ? d[@"douyinAvatarHost"] : @"";
    self.wechatAutoAvatar = b(@"wechatAutoAvatar", YES);
    self.glowBorder     = b(@"glowBorder", NO);
    self.glowBacklight  = b(@"glowBacklight", NO);
    self.backlightRadius = bounded(@"backlightRadius", 32, 16, 48);
    NSInteger preset = (NSInteger)n(@"glowPreset", 0);
    self.glowPreset     = preset >= 0 && preset <= 5 ? preset : 0;
    self.glowSeconds    = clamp(n(@"glowSeconds", 5), 2, 12);
    self.spinSeconds    = MAX(1.0, n(@"spinSeconds", 8));
    self.notifDuration  = MAX(1.0, n(@"notifDuration", 5));
    // 岛的位置和大小：plist 里写了就用写的，否则按机型识别
    CGRect auto_ = [IKPrefs detectedIslandRect];
    self.islandTop      = n(@"islandTop", auto_.origin.y);
    self.cutoutWidth    = n(@"cutoutWidth", auto_.size.width);
    self.cutoutHeight   = n(@"cutoutHeight", auto_.size.height);
    self.coverExtraWidth  = clamp(n(@"coverExtraWidth", 3), -12, 40);
    self.coverExtraHeight = clamp(n(@"coverExtraHeight", 3), -8, 16);
    self.coverOffsetY     = clamp(n(@"coverOffsetY", 0), -10, 10);
    self.coverCompactSide = clamp(n(@"coverCompactSide", 66), 40, 120);
    self.calibrateUntil   = n(@"calibrateUntil", 0);
    self.transitionStyle  = (NSInteger)n(@"transitionStyle", 0);
    self.windowLevelBoost = (NSInteger)n(@"windowLevelBoost", 0);
    self.placement      = (NSInteger)n(@"placement", 0);
    self.belowTop       = n(@"belowTop", 54);
    self.progressRing   = b(@"progressRing", YES);

    NSArray *apps = [d[@"notifApps"] isKindOfClass:[NSArray class]] ? d[@"notifApps"] : @[];
    self.notifApps = [NSSet setWithArray:apps];

    UIColor *lime = [UIColor colorWithRed:0xB8 / 255.0 green:0xF3 / 255.0 blue:0x4A / 255.0 alpha:1];
    self.accent = IKColorFromHex(d[@"accent"], lime);
    self.notifTitleColor = IKColorFromHex(d[@"notifTitleColor"], [UIColor whiteColor]);
    self.notifMessageColor = IKColorFromHex(d[@"notifMessageColor"], [UIColor colorWithWhite:1 alpha:0.66]);

    self.lyricColorMode = (NSInteger)n(@"lyricColorMode", 0);
    NSInteger baseMode = [d[@"lyricBaseColorMode"] isKindOfClass:NSNumber.class] ? [d[@"lyricBaseColorMode"] integerValue] : 3;
    self.lyricBaseColorMode = baseMode >= 0 && baseMode <= 3 ? baseMode : 3;
    self.lyricBaseColor = IKColorFromHex(d[@"lyricBaseColor"], UIColor.whiteColor);
    self.titleColorMode = (NSInteger)n(@"titleColorMode", 3);
    NSInteger artistMode = [d[@"artistColorMode"] isKindOfClass:NSNumber.class] ? [d[@"artistColorMode"] integerValue] : 0;
    self.artistColorMode = artistMode >= 0 && artistMode <= 2 ? artistMode : 0;
    self.artistColor = IKColorFromHex(d[@"artistColor"], lime);
    self.ringColorMode  = (NSInteger)n(@"ringColorMode", 1);
    self.lyricColor     = IKColorFromHex(d[@"lyricColor"], lime);
    self.titleColor     = IKColorFromHex(d[@"titleColor"] ?: d[@"songTitleColor"], [UIColor whiteColor]);
    self.ringColor      = IKColorFromHex(d[@"ringColor"], lime);
    self.lyricEffect    = (NSInteger)n(@"lyricEffect", 1);
    self.lyricFontSize  = MIN(18, MAX(13, n(@"lyricFontSize", 16)));
    NSInteger font = [d[@"lyricFontStyle"] isKindOfClass:NSNumber.class] ? [d[@"lyricFontStyle"] integerValue] : 0;
    self.lyricFontStyle = font >= 0 && font <= 3 ? font : 0;
    self.lyricShift     = clamp(n(@"lyricShift", 0), -2, 2);
}

@end
