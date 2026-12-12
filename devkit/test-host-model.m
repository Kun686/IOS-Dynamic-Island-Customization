// “从播放器内部读取整首歌词”和即时上报的宿主测试。由 test-player.m 的 main 调用
#import <MediaPlayer/MediaPlayer.h>
#import "IKLyricsTimeline.h"
#import "IKPlaybackDiagnostic.h"
#import "IKHostModel.h"

@interface IKPlayerLyrics : NSObject
@property(nonatomic, strong) NSURL *file;
@property(nonatomic, readonly, copy) NSDictionary *timelineSample, *recordingSample;
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic) NSUInteger infoCalls;
@property(nonatomic) BOOL infoHooked;
@property(nonatomic, copy) NSString *hostState;
@property(nonatomic, copy) NSDictionary *hostHooks;
@property(nonatomic, strong) NSMutableArray *trace;
- (void)consumeInfo:(NSDictionary *)info bundle:(NSString *)bundle observedAt:(double)observedAt;
- (void)hostPublished:(id)info;
- (void)start;
- (void)beginSession;
@end

// 模拟播放器里的歌词对象：一句（文本 + 毫秒起点）、一整首、以及拿到整首歌词的界面
@interface FixtureLyricSentence : NSObject
@property(nonatomic, copy) NSString *text;
@property(nonatomic, copy) NSString *translation;
@property(nonatomic) long long startTime;
@property(nonatomic) long long duration;
@end
@implementation FixtureLyricSentence
@end

@interface FixtureLyricInfo : NSObject
@property(nonatomic, copy) NSString *songName;
@property(nonatomic, copy) NSArray *sentences;
@end
@implementation FixtureLyricInfo
@end

@interface FixtureThrowing : NSObject
@property(nonatomic, readonly) NSArray *lyricLines;
@end
@implementation FixtureThrowing
- (NSArray *)lyricLines { [NSException raise:NSInternalInconsistencyException format:@"host getter failed"]; return nil; }
@end

// 播放器里解析歌词的类：整段文本进 parseLrcLyricContent:（会被包住），一句一句进 parseLrcSentence:（不包）
@interface FixtureQrcLyricParser : NSObject
- (void)parseQrcLyricContent:(NSString *)content;
@end
@implementation FixtureQrcLyricParser
- (void)parseQrcLyricContent:(NSString *)content {}
@end

@interface FixtureLrcLyricParser : NSObject
@property(nonatomic, copy) NSString *lastContent;
@property(nonatomic) int sentences;
- (void)parseLrcLyricContent:(NSString *)content;
- (void)parseLrcSentence:(NSString *)sentence;
@end
@implementation FixtureLrcLyricParser
- (void)parseLrcLyricContent:(NSString *)content { self.lastContent = content; }
- (void)parseLrcSentence:(NSString *)sentence { self.sentences++; }
@end

@interface FixtureLyricPanel : NSObject
@property(nonatomic, strong) id lyricInfo;
@property(nonatomic, strong) id lyricParser;
@property(nonatomic, strong) id lyricColor;
@property(nonatomic) int blockCalls;
- (void)loadLyricWithCompletion:(void (^)(void))done;
@end
@implementation FixtureLyricPanel
- (void)loadLyricWithCompletion:(void (^)(void))done { self.blockCalls++; if (done) done(); }
@end

@interface FixtureHostPlayer : IKPlayerLyrics
@end
@implementation FixtureHostPlayer
- (NSString *)hostImagePrefix { return NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent; }
- (NSString *)hostBundleID { return @IK_PLAYER_BUNDLE; }
@end

static int hostChecks;
static void expect(BOOL ok, const char *name) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", name); exit(1); }
    hostChecks++;
}

static FixtureLyricInfo *fixtureSong(void) {
    NSMutableArray *sentences = [NSMutableArray array];
    NSArray *texts = @[@"第一句", @"第二句", @"第三句", @"第四句", @"第五句", @"第六句"];
    for (NSUInteger i = 0; i < texts.count; i++) {
        FixtureLyricSentence *s = [FixtureLyricSentence new];
        s.text = texts[i];
        s.translation = @"translation";
        s.startTime = 1000 + (long long)i * 30000;
        s.duration = 4000;
        [sentences addObject:s];
    }
    FixtureLyricInfo *info = [FixtureLyricInfo new];
    info.songName = @"测试歌";
    info.sentences = sentences;
    return info;
}

static NSDictionary *row(id rows, NSUInteger i) { return [(NSArray *)rows objectAtIndex:i]; }
static NSDictionary *plist(NSURL *url) { return [NSDictionary dictionaryWithContentsOfURL:url]; }

int IKTestHostModel(NSURL *folder, NSString *bid) {
    // 1. 按形状认出整首歌词
    FixtureLyricInfo *song = fixtureSong();
    NSDictionary *candidate = IKHostLyricCandidate(song);
    expect([candidate[@"kind"] isEqual:@"rows"] && [candidate[@"payload"] count] == 6, "model object yields six rows");
    expect([candidate[@"type"] isEqual:@"FixtureLyricInfo.sentences"], "candidate names the class and property");
    expect([row(candidate[@"payload"],1)[@"text"] isEqual:@"第二句"] && [row(candidate[@"payload"],1)[@"start"] doubleValue] == 31000, "rows keep text, not translation, and raw start");
    NSArray *lines = IKResolveHostCandidate(candidate, 200);
    expect(lines.count == 6 && fabs([row(lines,1)[@"start"] doubleValue] - 31.0) < 0.001, "millisecond starts convert against the track duration");
    expect(IKResolveHostCandidate(candidate, 0).count == 6 && fabs([row(IKResolveHostCandidate(candidate, 0),0)[@"start"] doubleValue] - 1.0) < 0.001,
           "without a duration, values over two hours are milliseconds");
    expect(!IKResolveHostCandidate(candidate, 30), "a timeline longer than the track is rejected");
    expect(!IKResolveHostCandidate(candidate, 1200), "a timeline ending far before the track end is rejected");
    expect(IKTimelineContainsLyric(lines, @" 第三句 ") && !IKTimelineContainsLyric(lines, @"别的歌") && !IKTimelineContainsLyric(lines, @""),
           "car lyric confirmation compares folded text");

    NSMutableArray *dictionaries = [NSMutableArray array];
    for (int i = 0; i < 8; i++) [dictionaries addObject:@{@"time":@(10.5 + i * 20), @"lyric":[NSString stringWithFormat:@"line %d", i], @"index":@(i)}];
    NSDictionary *seconds = IKHostLyricCandidate(@{@"lyricLines":dictionaries, @"cover":@"x"});
    NSArray *secondLines = IKResolveHostCandidate(seconds, 200);
    expect([seconds[@"kind"] isEqual:@"rows"] && secondLines.count == 8 && fabs([row(secondLines,0)[@"start"] doubleValue] - 10.5) < 0.001,
           "dictionary rows in seconds stay in seconds");
    NSString *lrc = @"[00:01.00]第一句\n[00:31.00]第二句\n[01:01.00]第三句\n[01:31.00]第四句\n[02:01.00]第五句\n";
    NSDictionary *text = IKHostLyricCandidate(lrc);
    expect([text[@"kind"] isEqual:@"text"] && IKResolveHostCandidate(text, 200).count == 5, "timed text is accepted as is");
    expect([IKHostLyricCandidate([lrc dataUsingEncoding:NSUTF8StringEncoding])[@"kind"] isEqual:@"text"], "timed text as data");
    expect(!IKHostLyricCandidate(@"just a title") && !IKHostLyricCandidate(@42) && !IKHostLyricCandidate(@[@"a", @"b", @"c"]) &&
           !IKHostLyricCandidate([NSDate date]) && !IKHostLyricCandidate(nil), "unrelated values are ignored");
    expect(!IKHostLyricCandidate([FixtureThrowing new]), "a throwing host getter is contained");
    NSMutableArray *shuffled = [song.sentences mutableCopy];
    [shuffled sortUsingComparator:^NSComparisonResult(FixtureLyricSentence *a, FixtureLyricSentence *b) { return [@(b.startTime) compare:@(a.startTime)]; }];
    expect(!IKHostLyricCandidate(shuffled), "rows that run backwards are not a timeline");

    // 包哪些方法：只包接收整段歌词文本的入口
    for (NSString *yes in @[@"parseLrcLyricContent:", @"setLyricContent:", @"setLyric:", @"setQrc:", @"getLrcLyricOriginalFormatContent:"])
        expect(IKHostLyricSelector(yes), yes.UTF8String);
    for (NSString *no in @[@"setSentence:", @"updateSentence:", @"parseLrcSentence:", @"setLyricParser:", @"loadLyricWithLyricParser:",
                           @"setLyricGround:", @"setSentencesArray:", @"setLyricInfo:", @"setLyricColor:", @"parseLrcLyricContent:options:",
                           @"setLyricContentView:", @"setTransLyricContent:", @"lyricContent"])
        expect(!IKHostLyricSelector(no), no.UTF8String);

    // 2. 崩溃保护的判断
    NSDictionary *on = @{@"hostModel":@YES, @"epoch":@3};
    expect([IKHostModelDecision(nil, nil, @"0.6.8") isEqual:@"off"] && [IKHostModelDecision(@{@"hostModel":@NO}, nil, @"0.6.8") isEqual:@"off"], "off by default");
    expect([IKHostModelDecision(on, nil, @"0.6.8") isEqual:@"probe"], "first run probes");
    expect([IKHostModelDecision(on, @{@"state":@"probing", @"build":@"0.6.8", @"epoch":@3}, @"0.6.8") isEqual:@"disabled"], "an unfinished probe disables the feature");
    expect([IKHostModelDecision(on, @{@"state":@"disabled", @"build":@"0.6.8", @"epoch":@3}, @"0.6.8") isEqual:@"disabled"], "stays disabled");
    expect([IKHostModelDecision(on, @{@"state":@"armed", @"build":@"0.6.8", @"epoch":@3}, @"0.6.8") isEqual:@"probe"], "a survived probe runs again");
    expect([IKHostModelDecision(on, @{@"state":@"disabled", @"build":@"0.6.8", @"epoch":@2}, @"0.6.8") isEqual:@"probe"], "turning the switch on again retries");
    expect([IKHostModelDecision(on, @{@"state":@"disabled", @"build":@"0.6.7", @"epoch":@3}, @"0.6.8") isEqual:@"probe"], "a new plugin build retries");
    expect([IKHostModelDecision(on, @{@"state":@"armed", @"build":@"0.6.8", @"epoch":@3, @"kills":@2}, @"0.6.8") isEqual:@"disabled"] &&
           [IKHostModelDecision(on, @{@"state":@"armed", @"build":@"0.6.8", @"epoch":@3, @"kills":@1}, @"0.6.8") isEqual:@"probe"] &&
           [IKHostModelDecision(on, @{@"state":@"armed", @"build":@"0.6.8", @"epoch":@2, @"kills":@5}, @"0.6.8") isEqual:@"probe"],
           "two kills while hooked disable the feature until the switch is turned on again");

    // 3. 插件整体：开关 → 保护记录 → 包住方法 → 宿主把整首歌词交给界面 → 写出播放器时间轴
    NSURL *root = [folder URLByAppendingPathComponent:@"host-model" isDirectory:YES];
    [NSFileManager.defaultManager removeItemAtURL:root error:nil];
    NSURL *directory = [root URLByAppendingPathComponent:@"Library/IslandKit" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *guardFile = [directory URLByAppendingPathComponent:@"host-model.plist"];
    FixtureHostPlayer *player = [FixtureHostPlayer new];
    player.file = [directory URLByAppendingPathComponent:@"lyrics.plist"];
    player.queue = dispatch_queue_create("fixture.host", DISPATCH_QUEUE_SERIAL);
    NSDictionary *info = @{MPMediaItemPropertyTitle:@"测试歌", MPMediaItemPropertyArtist:@"歌手", MPMediaItemPropertyPlaybackDuration:@200,
                           MPNowPlayingInfoPropertyElapsedPlaybackTime:@2, MPNowPlayingInfoPropertyPlaybackRate:@1,
                           MPNowPlayingInfoPropertyExternalContentIdentifier:@"fixture-song"};
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([player.hostState isEqual:@"off"] && !player.hostHooks && !plist(guardFile), "without the option nothing in the host is touched");
    FixtureLyricPanel *panel = [FixtureLyricPanel new];
    panel.lyricInfo = song;
    FixtureLrcLyricParser *parser = [FixtureLrcLyricParser new];
    NSString *wholeLyric = @"[00:01.00]第一句\n[00:31.00]第二句\n[01:01.00]第三句\n[01:31.00]第四句\n[02:01.00]第五句\n[02:31.00]第六句\n";
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect(![player.timelineSample[@"source"] isEqual:@"hostModel"], "no host timeline while off");

    [@{@"hostModel":@YES, @"epoch":@1} writeToURL:[directory URLByAppendingPathComponent:IKPlayerOptionsName] atomically:YES];
    [player setValue:@0 forKey:@"optionsCheckedAt"];
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([player.hostState isEqual:@"probing"] && [plist(guardFile)[@"state"] isEqual:@"probing"], "guard is written before hooks are installed");
    NSArray *names = player.hostHooks[@"names"];
    expect([names containsObject:@"FixtureLrcLyricParser.parseLrcLyricContent:"], "the whole-lyric entry point is wrapped");
    expect(![names containsObject:@"FixtureLrcLyricParser.parseLrcSentence:"] && ![names containsObject:@"FixtureLyricPanel.setLyricInfo:"] &&
           ![names containsObject:@"FixtureLyricPanel.setLyricParser:"] && ![names containsObject:@"FixtureLyricPanel.setLyricColor:"] &&
           ![names containsObject:@"FixtureLyricPanel.loadLyricWithCompletion:"],
           "per-line methods, object setters, appearance setters and block parameters are left alone");
    panel.lyricInfo = nil;
    panel.lyricInfo = song;
    panel.lyricParser = parser;
    __block int ran = 0;
    [panel loadLyricWithCompletion:^{ ran++; }];
    [parser parseLrcSentence:@"[00:01.00]第一句，一句一句送进来的"];
    [parser parseLrcLyricContent:@"太短"];
    dispatch_sync(player.queue, ^{});
    expect([[player valueForKey:@"hostOffers"] integerValue] == 0, "short text and unwrapped methods are not offered");
    [parser parseLrcLyricContent:wholeLyric];
    expect(panel.lyricInfo == song && ran == 1 && panel.blockCalls == 1 && parser.sentences == 1 && [parser.lastContent isEqual:wholeLyric],
           "wrapped and unwrapped host methods still do their job");
    dispatch_sync(player.queue, ^{});
    expect([[player valueForKey:@"hostOffers"] integerValue] == 1, "the whole lyric text is handed to the plugin queue once");
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    NSDictionary *snapshot = player.timelineSample;
    expect([snapshot[@"source"] isEqual:@"hostModel"] && [snapshot[@"lines"] count] == 6, "the host timeline is published for the current track");
    expect([snapshot[@"sourceKey"] isEqual:@"FixtureLrcLyricParser.parseLrcLyricContent"] && fabs([row(snapshot[@"lines"],2)[@"start"] doubleValue] - 61.0) < 0.001,
           "published timeline names the host method it came from");
    expect(!row(snapshot[@"lines"],0)[@"words"], "an LRC timeline has no character times");
    // 同一首歌再来一份 QRC（带每个字的时间）：要它，不要 LRC；之后 LRC 再更新一次也不换回去
    NSMutableString *qrcText = [NSMutableString string];
    for (int i = 0; i < 6; i++) {
        long at = 1000 + i * 30000;
        [qrcText appendFormat:@"[%ld,3000]第(%ld,1000)%@(%ld,1000)句(%ld,1000)\n", at, at, @[@"一",@"二",@"三",@"四",@"五",@"六"][i], at + 1000, at + 2000];
    }
    [[FixtureQrcLyricParser new] parseQrcLyricContent:qrcText];
    dispatch_sync(player.queue, ^{});
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    snapshot = player.timelineSample;
    expect([snapshot[@"sourceKey"] isEqual:@"FixtureQrcLyricParser.parseQrcLyricContent"] && [row(snapshot[@"lines"],0)[@"words"] count] == 3 &&
           [snapshot[@"lines"] count] == 6, "a karaoke timeline for the same track is preferred over the plain one");
    [parser parseLrcLyricContent:[NSMutableString stringWithString:wholeLyric]];
    dispatch_sync(player.queue, ^{});
    dispatch_sync(player.queue, ^{ [player consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([player.timelineSample[@"sourceKey"] isEqual:@"FixtureQrcLyricParser.parseQrcLyricContent"], "a newer plain timeline does not replace the karaoke one");

    // 另一首歌（时长对不上）不会沿用这份歌词
    NSMutableDictionary *other = [info mutableCopy];
    other[MPMediaItemPropertyTitle] = @"另一首";
    other[MPNowPlayingInfoPropertyExternalContentIdentifier] = @"fixture-other";
    other[MPMediaItemPropertyTitle] = @"时长相同的另一首歌";
    dispatch_sync(player.queue, ^{ [player consumeInfo:other bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect(![player.timelineSample[@"source"] isEqual:@"hostModel"], "an equal-duration track with no car line cannot inherit the previous QRC");
    NSString *nextLyric = [wholeLyric stringByReplacingOccurrencesOfString:@"第" withString:@"新歌第"];
    [parser parseLrcLyricContent:nextLyric];
    dispatch_sync(player.queue, ^{ [player consumeInfo:other bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([player.timelineSample[@"source"] isEqual:@"hostModel"] && [row(player.timelineSample[@"lines"],0)[@"text"] isEqual:@"新歌第一句"] &&
           !row(player.timelineSample[@"lines"],0)[@"words"], "the current song's LRC wins over the previous song's QRC");
    NSString *earlyLyric = [wholeLyric stringByReplacingOccurrencesOfString:@"第" withString:@"预载第"];
    [parser parseLrcLyricContent:earlyLyric];
    NSMutableDictionary *preloaded = [other mutableCopy];
    preloaded[MPNowPlayingInfoPropertyExternalContentIdentifier] = @"fixture-preloaded";
    preloaded[MPMediaItemPropertyTitle] = @"提前加载的歌";
    dispatch_sync(player.queue, ^{ [player consumeInfo:preloaded bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect(![player.timelineSample[@"source"] isEqual:@"hostModel"], "a prefetch waits for evidence from the new track");
    preloaded[MPMediaItemPropertyArtist] = @"预载第一句";
    preloaded[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @2.5;
    dispatch_sync(player.queue, ^{ [player consumeInfo:preloaded bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([player.timelineSample[@"source"] isEqual:@"hostModel"] && [row(player.timelineSample[@"lines"],0)[@"text"] isEqual:@"预载第一句"],
           "a prefetch verified against the car line and position is still usable");

    // 即时上报的轨迹：只有编号
    dispatch_sync(player.queue, ^{});
    NSMutableDictionary *line = [info mutableCopy];
    line[MPMediaItemPropertyArtist] = @"第一句";
    [player hostPublished:line];
    line[MPMediaItemPropertyTitle] = @"第二句";
    [player hostPublished:line];
    [player hostPublished:line];
    dispatch_sync(player.queue, ^{});
    expect(player.infoCalls == 3 && player.trace.count >= 2, "every published update is consumed, unchanged ones are not traced twice");
    NSArray *last = [player.trace.lastObject objectForKey:@"f"], *before = [player.trace[player.trace.count - 2] objectForKey:@"f"];
    expect([last[1] isEqual:before[1]] && ![last[0] isEqual:before[0]] && [last[2] isEqual:@0], "trace labels follow the text without storing it");
    [player setValue:@0 forKey:@"nativeWrittenAt"];
    [player setValue:@YES forKey:@"nativeDirty"];
    dispatch_sync(player.queue, ^{ [player consumeInfo:line bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    NSDictionary *native = plist([directory URLByAppendingPathComponent:IKNativeSyncName]);
    NSString *summary = IKNativeSyncSummary(native, bid);
    expect([summary containsString:@"内部歌词=刚装好，观察中"] && [summary containsString:@"FixtureLrcLyricParser.parseLrcLyricContent:"], "summary reports state and wrapped methods");
    expect([summary containsString:@"显示字段变化"] && ![summary containsString:@"第一句"] && ![summary containsString:@"测试歌"], "summary has the trace but no lyric or title text");
    expect(!IKNativeSyncSummary(native, @"com.example.other") && !IKNativeSyncSummary(@{@"schema":@2}, bid), "foreign or malformed packets are rejected");
    expect(!IKNativeSyncBrief(native, bid, NSDate.date.timeIntervalSince1970), "brief status needs the info hook");

    // 4. 上次探测没有正常结束：下次启动自动停用；用户重新打开开关（新的 epoch）才再试
    FixtureHostPlayer *next = [FixtureHostPlayer new];
    next.file = player.file;
    next.queue = dispatch_queue_create("fixture.host.next", DISPATCH_QUEUE_SERIAL);
    dispatch_sync(next.queue, ^{ [next consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([next.hostState isEqual:@"disabled"] && !next.hostHooks && [plist(guardFile)[@"state"] isEqual:@"disabled"], "an unfinished probe disables the next launch");
    [@{@"hostModel":@YES, @"epoch":@2} writeToURL:[directory URLByAppendingPathComponent:IKPlayerOptionsName] atomically:YES];
    [next setValue:@0 forKey:@"optionsCheckedAt"];
    dispatch_sync(next.queue, ^{ [next consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([next.hostState isEqual:@"probing"] && [plist(guardFile)[@"epoch"] isEqual:@2], "a new epoch retries");
    [NSNotificationCenter.defaultCenter postNotificationName:@"UIApplicationWillResignActiveNotification" object:nil];
    dispatch_sync(next.queue, ^{});
    expect([next.hostState isEqual:@"armed"] && [plist(guardFile)[@"state"] isEqual:@"armed"], "leaving the foreground normally ends the observation");

    // 5. 公开接口上的钩子：播放器一调用 setNowPlayingInfo: 插件就收到
    FixtureHostPlayer *hooked = [FixtureHostPlayer new];
    hooked.file = [[root URLByAppendingPathComponent:@"hooked/Library/IslandKit" isDirectory:YES] URLByAppendingPathComponent:@"lyrics.plist"];
    [hooked beginSession];
    [hooked start];
    expect(hooked.infoHooked, "setNowPlayingInfo: is wrapped");
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = info;
    dispatch_sync(hooked.queue, ^{});
    expect(hooked.infoCalls == 1, "the published dictionary arrives without polling");
    NSDictionary *recorded = hooked.recordingSample;
    expect([recorded[@"title"] isEqual:@"测试歌"], "the hooked update reaches the recording snapshot");
    NSDictionary *hookedNative = plist([hooked.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:IKNativeSyncName]);
    NSString *brief = IKNativeSyncBrief(hookedNative, bid, NSDate.date.timeIntervalSince1970);
    expect([brief containsString:@"已接入即时上报"] && [brief containsString:@"未开启"], "brief status for the settings page");
    MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo = nil;
    dispatch_sync(hooked.queue, ^{});
    NSURL *stoppedRun = [hooked.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"session.plist"];
    expect([plist(stoppedRun)[@"rate"] isEqual:@0] && !IKSessionEndedWhilePlaying(plist(stoppedRun)),
           "a nil now-playing snapshot records stopped playback before an OS reclaim");

    // 6. 运行记录：装着钩子时连续两次在播放中被结束 → 自动停用；暂停后被系统回收不算。测试里插件版本是 "dev"
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *killRoot = [root URLByAppendingPathComponent:@"kills/Library/IslandKit" isDirectory:YES];
    [fm createDirectoryAtURL:killRoot withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *sessionFile = [killRoot URLByAppendingPathComponent:@"session.plist"];
    NSURL *killGuard = [killRoot URLByAppendingPathComponent:@"host-model.plist"];
    [@{@"state":@"armed", @"build":@"dev", @"epoch":@7, @"kills":@0} writeToURL:killGuard atomically:YES];
    double wallNow = NSDate.date.timeIntervalSince1970;
    NSDictionary *killed = @{@"pid":@1, @"started":@(wallNow - 600), @"wall":@(wallNow - 60), @"lived":@540, @"state":@"background",
                             @"rate":@1, @"mb":@400, @"hooks":@YES, @"clean":@NO};
    NSMutableDictionary *paused = [killed mutableCopy], *quit = [killed mutableCopy], *unhooked = [killed mutableCopy];
    paused[@"rate"] = @0; quit[@"clean"] = @YES; unhooked[@"hooks"] = @NO;
    expect(IKSessionEndedWhilePlaying(killed) && !IKSessionEndedWhilePlaying(paused) && !IKSessionEndedWhilePlaying(quit) &&
           !IKSessionEndedWhilePlaying(nil), "only a run that vanished while playing counts as killed");
    NSURL *killFile = [killRoot URLByAppendingPathComponent:@"lyrics.plist"];
    [killed writeToURL:sessionFile atomically:YES];
    FixtureHostPlayer *k1 = [FixtureHostPlayer new];
    k1.file = killFile;
    [k1 beginSession];
    expect([plist(killGuard)[@"kills"] isEqual:@1] && [plist(sessionFile)[@"pid"] isEqual:@(getpid())], "a killed hooked run is counted and a new run recorded");
    [unhooked writeToURL:sessionFile atomically:YES];
    FixtureHostPlayer *k1b = [FixtureHostPlayer new];
    k1b.file = killFile;
    [k1b beginSession];
    expect([plist(killGuard)[@"kills"] isEqual:@0], "a kill without hooks resets the count: the hooks were not involved");
    [killed writeToURL:sessionFile atomically:YES];
    FixtureHostPlayer *k2a = [FixtureHostPlayer new];
    k2a.file = killFile;
    [k2a beginSession];
    [killed writeToURL:sessionFile atomically:YES];
    FixtureHostPlayer *k2 = [FixtureHostPlayer new];
    k2.file = killFile;
    [k2 beginSession];
    expect([plist(killGuard)[@"kills"] isEqual:@2], "two killed hooked runs in a row");
    k2.queue = dispatch_queue_create("fixture.kills", DISPATCH_QUEUE_SERIAL);
    [k2 setValue:@YES forKey:@"infoHooked"];
    [@{@"hostModel":@YES, @"epoch":@7} writeToURL:[killRoot URLByAppendingPathComponent:IKPlayerOptionsName] atomically:YES];
    dispatch_sync(k2.queue, ^{ [k2 consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([k2.hostState isEqual:@"disabled-kills"] && !k2.hostHooks, "the feature stays off after two kills");
    NSDictionary *killNative = plist([killRoot URLByAppendingPathComponent:IKNativeSyncName]);
    NSString *killSummary = IKNativeSyncSummary(killNative, bid);
    expect([killSummary containsString:@"内部歌词=已自动停用（装着钩子时连续两次在播放中被结束）"] &&
           [killSummary containsString:@"最后在后台、播放中，内存 400 MB，内部歌词钩子=开，结束=没收到退出通知，最后还在播放"] &&
           [killSummary containsString:@"内部歌词钩子=关"] && [killSummary containsString:@"播放器此刻内存"], "the report lists earlier runs and how they ended");
    expect([IKNativeSyncBrief(killNative, bid, wallNow) containsString:@"上一次播放器是在播放中被结束的"], "the settings page mentions the kill");
    [paused writeToURL:sessionFile atomically:YES];
    FixtureHostPlayer *k3 = [FixtureHostPlayer new];
    k3.file = killFile;
    [k3 beginSession];
    expect([plist(killGuard)[@"kills"] isEqual:@0] && [[NSArray arrayWithContentsOfURL:[killRoot URLByAppendingPathComponent:@"sessions.plist"]] count] == 5,
           "a run reclaimed after pausing resets the count; five runs are kept");
    [@{@"hostModel":@YES, @"epoch":@8} writeToURL:[killRoot URLByAppendingPathComponent:IKPlayerOptionsName] atomically:YES];
    k3.queue = dispatch_queue_create("fixture.kills.retry", DISPATCH_QUEUE_SERIAL);
    dispatch_sync(k3.queue, ^{ [k3 consumeInfo:info bundle:bid observedAt:NSProcessInfo.processInfo.systemUptime]; });
    expect([k3.hostState isEqual:@"probing"] && [plist(killGuard)[@"kills"] isEqual:@0], "turning the switch on again retries with a clean count");

    // 7. 车载歌词在哪个字段
    NSDictionary *(^car)(NSString *, NSString *) = ^(NSString *title, NSString *artist) {
        return IKReportedTrack(@"car-song", nil, title, artist, @200, NO);
    };
    IKRecordingTracker *label = [IKRecordingTracker new];
    [label observe:car(@"晴天", @"周杰伦") album:@"叶惠美" queueIndex:@0 position:@1 bundle:bid];
    [label observe:car(@"故事的小黄花", @"晴天 - 周杰伦") album:@"叶惠美" queueIndex:@0 position:@5 bundle:bid];
    expect(label.lyricField == 1 && [label.carLyric isEqual:@"故事的小黄花"], "a track label in the other field is not taken for the lyric");
    [label observe:car(@"从出生那年就飘着", @"晴天 - 周杰伦") album:@"叶惠美" queueIndex:@0 position:@9 bundle:bid];
    expect(label.lyricField == 1 && [label.carLyric isEqual:@"从出生那年就飘着"], "the lyric field stays on the title");

    IKRecordingTracker *stagger = [IKRecordingTracker new];
    [stagger observe:car(@"歌名", @"歌手") album:@"专辑" queueIndex:@0 position:@1 bundle:bid];
    [stagger observe:car(@"第一句", @"前奏") album:@"专辑" queueIndex:@0 position:@5 bundle:bid];
    expect(stagger.lyricField == 2, "an ambiguous first update keeps the artist field");
    [stagger observe:car(@"第二句", @"第一句") album:@"专辑" queueIndex:@0 position:@9 bundle:bid];
    expect(stagger.lyricField == 1 && [stagger.carLyric isEqual:@"第二句"], "when one field repeats the other's previous line, the leading field wins");
    [stagger observe:car(@"第三句", @"第二句") album:@"专辑" queueIndex:@0 position:@13 bundle:bid];
    expect(stagger.lyricField == 1 && [stagger.carLyric isEqual:@"第三句"], "the leading field stays selected");
    expect([IKLyricFold(@" Ｈｅｌｌｏ，世界！ ") isEqual:@"hello世界"] && [IKLyricFold(nil) isEqual:@""], "folding drops width, case, spaces and punctuation");
    return hostChecks;
}
