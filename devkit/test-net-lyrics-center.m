// 悬浮窗接入联网时间轴：用真的 IKMusicCenter.m，只替换平台回调、容器定位、日志和网络层（按 URL 取夹具）。
//   用法：test-net-lyrics-center <夹具目录> <输出目录>
#import "IKPrefs.h"
#import "MediaRemote.h"
#import "IKMusicCenter.h"
#import "IKNetLyrics.h"
#include <sys/stat.h>

static NSString *store, *bundle, *prefsFile, *fixtures;
static NSDictionary *metadata;
static BOOL playing = YES, netEnabled = YES, holdReplies;
static NSMutableArray<NSString *> *messages;
static NSMutableArray<NSURLRequest *> *requests;
static NSMutableArray *held;

@implementation UIImage
+ (instancetype)imageWithData:(NSData *)data { return data.length ? [self new] : nil; }
@end
@implementation IKPrefs
+ (instancetype)shared { static IKPrefs *prefs; if (!prefs) prefs = [IKPrefs new]; return prefs; }
- (BOOL)netLyrics { return netEnabled; }
+ (void)log:(NSString *)message { [messages addObject:message]; }
@end

@interface FixtureApp : NSObject
@property(nonatomic, strong) NSURL *dataContainerURL;
@end
@implementation FixtureApp
+ (instancetype)applicationProxyForIdentifier:(NSString *)bid {
    FixtureApp *app = [self new];
    app.dataContainerURL = [NSURL fileURLWithPath:[store stringByAppendingPathComponent:bid] isDirectory:YES];
    return app;
}
@end

#define NSClassFromString(name) FixtureApp.class
#undef IKDataDir
#define IKDataDir store
#undef IKPrefsPath
#define IKPrefsPath prefsFile
#import "../sources/IKMusicCenter.m"
#undef NSClassFromString
#define MRKEY(name) CFStringRef kMRMediaRemoteNowPlayingInfo##name = CFSTR(#name)
MRKEY(Title); MRKEY(Artist); MRKEY(Album); MRKEY(Duration); MRKEY(ElapsedTime); MRKEY(ArtworkData);
MRKEY(Timestamp); MRKEY(PlaybackRate); MRKEY(ExternalContentIdentifier); MRKEY(UniqueIdentifier); MRKEY(QueueIndex);
NSString *kMRMediaRemoteNowPlayingInfoDidChangeNotification = @"info";
NSString *kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification = @"playing";
NSString *kMRMediaRemoteNowPlayingApplicationDidChangeNotification = @"application";
void MRMediaRemoteRegisterForNowPlayingNotifications(dispatch_queue_t q) {}
void MRMediaRemoteGetNowPlayingInfo(dispatch_queue_t q, void (^reply)(CFDictionaryRef)) { reply((__bridge CFDictionaryRef)metadata); }
void MRMediaRemoteGetNowPlayingApplicationIsPlaying(dispatch_queue_t q, void (^reply)(Boolean)) { reply(playing); }
void MRMediaRemoteGetNowPlayingApplicationDisplayID(dispatch_queue_t q, void (^reply)(NSString *)) { reply(bundle); }

static int count;
static void check(BOOL ok, const char *message) {
    if (!ok) {
        fprintf(stderr, "FAIL %s\n", message);
        for (NSString *m in messages) fprintf(stderr, "  log: %s\n", m.UTF8String);
        exit(1);
    }
    count++;
}

static void pump(double seconds) {
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static NSData *fixture(NSString *name) {
    return [NSData dataWithContentsOfFile:[fixtures stringByAppendingPathComponent:name]];
}
static NSData *json(NSDictionary *object) { return [NSJSONSerialization dataWithJSONObject:object options:0 error:nil]; }
static NSString *param(NSURL *url, NSString *name) {
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems)
        if ([item.name isEqual:name]) return item.value;
    return nil;
}

static NSData *route(NSURL *url) {
    if ([url.path hasSuffix:@"client_search_cp"]) {
        if ([param(url, @"w") hasPrefix:@"晴天"]) return fixture(@"qq-search-qingtian.json");
        return json(@{@"code":@0, @"data":@{@"song":@{@"list":@[]}}});
    }
    if ([url.path hasSuffix:@"fcg_query_lyric_new.fcg"]) return fixture(@"qq-lyric-qingtian.json");
    if ([url.path isEqual:@"/api/search/get/web"]) {
        if ([param(url, @"s") hasPrefix:@"晴天"]) return fixture(@"netease-search-qingtian.json");
        if ([param(url, @"s") hasPrefix:@"十年"]) return fixture(@"netease-search-shinian.json");
        return json(@{@"result":@{@"songCount":@0}, @"code":@200});
    }
    if ([url.path isEqual:@"/api/song/lyric"]) {
        return [param(url, @"id") isEqual:@"66842"] ? fixture(@"netease-lyric-shinian.json") : json(@{@"nolyric":@YES, @"code":@200});
    }
    return nil;
}

// 依次把挂起的回包送回去（每送一个可能又发出下一个请求）
static void flush(void) {
    while (held.count) {
        NSArray *next = held.firstObject;
        [held removeObjectAtIndex:0];
        IKNetReply reply = next[1];
        NSData *data = route([next[0] URL]);
        reply(data, data ? 200 : 0, nil);
    }
}

static NSDictionary *settingsTarget(void) {
    __block NSDictionary *result;
    __block BOOL finished = NO;
    [IKMusicCenter requestImportTarget:^(NSDictionary *target) { result = target; finished = YES; }];
    double deadline = NSProcessInfo.processInfo.systemUptime + 2.5;
    while (!finished && NSProcessInfo.processInfo.systemUptime < deadline) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    return result;
}

static NSUInteger netFiles(void) {
    return [NSFileManager.defaultManager contentsOfDirectoryAtPath:[store stringByAppendingPathComponent:@"NetTimelines"] error:nil].count;
}

static BOOL logged(NSString *line) { return [messages containsObject:line]; }

static void play(NSDictionary *info) { metadata = info; [IKMusicCenter.shared refresh]; }

int main(int argc, const char **argv) { @autoreleasepool {
    if (argc != 3) return 2;
    fixtures = @(argv[1]);
    char scratch[] = "/tmp/ik-hud.XXXXXX";
    const char *directory = mkdtemp(scratch);
    if (!directory) return 2;
    store = @(directory);
    prefsFile = [store stringByAppendingPathComponent:@"prefs.plist"];
    // 0.6.8 起联网匹配默认关：这里模拟用户在设置里打开了它
    [NSFileManager.defaultManager createDirectoryAtPath:store withIntermediateDirectories:YES attributes:nil error:nil];
    [@{@"networkFallbackWhenMissing":@YES} writeToFile:prefsFile atomically:YES];
    messages = [NSMutableArray array];
    requests = [NSMutableArray array];
    held = [NSMutableArray array];
    IKNetSettleSeconds = 0.3;
    IKNetLyricsClient.shared.transport = ^(NSURLRequest *request, IKNetReply reply) {
        [requests addObject:request];
        if (holdReplies) { [held addObject:@[request, [reply copy]]]; return; }
        NSData *data = route(request.URL);
        reply(data, data ? 200 : 0, nil);
    };
    IKMusicCenter *m = IKMusicCenter.shared;
    bundle = @"com.tencent.QQMusic";

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *oldCache = [store stringByAppendingPathComponent:@"NetTimelines"];
    [fm createDirectoryAtPath:oldCache withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *automatic = [oldCache stringByAppendingPathComponent:@"old.plist"];
    NSString *other = [oldCache stringByAppendingPathComponent:@"user.plist"];
    NSString *active = [store stringByAppendingPathComponent:@"active-recording.plist"];
    [@{@"source":@"net", @"lines":@[@"historical lyric"]} writeToFile:automatic atomically:YES];
    [@{@"source":@"manual"} writeToFile:other atomically:YES];
    [@{@"carLyric":@"historical line"} writeToFile:active atomically:YES];
    IKRemoveOldLyricCaches();
    check(![fm fileExistsAtPath:automatic] && ![fm fileExistsAtPath:active] && [fm fileExistsAtPath:other],
          "upgrade removes generated lyric data and leaves an unrelated file in place");
    [fm removeItemAtPath:other error:nil];

    // 1. 稳定后查询，命中后只在当前会话内按位置换句。
    play(@{@"Title":@"晴天", @"Artist":@"周杰伦", @"Duration":@269.4, @"ElapsedTime":@30, @"QueueIndex":@1});
    check(!requests.count && !m.lyricsBridgeActive, "no request until the baseline title has settled");
    pump(0.2);
    check(!requests.count, "still waiting inside the settle window");
    pump(0.5);
    check(requests.count == 2 && [param(requests[0].URL, @"w") isEqual:@"晴天 周杰伦"], "QQ app queries QQ with title and artist");
    check(m.lyricsBridgeActive && [m.bridgeLyric isEqual:@"故事的小黄花"] && [m.bridgeNextLyric isEqual:@"从出生那年就飘着"] &&
          [m.bridgeTitle isEqual:@"晴天"], "timeline line follows the playback position");
    check(logged(@"net lyrics app=com.tencent.QQMusic provider=qq result=hit lines=24 dt=0.4"), "hit log without title or lyrics");
    NSDictionary *inMemory = m.netTimeline;
    check([inMemory[@"source"] isEqual:@"net"] && [inMemory[@"lines"] count] == 24 &&
          IKSameRecording(m.recording, inMemory) && !netFiles(), "one in-memory timeline and no cache file");
    check([settingsTarget()[@"mode"] isEqual:@"联网时间轴（QQ 音乐）"], "settings names the active QQ provider");
    NSString *(^snapshot)(void) = ^NSString *{
        [m recordHUDPlaybackState:2 hiddenRows:0 visible:YES lyricText:YES lyricRow:2 geometry:@{}];
        return IKHUDPlaybackSummary(m.hudPlaybackSnapshot);
    };
    check([snapshot() containsString:@"lyricSource=net provider=qq（QQ 音乐）"], "report identifies the active QQ score");

    // 2. 同一会话复用时间轴。重播开启新会话并重新取得歌词。
    play(@{@"Title":@"晴天", @"Artist":@"故事的小黄花", @"Duration":@269.4, @"ElapsedTime":@30.4, @"QueueIndex":@1});
    NSDictionary *line = inMemory[@"lines"][IKCurrentLyricIndex(inMemory[@"lines"], 30.4)];
    NSDictionary *cue = m.reportedLyricCue;
    check(m.lyricsBridgeActive && [m.bridgeLyric isEqual:line[@"text"]] && [cue[@"networkTimed"] boolValue] &&
          [cue[@"start"] isEqual:line[@"start"]] && fabs([cue[@"duration"] doubleValue] -
          ([line[@"end"] doubleValue] - [line[@"start"] doubleValue])) < 0.001 && requests.count == 2,
          "matching device text borrows the actual current sentence bounds without a request");
    netEnabled = NO;
    [m refreshLyricsBridge];
    check(![m.reportedLyricCue[@"networkTimed"] boolValue] && fabs([m.reportedLyricCue[@"start"] doubleValue] - 30.4) < 0.05,
          "turning matching off restores the original observation anchor on the same local line");
    netEnabled = YES;
    [m refreshLyricsBridge];
    check([m.reportedLyricCue isEqual:cue], "re-enabling matching reuses the in-session cue");
    double nextStart = [inMemory[@"lines"][IKCurrentLyricIndex(inMemory[@"lines"], 30.4) + 1][@"start"] doubleValue];
    play(@{@"Title":@"晴天", @"Artist":@"现场版的当前句", @"Duration":@269.4, @"ElapsedTime":@(nextStart - 0.3), @"QueueIndex":@1});
    [m advanceLyricsBridge];
    check(m.lyricsBridgeActive && [m.bridgeSource isEqual:@"net"], "one stray report cannot evict an admitted timeline on a poll");
    play(@{@"Title":@"晴天", @"Artist":@"同位置的其他文字", @"Duration":@269.4, @"ElapsedTime":@(nextStart - 0.2), @"QueueIndex":@1});
    check(m.lyricsBridgeActive, "different strings at one cue position do not count as independent conflicts");
    play(@{@"Title":@"晴天", @"Artist":@"现场版的第二句", @"Duration":@269.4, @"ElapsedTime":@(nextStart + 0.1), @"QueueIndex":@1});
    check(requests.count == 2 && !m.lyricsBridgeActive && [m.reportedLyric isEqual:@"现场版的第二句"] &&
          ![m.reportedLyricCue[@"networkTimed"] boolValue] && [m.reportedLyricCue[@"text"] isEqual:@"现场版的第二句"] &&
          [settingsTarget()[@"mode"] isEqual:@"本机联动 · 系统播放信息当前句"], "two distinct conflicts select the local version");
    check(logged(@"lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=network netDrop=localConflict"),
          "a real network withdrawal records its specific fixed reason");
    NSString *session = m.recording[@"playSession"];
    play(@{@"Title":@"晴天", @"Artist":@"周杰伦", @"Duration":@269.4, @"ElapsedTime":@0.5, @"QueueIndex":@2});
    check(![session isEqual:m.recording[@"playSession"]] && !m.lyricsBridgeActive && !m.netTimeline, "new session drops the old timeline");
    check(![snapshot() containsString:@"provider="], "a new session does not inherit a network provider");
    pump(0.5);
    check(requests.count == 4 && m.lyricsBridgeActive && !netFiles(), "replay matches again and writes no lyrics");

    // 3. 匹配不到：保持车载单句
    play(@{@"Title":@"查无此歌", @"Artist":@"某人", @"Duration":@200, @"ElapsedTime":@1, @"QueueIndex":@3});
    pump(0.6);
    check(logged(@"net lyrics app=com.tencent.QQMusic provider=qq result=miss lines=0 dt=- reason=no-match") &&
          logged(@"net lyrics app=com.tencent.QQMusic provider=netease result=miss lines=0 dt=- reason=no-match"), "miss logged for both providers");
    play(@{@"Title":@"查无此歌", @"Artist":@"第一句", @"Duration":@200, @"ElapsedTime":@3, @"QueueIndex":@3});
    pump(0.3);
    check(!m.lyricsBridgeActive && [m.reportedLyric isEqual:@"第一句"], "car single line keeps showing after a miss");
    NSUInteger before = requests.count;
    play(@{@"Title":@"查无此歌", @"Artist":@"第二句", @"Duration":@200, @"ElapsedTime":@5, @"QueueIndex":@3});
    pump(0.3);
    check(requests.count == before, "no repeated query for the same song and query");

    // 4. 换歌时丢弃过期回调
    holdReplies = YES;
    play(@{@"Title":@"十年", @"Artist":@"陈奕迅", @"Duration":@205.4, @"ElapsedTime":@10, @"QueueIndex":@6});
    pump(0.5);
    check(held.count == 1, "lookup for the first song is in flight");
    play(@{@"Title":@"另一首歌", @"Artist":@"别人", @"Duration":@190, @"ElapsedTime":@0, @"QueueIndex":@7});
    flush();
    pump(0.5);
    flush();
    pump(0.2);
    check(!netFiles() && !m.netTimeline &&
          !m.lyricsBridgeActive && !logged(@"net lyrics app=com.tencent.QQMusic provider=netease result=hit lines=14 dt=0.0"),
          "a late result for the previous song is discarded");

    // 5. 换播放器时丢弃过期回调；网易云先查网易云
    play(@{@"Title":@"十年", @"Artist":@"陈奕迅", @"Duration":@205.4, @"ElapsedTime":@16, @"QueueIndex":@8});
    pump(0.5);
    check(held.count == 1, "QQ-scope lookup in flight");
    bundle = @"com.netease.cloudmusic";
    [m applicationChanged];
    flush();   // 旧播放器那次查询的剩余请求在这里跑完
    NSUInteger mark = requests.count;
    pump(0.5);
    check(!m.netTimeline && !netFiles(),
          "result from the previous player is discarded");
    check(requests.count == mark + 1 && [requests[mark].URL.host isEqual:@"music.163.com"], "NetEase scope asks NetEase first");
    flush();
    pump(0.3);
    check(m.lyricsBridgeActive && [m.bridgeLyric isEqual:@"如果那两个字没有颤抖"] &&
          m.netTimeline && !netFiles() &&
          logged(@"net lyrics app=com.netease.cloudmusic provider=netease result=hit lines=14 dt=0.0"), "NetEase hit after the switch");
    holdReplies = NO;

    // 6. 歌名纠正：查询中途歌名变了，旧结果作废、按新歌名再查
    check([settingsTarget()[@"mode"] isEqual:@"联网时间轴（网易云音乐）"] &&
          [snapshot() containsString:@"lyricSource=net provider=netease"], "settings and report name the actual NetEase hit");
    holdReplies = YES;
    play(@{@"Title":@"十年", @"Artist":@"歌手乙", @"Duration":@300, @"ElapsedTime":@0, @"QueueIndex":@9});
    pump(0.5);
    check(held.count == 1 && [param([held[0][0] URL], @"s") isEqual:@"十年 歌手乙"], "lookup started with the inherited title");
    play(@{@"Title":@"新歌名", @"Artist":@"歌手乙", @"Duration":@300, @"ElapsedTime":@1, @"QueueIndex":@9});
    check([m.recording[@"title"] isEqual:@"新歌名"] && [m.recording[@"correctedTitle"] isEqual:@YES], "tracker corrected the title");
    mark = requests.count;
    flush();
    pump(0.3);
    BOOL requeried = NO;
    for (NSUInteger i = mark; i < requests.count; i++) requeried |= [param(requests[i].URL, @"s") isEqual:@"新歌名 歌手乙"];
    check(requeried && !m.netTimeline && !netFiles(),
          "stale title is dropped and the corrected title is queried");
    flush();
    holdReplies = NO;

    // 7. 开关关掉时停止使用联网结果。
    play(@{@"Title":@"十年", @"Artist":@"陈奕迅", @"Duration":@205.4, @"ElapsedTime":@16, @"QueueIndex":@10});
    pump(0.5);
    check(m.lyricsBridgeActive, "NetEase timeline returned for the current session");
    netEnabled = NO;
    check([m refreshLyricsBridge] && !m.lyricsBridgeActive, "turning the switch off drops the net timeline");
    [@{@"networkFallbackWhenMissing":@NO} writeToFile:prefsFile atomically:YES];
    NSDictionary *target = settingsTarget();
    check(target && ![target[@"mode"] hasPrefix:@"联网时间轴"], "settings mode follows the switch on disk");
    [NSFileManager.defaultManager removeItemAtPath:prefsFile error:nil];
    target = settingsTarget();
    check(target && ![target[@"mode"] hasPrefix:@"联网时间轴"], "without the key the settings page treats matching as off");
    mark = requests.count;
    play(@{@"Title":@"关着开关的歌", @"Artist":@"歌手", @"Duration":@180, @"ElapsedTime":@0, @"QueueIndex":@11});
    pump(0.6);
    check(requests.count == mark, "no network while the switch is off");
    netEnabled = YES;
    play(@{@"Title":@"十年", @"Artist":@"陈奕迅", @"Duration":@205.4, @"ElapsedTime":@16, @"QueueIndex":@12});
    pump(0.5);
    check(m.lyricsBridgeActive && [m.bridgeSource isEqual:@"net"], "switch back on obtains a new timeline");

    // 8. 手动文件引用优先于内存中的联网结果。
    NSURL *lrc = [NSURL fileURLWithPath:[store stringByAppendingPathComponent:@"pick.lrc"]];
    [@"[00:00]导入首句\n[00:15]导入当前\n[00:40]导入下句" writeToURL:lrc atomically:YES encoding:NSUTF8StringEncoding error:nil];
    check(![IKMusicCenter importLyricsAtURL:lrc target:settingsTarget()], "manual import");
    NSDictionary *binding = IKSnapshot(IKImportURLs(bundle, settingsTarget()).firstObject.path);
    check(binding[@"bookmark"] && !binding[@"lines"], "manual binding saves only a bookmark");
    [m refresh];
    check([m.bridgeLyric isEqual:@"导入当前"] && [m.bridgeSource isEqual:@"import"] &&
          [settingsTarget()[@"mode"] isEqual:@"已绑定本地时间轴"], "import beats the current network timeline");
    check(![snapshot() containsString:@"provider="], "a local score cannot advertise the in-memory network provider");
    [fm removeItemAtURL:lrc error:nil];
    m.loadedKey = nil;
    [m refresh];
    NSString *mode = settingsTarget()[@"mode"];
    check(m.importFailure.length && [mode containsString:@"原文件读不到"] && [m.bridgeSource isEqual:@"net"],
          "a missing bookmarked original is reported and the current live source remains available");
    check(![IKMusicCenter removeImport:settingsTarget()], "remove import");
    [m refresh];
    check([m.bridgeSource isEqual:@"net"] && [m.bridgeLyric isEqual:@"如果那两个字没有颤抖"], "the current network timeline returns after removing the import");

    // 9. 电台、零时长：不联网
    mark = requests.count;
    play(@{@"Title":@"电台节目", @"Artist":@"电台", @"Duration":@0, @"QueueIndex":@13});
    pump(0.6);
    check(requests.count == mark, "live programs are never queried");

    // Original player, system clock only. Exercise manual selection and a word-timed file at a seek boundary.
    netEnabled = NO;
    [@{@"networkFallbackWhenMissing":@NO} writeToFile:prefsFile atomically:YES];
    bundle = @"com.tencent.QQMusic";
    playing = NO;
    NSMutableDictionary *offline = [@{@"Title":@"本地逐字测试", @"Artist":@"测试歌手", @"Duration":@98,
                                       @"QueueIndex":@15, @"ElapsedTime":@2.25} mutableCopy];
    play(offline);
    mark = requests.count;
    NSURL *qrc = [NSURL fileURLWithPath:[store stringByAppendingPathComponent:@"word-clock.qrc"]];
    [@"[1000,3500]上(1000,1000)句(2000,2500)\n[8000,2000]下(8000,1000)句(9000,1000)"
        writeToURL:qrc atomically:YES encoding:NSUTF8StringEncoding error:nil];
    check(![IKMusicCenter importLyricsAtURL:qrc target:settingsTarget()], "bind a word-timed file without a player adapter");
    [m refresh];
    check([m.bridgeSource isEqual:@"import"] && [m.bridgeLyric isEqual:@"上句"] &&
          m.bridgeLyricWords.count == 2 && fabs(m.bridgeLyricElapsed - 1.25) < 0.001 &&
          [m.bridgeLyricWords[1][@"start"] doubleValue] == 1, "paused system clock selects the precise word interval");
    check([[m contextBeforeLyric:NO] isEqual:@[@"下句"]] && ![m contextBeforeLyric:YES].count,
          "first timed cue exposes the actual next line");
    offline[@"ElapsedTime"] = @8;
    play(offline);
    check([m.bridgeLyric isEqual:@"下句"] && m.bridgeLyricElapsed == 0 &&
          m.bridgeLyricWords.count == 2 && requests.count == mark, "a system seek changes lines at the exact boundary offline");

    check([[m contextBeforeLyric:YES] isEqual:@[@"上句"]] && ![m contextBeforeLyric:NO].count,
          "seek selects correct neighbors at the last cue");
    playing = YES;
    netEnabled = YES;
    mark = requests.count;
    play(@{@"Title":@"本机版", @"Artist":@"歌手", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@1});
    play(@{@"Title":@"本机版", @"Artist":@"第一句现场词", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@9});
    pump(0.5);
    check(requests.count == mark && [m.currentLyricSource isEqual:@"systemLine"], "device line before settle prevents all requests");
    play(@{@"Title":@"本机版", @"Artist":@"第二句现场词", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@10});
    check([[m contextBeforeLyric:YES] isEqual:@[@"第一句现场词"]] && ![m contextBeforeLyric:NO].count,
          "systemLine offers heard lyrics only");
    play(@{@"Title":@"本机版", @"Artist":@"第二句现场词", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@119});
    play(@{@"Title":@"本机版", @"Artist":@"拖动后的词", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@120});
    check(![m contextBeforeLyric:YES].count, "seek discards stale metadata history");
    play(@{@"Title":@"本机版", @"Artist":@"歌手", @"Duration":@206, @"QueueIndex":@16, @"ElapsedTime":@15});
    pump(0.5);
    check(requests.count == mark && !m.reportedLyric.length && !m.bridgeLyric.length, "local instrumental gap stays local");
    holdReplies = YES;
    play(@{@"Title":@"晴天", @"Artist":@"周杰伦", @"Duration":@269.4, @"QueueIndex":@17, @"ElapsedTime":@10});
    pump(0.5);
    check(held.count == 1, "optional lookup pending before local metadata arrives");
    play(@{@"Title":@"晴天", @"Artist":@"新的现场句", @"Duration":@269.4, @"QueueIndex":@17, @"ElapsedTime":@25});
    NSUInteger sentBeforeLocal = requests.count;
    flush(); pump(0.3);
    check(requests.count == sentBeforeLocal, "a late search reply sends no lyric or second-provider request");
    check(!m.netTimeline && !m.lyricsBridgeActive && [m.reportedLyric isEqual:@"新的现场句"], "late fallback cannot replace local lyrics");
    holdReplies = NO;

    // A local player with no lookahead can explicitly request the rest of the score.
    [IKPrefs shared].netUpcomingLyrics = YES;
    mark = requests.count;
    play(@{@"Title":@"晴天", @"Artist":@"周杰伦", @"Duration":@269.4, @"QueueIndex":@18, @"ElapsedTime":@1});
    play(@{@"Title":@"晴天", @"Artist":@"故事的 小黄花！", @"Duration":@269.4, @"QueueIndex":@18, @"ElapsedTime":@30.4});
    pump(0.7);
    NSArray *score = m.netTimeline[@"lines"];
    NSUInteger current = IKCurrentLyricIndex(score, 30.4);
    NSArray *following = [m contextBeforeLyric:NO];
    NSUInteger reloads = [messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline"]].count;
    for (NSUInteger i = 0; i < 12; i++) {
        play(@{@"Title":@"晴天", @"Artist":i % 2 ? @"故事的 小黄花！" : @"周杰伦", @"Duration":@269.4,
               @"QueueIndex":@18, @"ElapsedTime":@(30.42 + 0.02 * i)});
        check([m.bridgeLyric isEqual:@"故事的 小黄花！"] && m.lyricLineNumber == current + 1 &&
              [[m contextBeforeLyric:NO] isEqual:following], "a matched line, its spelling and neighbors survive every metadata handoff");
    }
    check([messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline"]].count == reloads,
          "alternating a local line and a missing report never reloads the score");
    check(requests.count == mark + 2 && current != NSNotFound && [m.bridgeSource isEqual:@"net"] &&
          [m.reportedLyricCue[@"text"] isEqual:@"故事的 小黄花！"] && [m.reportedLyricCue[@"networkTimed"] boolValue],
          "opt-in fetches a score while preserving local text and matching punctuation at the playhead");
    check([[m contextBeforeLyric:NO] isEqual:[[score subarrayWithRange:NSMakeRange(current + 1, 8)] valueForKey:@"text"]],
          "the matched score supplies the eight closest real future rows in order");
    play(@{@"Title":@"晴天", @"Artist":@"周杰伦", @"Duration":@269.4, @"QueueIndex":@18, @"ElapsedTime":@31});
    check([m.bridgeSource isEqual:@"net"] && [m.bridgeLyric isEqual:@"故事的 小黄花！"] &&
          requests.count == mark + 2, "when local text disappears a corroborated in-session score continues without another request");
    NSMutableDictionary *published = [@{@"schema":@"qqmusic_live_v1", @"available":@NO, @"state":@"waiting_for_document",
        @"capture_session":@"fixture", @"server_uptime_seconds":@(NSProcessInfo.processInfo.systemUptime),
        @"observed_song":@{@"title":@"晴天", @"artist":@"周杰伦"},
        @"observed_playback":@{@"position_ms":@31000, @"duration_ms":@269400, @"sample_age_ms":@0, @"rate":@1,
            @"playing":@YES, @"clock_source":@"published_metadata_estimate"},
        @"observed_lyric":@{@"text":score[current][@"text"], @"source":@"now_playing", @"reported_position_ms":@31000}} mutableCopy];
    [m receiveQQSnapshot:QLSReadSnapshot(json(published), nil)];
    check([m.bridgeSource isEqual:@"net"] && [m.bridgeLyric isEqual:m.qqPublishedLine] &&
          [m.reportedLyricCue[@"networkTimed"] boolValue], "the QQ spelling uses the same scored row");
    published[@"server_uptime_seconds"] = @(NSProcessInfo.processInfo.systemUptime - 5);
    m.qqSnapshot = published;
    [m advanceLyricsBridge];
    check([m.bridgeSource isEqual:@"net"] && [m.bridgeLyric isEqual:score[current][@"text"]],
          "the normal HUD tick resumes the verified score when a publication expires without a callback");
    double boundary = [score[current + 1][@"start"] doubleValue];
    void (^reportAt)(NSString *, double) = ^(NSString *text, double position) {
        play(@{@"Title":@"晴天", @"Artist":text, @"Duration":@269.4, @"QueueIndex":@18, @"ElapsedTime":@(position)});
    };
    reportAt(score[current + 1][@"text"], boundary - 0.25);
    check(m.lyricLineNumber == current + 1 && [[m contextBeforeLyric:NO].firstObject isEqual:score[current + 1][@"text"]],
          "an early report leaves the preceding cue and its lookahead on screen until the boundary");
    reportAt(score[current][@"text"], boundary + 0.25);
    check(m.lyricLineNumber == current + 2 && [m.bridgeLyric isEqual:score[current + 1][@"text"]],
          "a late report leaves the newly playing line and neighbors on the timeline");
    reportAt(score[current + 1][@"text"], boundary + 0.5);
    reportAt(score[current + 1][@"text"], 29.5);
    check(m.lyricLineNumber == current + 1 && [m.bridgeLyric isEqual:score[current][@"text"]] &&
          [messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline"]].count == reloads,
          "a backward seek selects the right scored row even before the old publication changes");
    reportAt(@"别的版本", boundary - 0.2);
    check([m.bridgeSource isEqual:@"net"] && ![m.bridgeLyric isEqual:@"别的版本"],
          "an isolated conflicting report never replaces the text at the playhead");
    reportAt(@"另一个版本的下一句", boundary + 0.1);
    check(![m contextBeforeLyric:NO].count, "a conflicting local version cannot borrow future lines");
    reportAt(@"周杰伦", boundary + 0.2);
    check(!m.lyricsBridgeActive, "conflicting local lyrics disqualify the network score during a subsequent gap");
    play(@{@"Title":@"晴天", @"Artist":@"故事的小黄花", @"Duration":@269.4, @"QueueIndex":@18, @"ElapsedTime":@30.5});
    netEnabled = NO;
    [m refreshLyricsBridge];
    check(![m contextBeforeLyric:NO].count, "disabling network matching stops network lookahead");
    [IKPrefs shared].netUpcomingLyrics = NO;
    netEnabled = YES;
    play(@{@"Title":@"新歌名", @"Artist":@"歌手", @"Duration":@190, @"QueueIndex":@19, @"ElapsedTime":@2});
    check(![m contextBeforeLyric:NO].count && !m.netTimeline, "a new recording cannot inherit previous upcoming lyrics");

    // 10. 导出诊断只带白名单里的联网记录
    NSString *log = @"11-28 20:00:00 net lyrics app=com.tencent.QQMusic provider=qq result=hit lines=24 dt=0.4\n"
                    @"11-28 20:00:01 net lyrics app=com.netease.cloudmusic provider=netease result=cached lines=14 dt=-\n"
                    @"11-28 20:00:02 net lyrics app=com.tencent.QQMusic provider=qq result=hit lines=24 dt=0.4 title=晴天\n"
                    @"11-28 20:00:04 net lyrics app=com.tencent.QQMusic provider=qq result=miss lines=0 dt=0.0 reason=no-lyrics\n"
                    @"11-28 20:00:05 net lyrics app=com.tencent.QQMusic provider=qq result=miss lines=0 dt=0.0 reason=privateField\n"
                    @"11-28 20:00:03 net lyrics app=com.tencent.QQMusic provider=kugou result=hit lines=1 dt=0.0\n";
    [log writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"20:00:00 net lyrics app=com.tencent.QQMusic provider=qq result=hit lines=24 dt=0.4"] &&
          [report containsString:@"dt=0.0 reason=no-lyrics"] && ![report containsString:@"privateField"] &&
          [report containsString:@"result=cached lines=14 dt=-"] && ![report containsString:@"晴天"] && ![report containsString:@"kugou"],
          "diagnostic export keeps only the fixed net lyrics format");
    NSUInteger netLines = 0;
    for (NSString *line in messages) {
        if (![line hasPrefix:@"net lyrics"]) continue;
        netLines++;
        check(![line containsString:@"晴天"] && ![line containsString:@"周杰伦"] && ![line containsString:@"十年"] &&
              ![line containsString:@"故事"] && ![line containsString:@"新歌名"], "HUD log never records titles, artists or lyrics");
    }
    check(netLines >= 6, "net lyrics events were logged");
    [NSFileManager.defaultManager removeItemAtPath:store error:nil];
    printf("HUD net timeline: %d checks passed\n", count);
    return 0;
} }
