#import <Foundation/Foundation.h>

#define IKPlaybackDiagnosticsName @"playback-diagnostics.plist"
#define IKPlaybackLaunchName @"playback-launch.plist"
#define IKPlaybackDiagnosticsNotification "com.islandkit.lyrics/diagnostic"

#define IKPlaybackHistoryName @"playback-report.plist"
// 0.6.8 起插件另外写的一份：即时上报是否接入、显示字段变化的轨迹（只有编号）、“从播放器内部读取整首歌词”的状态
#define IKNativeSyncName @"native-sync.plist"
// 悬浮窗写给插件的开关：@{@"hostModel": BOOL, @"epoch": 整数}
#define IKPlayerOptionsName @"options.plist"

// Retain symbol-shaped field names. Values, absolute paths and arbitrary strings stay out of diagnostics.
BOOL IKMetadataSymbol(id key);
NSString *IKLyricTransportSummary(id status);
BOOL IKLyricSymbol(NSString *key);
NSDictionary *IKLyricFileShape(NSURL *url);
NSString *IKFileShapeSummary(NSDictionary *shape);
void IKRememberDiagnostic(NSURL *directory, NSDictionary *packet);
NSString *IKDiagnosticHistory(NSURL *directory, NSString *bundle);
static inline NSArray<NSString *> *IKPlaybackFieldNames(void) {
    return @[@"title",@"artist",@"album",@"duration",@"elapsed",@"rate",@"queueIndex",@"queueCount",
             @"externalID",@"persistentID",@"assetURL",@"mediaAssetURL",@"lyrics",@"artwork",@"mediaType",@"live"];
}

static inline NSString *IKPlayerVersion(id version) {
    if (![version isKindOfClass:NSString.class] || ![version length] || [version length] > 32) return @"?";
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"0123456789.-"];
    return [version rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound ? version : @"?";
}

NSString *IKDiagnosticSummary(NSDictionary *snapshot, NSString *bundle, double now, double wall);
// native-sync.plist → 几行文字（校验过的数字和符号形的名字，没有歌词文本）。不是这个播放器的、格式不对的返回 nil
NSString *IKNativeSyncSummary(NSDictionary *packet, NSString *bundle);
// 只有一行的简短状态，给设置页用；infoHook 为 NO 的旧插件返回 nil
NSString *IKNativeSyncBrief(NSDictionary *packet, NSString *bundle, double wall);

