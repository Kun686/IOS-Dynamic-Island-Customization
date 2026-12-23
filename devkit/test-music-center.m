// Exercise the real HUD and settings entry points against fixture media events and local directories.
#import "IKPrefs.h"
#import "MediaRemote.h"
#import "IKMusicCenter.h"
#import "IKLocalAvatar.h"
#import <ImageIO/ImageIO.h>
#include <sys/stat.h>
#if TARGET_OS_MACCATALYST
#import "IKController.h"
#import "IKIslandView.h"
#import "IKNotificationSource.h"
@interface IKController (LyricReplay)
- (void)refreshLyricText;
@end
// The Catalyst CLI has no window server. Enable the shipping visible-row transition path.
@interface IKReplayIsland : IKIslandView
@end
@implementation IKReplayIsland
- (BOOL)isTextContentVisible { return YES; }
@end
// The playback-only fixture supplies no notification feed.
@implementation IKNotificationSource
+ (instancetype)shared { return nil; }
- (void)start {}
@end
#endif

static NSString *store, *bundle;
static NSDictionary *metadata;
static BOOL playing, delayBundle, fixtureNetEnabled;
static void (^bundleReply)(NSString *);
static NSMutableArray<NSString *> *messages;

#if !TARGET_OS_MACCATALYST
@implementation UIImage
+ (instancetype)imageWithData:(NSData *)data { return data.length ? [self new] : nil; }
@end
#endif
@implementation IKPrefs
@synthesize lyricShift = _lyricShift;
@synthesize showPastLyrics = _showPastLyrics;
+ (instancetype)shared {
    static IKPrefs *prefs;
    if (!prefs) { prefs = [IKPrefs new]; prefs.showPastLyrics = YES; }
    return prefs;
}
- (BOOL)netLyrics { return fixtureNetEnabled; }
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

// Only the platform callbacks, container locator, image decode and log sink are replaced.
#define NSClassFromString(name) FixtureApp.class
#undef IKDataDir
#define IKDataDir store
static NSString *prefsFile;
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
void MRMediaRemoteGetNowPlayingApplicationDisplayID(dispatch_queue_t q, void (^reply)(NSString *)) {
    if (delayBundle) bundleReply = reply;
    else reply(bundle);
}

static int count;
static void check(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr,"FAIL %s\n",message); exit(1); }
    count++;
}

static NSDictionary *settingsTarget(void) {
    __block NSDictionary *result;
    __block BOOL finished = NO;
    [IKMusicCenter requestImportTarget:^(NSDictionary *target) { result = target; finished = YES; }];
    double deadline = NSProcessInfo.processInfo.systemUptime + 2.5;
    while (!finished && NSProcessInfo.processInfo.systemUptime < deadline) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    return result;
}

#import "qqmusic-link-fixture.h"

@interface QQFileClient : QLSClient
@property(nonatomic) NSUInteger requests;
@property(nonatomic, copy) void (^reply)(NSData *, NSError *);
- (void)complete:(NSData *)data;
@end
@implementation QQFileClient
- (void)fetchCurrentLyrics:(void (^)(NSData *, NSError *))completion {
    self.requests++;
    self.reply = completion;
}
- (void)complete:(NSData *)data {
    void (^finish)(NSData *, NSError *) = self.reply;
    self.reply = nil;
    check(finish != nil, "character request is pending");
    finish(data, nil);
}
- (void)stop {
    void (^finish)(NSData *, NSError *) = self.reply;
    self.reply = nil;
    if (finish) finish(nil, QLSError(@"stopped"));
}
@end

// Drive the MediaRemote callback and both QQ endpoints in their normal order.
// The system can seek before the plugin has observed the new playhead.
static void testQQSystemCorrections(IKMusicCenter *center, void (^render)(void)) {
    [center clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    playing = YES;
    [IKPrefs shared].lyricShift = 0;
    void (^systemPosition)(double, NSString *) = ^(double seconds, NSString *line) {
        metadata = @{@"Title":line ?: @"手机联动测试", @"Artist":line ? @"手机联动测试 — 自编测试" : @"自编测试", @"Duration":@30,
                     @"ElapsedTime":@(seconds), @"PlaybackRate":@(playing ? 1 : 0)};
        [center refresh];
    };
    NSDictionary *(^sample)(double, double) = ^NSDictionary *(double seconds, double ageMs) {
        double transit = ageMs > 0 ? 0.2 : 0;
        NSMutableDictionary *raw = QQFixture(NSProcessInfo.processInfo.systemUptime - transit, seconds * 1000, playing ? 1 : 0);
        NSMutableDictionary *clock = [raw[@"playback"] mutableCopy];
        clock[@"sample_age_ms"] = @(ageMs);
        raw[@"playback"] = clock;
        return QLSReadSnapshot([NSJSONSerialization dataWithJSONObject:raw options:0 error:nil], nil);
    };
    systemPosition(1.5, nil);
    QQFileClient *client = [QQFileClient new];
    center.qqClient = client;
    [center receiveQQSnapshot:sample(1.5, 0)];
    [client complete:QQCharacterFixture()];
    [center receiveQQSnapshot:sample(1.5, 0)];
    NSArray *score = center.bridgeLines;
    NSString *session = center.recording[@"playSession"];
    check(score.count == 5 && center.bridgeLyricWords.count == 3, "begin correction replay with a confirmed QQ word score");
    if (render) render();
    NSUInteger start = messages.count, missing = 0, wrongCue = 0, replaced = 0, wrongClock = 0;
    NSArray *positions = @[@2.25, @3.0, @13.25, @1.25, @18.75, @7.25];
    double previous = 1.5;
    for (NSUInteger i = 0; i < 24; i++) {
        double seconds = [positions[i % positions.count] doubleValue];
        NSUInteger index = IKCurrentLyricIndex(score, seconds);
        playing = i != 23;
        // The plugin's clock-skew tolerance is 2 ms. Its last observation must
        // actually precede this correction even on a very fast host.
        [NSThread sleepForTimeInterval:0.008];
        systemPosition(seconds, score[index][@"text"]);
        [center advanceLyricsBridge];
        BOOL retained = [center.bridgeSource isEqual:@"qqLocal"] && center.bridgeLines == score;
        if (render) render();
        // Both replies still advertise an active binding. The second kind's
        // 3.9-second-old sample crosses its clock deadline during transit.
        [center receiveQQSnapshot:sample(previous, i % 2 ? 3900 : 400)];
        [center advanceLyricsBridge];
        if (render) render();
        if (!retained || ![center.bridgeSource isEqual:@"qqLocal"]) missing++;
        if (center.bridgeLines != score) replaced++;
        if (center.lyricLineNumber != index + 1 || ![center.bridgeLyric isEqual:score[index][@"text"]] ||
            [center contextBeforeLyric:YES].count != index || [center contextBeforeLyric:NO].count != score.count - index - 1 ||
            center.bridgeLyricWords.count != [score[index][@"words"] count]) wrongCue++;
        if ([center qqPresentation] || center.lyricReading.source != IKPlaybackClockSystem ||
            fabs(center.lyricSelectionPosition - seconds) > 0.10 || center.playbackSpeed != (playing ? 1 : 0)) wrongClock++;
        [center receiveQQSnapshot:sample(seconds, 0)];
        if (render) render();
        check(center.lyricReading.source == IKPlaybackClockItem && [session isEqual:center.recording[@"playSession"]],
              "a fresh QQ observation takes over the clock in the same recording");
        previous = seconds;
    }
    NSArray *events = [messages subarrayWithRange:NSMakeRange(start, messages.count - start)];
    NSUInteger reloads = [[events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline app="]] count];
    NSUInteger off = [[events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF CONTAINS %@", @"reload=qqOff"]] count];
    NSUInteger on = [[events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF ENDSWITH %@", @"reload=qqOn"]] count];
    printf("QQ system corrections: 24, missing=%lu replaced=%lu wrongCue=%lu wrongClock=%lu reloads=%lu qqOff=%lu qqOn=%lu requests=%lu\n",
           (unsigned long)missing, (unsigned long)replaced, (unsigned long)wrongCue, (unsigned long)wrongClock,
           (unsigned long)reloads, (unsigned long)off, (unsigned long)on, (unsigned long)client.requests);
    check(!missing && !replaced && !wrongCue && !wrongClock && !reloads && client.requests == 1,
          "same-score system corrections and backward seeks preserve rows, word timings and the actual playhead");
    // In #781 the same score disappeared for up to 21 seconds, even though
    // the system kept the recording and playhead. A new clock is optional in a waiting reply.
    NSDictionary *waiting = @{@"schema":@"qqmusic_live_v1", @"available":@NO, @"capture_session":@"fixture-session",
        @"state":@"waiting_for_song_identity", @"observed_song":@{@"title":@"手机联动测试", @"artist":@"自编测试"},
        @"diagnostics":@{@"observed_metadata":@{@"title":@"手机联动测试", @"artist":@"自编测试", @"duration_seconds":@30}}};
    NSData *wire = [NSJSONSerialization dataWithJSONObject:waiting options:0 error:nil];
    NSDictionary *noClock = QLSReadSnapshot(wire, nil);
    NSDictionary *timeout = @{@"available":@NO, @"state":@"connection_error", @"transport_error":@{}};
    start = messages.count;
    playing = YES;
    systemPosition(1.5, nil);
    [center receiveQQSnapshot:noClock];
    for (NSNumber *elapsed in @[@0, @6, @12, @21]) {
        // Move the observation back in monotonic time; no callbacks during the outage.
        double now = NSProcessInfo.processInfo.systemUptime;
        [center.clock updatePosition:@1.5 stamp:nil playing:YES rate:1 sameTrack:NO wall:NSDate.date uptime:now - elapsed.doubleValue];
        [center advanceLyricsBridge];
        NSUInteger index = IKCurrentLyricIndex(score, 1.5 + elapsed.doubleValue);
        check([center.bridgeLyric isEqual:score[index][@"text"]] && center.bridgeLines == score &&
              center.lyricReading.source == IKPlaybackClockSystem && center.playbackSpeed == 1,
              "ordinary playback keeps crossing real cue boundaries through 21 seconds without another QQ clock");
        if (render) render();
    }
    playing = NO;
    systemPosition(22.5, nil); // Pause at the projected position before sending a distinct seek.
    NSDictionary *unidentified = @{@"state":@"waiting_for_document", @"available":@NO, @"capture_session":@"fixture-session"};
    for (NSDictionary *response in @[noClock, timeout, unidentified]) {
        [center receiveQQSnapshot:response];
        for (NSNumber *seek in @[@1.5, @22.5, @1.25]) {
            double pos = seek.doubleValue;
            NSUInteger index = IKCurrentLyricIndex(score, pos);
            systemPosition(pos, nil);
            check([center.bridgeSource isEqual:@"qqLocal"] && center.bridgeLines == score &&
                  [center.bridgeLyric isEqual:score[index][@"text"]] && center.bridgeLyricWords.count == [score[index][@"words"] count] &&
                  center.lyricReading.source == IKPlaybackClockSystem && fabs(center.lyricSelectionPosition - pos) < 0.05,
                  "a clockless wait or timeout preserves the confirmed score across a 21-second advance, pause and rewind");
            if (render) render();
        }
    }
    [center receiveQQSnapshot:sample(1.25, 0)];
    events = [messages subarrayWithRange:NSMakeRange(start, messages.count - start)];
    reloads = [[events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline app="]] count];
    check(!reloads && client.requests == 1 && center.lyricReading.source == IKPlaybackClockItem,
          "recovery hands back the clock without reloading the score or requesting the same file");
    printf("Clockless QQ wait and timeout: 21 seconds playing + 9 paused playheads, reloads=%lu, file requests=%lu\n",
           (unsigned long)reloads, (unsigned long)client.requests);
    [center receiveQQSnapshot:sample(previous, 400)];
    center.systemHasPosition = NO;
    [center refreshLyricsBridge];
    check(![center.bridgeSource isEqual:@"qqLocal"] && ![center qqPresentation], "a superseded QQ sample requires a real system playhead");
    center.systemHasPosition = YES;
    [center refreshLyricsBridge];
    check([center.bridgeSource isEqual:@"qqLocal"], "restoring the independent clock recovers the confirmed score");
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"preview", @"capture_session":@"fixture-session"}];
    check(![center.bridgeSource isEqual:@"qqLocal"], "a QQ preview cannot inherit the correction fallback");
    metadata = @{@"Title":@"另一首", @"Artist":@"另一位歌手", @"Duration":@80, @"ElapsedTime":@1};
    [center refresh];
    [center receiveQQSnapshot:sample(previous, 400)];
    check(![center.bridgeSource isEqual:@"qqLocal"] && !center.qqConfirmedTimeline &&
          ![session isEqual:center.recording[@"playSession"]], "a new recording and session cannot inherit the old document");
}

#if TARGET_OS_MACCATALYST
static void testNetworkHandoffLayout(IKMusicCenter *center, IKController *controller, IKIslandView *island) {
    [center clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    playing = YES;
    void (^publish)(NSString *, double) = ^(NSString *line, double position) {
        metadata = @{@"Title":line ?: @"回放", @"Artist":line ? @"回放 — 歌手" : @"歌手",
                     @"Duration":@216, @"ElapsedTime":@(position), @"PlaybackRate":@(playing ? 1 : 0)};
        [center refresh];
    };
    publish(nil, 87.329);
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < 29; i++) {
        NSMutableDictionary *cue = [@{@"start":@(i == 28 ? 210 : 7*i), @"text":[NSString stringWithFormat:@"合成歌词%lu", (unsigned long)i]} mutableCopy];
        if (i == 8) cue[@"end"] = @58; // Five seconds before the next cue at 63.
        [rows addObject:cue];
    }
    IKNetLyricsResult *net = [IKNetLyricsResult new];
    net.status = @"hit";
    net.lines = IKNormalizeLyricLines(rows, NO, 216);
    fixtureNetEnabled = YES;
    [center finishNetLookup:net token:center.netToken identity:@[bundle.lowercaseString, @"回放", @"歌手", @216]];
    NSArray *loaded = center.bridgeLines;
    check(loaded.count == 29, "load the synthetic 29-line score through the normal network completion");
    island.frame = CGRectMake(35, 9.8, 360, 142.7);
    island.coversCutout = YES;
    island.cutoutBand = 48 - 9.8;
    UIView *row = [island valueForKey:@"row2"];
    CGFloat startY = 0;
    for (NSUInteger i = 0; i < 12; i++) {
        publish(i % 2 ? nil : @"合成 歌词12！", 87.329 + 0.03 * i);
        [controller refreshLyricText];
        [island layoutIfNeeded];
        NSDictionary *geometry = [island playbackGeometryForLyricRow:2];
        CGFloat y = CGRectGetMidY([row convertRect:row.bounds toView:island.superview]);
        if (!i) startY = y;
        check(center.bridgeLines == loaded && center.lyricLineNumber == 13 && [island showsLyricText] &&
              [[row valueForKey:@"text"] isEqual:@"合成 歌词12！"] && fabs(y - startY) < 0.01 &&
              [geometry[@"visibleBefore"] unsignedIntegerValue] && [geometry[@"visibleAfter"] unsignedIntegerValue],
              "alternating QQ publications retain the loaded score, active ink and both neighbors at the reported geometry");
    }
    printf("Network HUD: 29 lines, 12 handoffs, reloads=0, missingRows=0, activeY=%.2f pt\n", startY);
    // #801: two publications can be seconds apart or arrive out of order after a seek.
    NSUInteger firstEvent = messages.count, missing = 0, wrong = 0, seeks = 0;
    NSUInteger previous = center.lyricLineNumber;
    for (NSArray *event in @[@[@128.902, @"合成歌词17"], @[@129.2, @"播放器临时文案"], @[@129.3, @"播放器 临时文案！"],
                             @[@129.4, @""], @[@130, @"合成歌词18"], @[@131, @"合成歌词19"], @[@133.1, @"合成歌词19"],
                             @[@44, @"合成歌词19"], @[@44.1, @"合成歌词5"], @[@44.2, @"合成歌词6"],
                             @[@128.902, @""], @[@128.902, @"合成歌词18"]]) {
        double position = [event[0] doubleValue];
        playing = position != 128.902;
        publish([event[1] length] ? event[1] : nil, position);
        [center advanceLyricsBridge];
        [controller refreshLyricText];
        [island layoutIfNeeded];
        NSDictionary *geometry = [island playbackGeometryForLyricRow:2];
        if (![island showsLyricText] || ![geometry[@"visibleBefore"] boolValue] || ![geometry[@"visibleAfter"] boolValue]) missing++;
        NSUInteger index = IKCurrentLyricIndex(loaded, position);
        if (index == NSNotFound || center.lyricLineNumber != index + 1 ||
            ![IKLyricFold([row valueForKey:@"text"]) isEqual:IKLyricFold(loaded[index][@"text"])]) wrong++;
        NSInteger step = (NSInteger)center.lyricLineNumber - (NSInteger)previous;
        if (previous && center.lyricLineNumber && labs(step) > 1) {
            CABasicAnimation *move = (id)[row.superview.layer animationForKey:@"ik.lyricMove"];
            check([move.fromValue doubleValue] * step > 0, "the production HUD animates the seek reported by the system clock in the correct direction");
            seeks++;
        }
        previous = center.lyricLineNumber;
    }
    NSArray *events = [messages subarrayWithRange:NSMakeRange(firstEvent, messages.count - firstEvent)];
    NSUInteger reloads = [events filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", @"lyrics timeline app="]].count;
    printf("Network seek replay: reloads=%lu missingRows=%lu wrongCue=%lu finalLine=%lu directionalSeeks=%lu\n",
           (unsigned long)reloads, (unsigned long)missing, (unsigned long)wrong, (unsigned long)center.lyricLineNumber, (unsigned long)seeks);
    check(!reloads && !missing && !wrong && seeks == 3 && center.bridgeLines == loaded && center.lyricLineNumber == 19,
          "late, early, transient, missing and paused reports keep the scored lyrics at the actual seek position");
    for (NSString *report in @[@"", @"一条临时文案", @"", @"合成歌词9"]) {
        publish(report.length ? report : nil, 60);
        [controller refreshLyricText];
        check(center.bridgeLines == loaded && !center.lyricLineNumber && !center.reportedLyricCue &&
              [[row valueForKey:@"text"] isEqual:@"合成歌词9"], "an unconfirmed report cannot flash over the next lyric during a scored rest");
    }
    fixtureNetEnabled = NO;
    [center clearPlayerScope];
}

static void testQQSeekLayout(IKMusicCenter *center) {
    UIView *host = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 932)];
    IKIslandView *island = [[IKReplayIsland alloc] initWithFrame:CGRectMake(35, 76, 360, 184.5)];
    [host addSubview:island];
    island.state = IKStateLyric;
    island.lyricLines = 2;
    island.coversCutout = NO;
    island.cutoutWidth = 125.3;
    IKController *controller = [IKController new];
    [controller setValue:island forKey:@"island"];
    UIView *heading = [island valueForKey:@"row1"], *active = [island valueForKey:@"row2"];
    __block CGFloat headingY = NAN, activeY = NAN;
    __block NSUInteger frames = 0;
    testQQSystemCorrections(center, ^{
        [controller refreshLyricText];
        [island layoutIfNeeded];
        CGFloat title = CGRectGetMidY([heading convertRect:heading.bounds toView:host]);
        CGFloat cue = CGRectGetMidY([active convertRect:active.bounds toView:host]);
        if (!frames++) { headingY = title; activeY = cue; }
        NSDictionary *geometry = [island playbackGeometryForLyricRow:2];
        check([geometry[@"visibleBefore"] boolValue] == (center.lyricLineNumber > 1) && [geometry[@"visibleAfter"] boolValue] &&
              [[active valueForKey:@"text"] isEqual:center.bridgeLyric] &&
              [geometry[@"wordCount"] unsignedIntegerValue] == center.bridgeLyricWords.count,
              "the production controller displays the actual selected cue, timings and neighbors");
        check(fabs(title - headingY) < 0.01 && fabs(cue - activeY) < 0.01,
              "QQ clock handoffs through the production HUD preserve both screen-space row positions");
    });
    printf("QQ seek HUD: %lu layouts, headingY=%.2f activeY=%.2f pt, drift below 0.01 pt\n",
           (unsigned long)frames, headingY, activeY);
    CGRect lyricBand = [active.superview.superview convertRect:active.superview.superview.bounds toView:host];
    check(fabs(CGRectGetMidY(lyricBand) - activeY) < 0.01,
          "the playing cue sits at the midpoint of the lyric viewport in the reported 360 x 184.5 capsule");

    // A score with an 11-second instrumental. Feed it through the player entry point
    // and inspect the real UIKit row, including the transition out of its preview.
    [center clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    NSArray *verse = @[@"春天", @"海风", @"星光", @"明月", @"晚霞", @"晨雾", @"远山", @"潮声", @"渔火", @"白帆", @"蓝天", @"归途"];
    NSMutableArray *qrc = [NSMutableArray array];
    for (NSUInteger i = 0; i < verse.count; i++) {
        NSString *text = verse[i];
        NSUInteger ms = i ? 15000 + (i - 1) * 3000 : 2000;
        [qrc addObject:[NSString stringWithFormat:@"[%lu,2000]%@(%lu,1000)%@(%lu,1000)",
            (unsigned long)ms, [text substringToIndex:1], (unsigned long)ms, [text substringFromIndex:1], (unsigned long)(ms + 1000)]];
    }
    NSArray *lines = IKParseTimedLyrics([qrc componentsJoinedByString:@"\n"], 60);
    NSString *path = IKPlayerLyricsPath(bundle);
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    check([@{@"bundleID":bundle, @"title":@"间奏测试", @"artist":@"歌手", @"duration":@60, @"lines":lines, @"source":@"hostModel"}
           writeToFile:path atomically:YES], "deliver the complete instrumental-gap fixture");
    island.lyricEffect = 1;
    island.liquidGlass = YES;
    island.lyricBaseColor = [UIColor colorWithRed:0.3 green:0.8 blue:0.2 alpha:0.6];
    NSDictionary *(^display)(double, BOOL) = ^NSDictionary *(double seconds, BOOL running) {
        playing = running;
        metadata = @{@"Title":@"间奏测试", @"Artist":@"歌手", @"Duration":@60, @"ElapsedTime":@(seconds), @"PlaybackRate":@(running)};
        [center refresh];
        [controller refreshLyricText];
        [island layoutIfNeeded];
        return [island playbackGeometryForLyricRow:2];
    };
    check([display(0.5, YES)[@"lyricTiming"] isEqual:@"upcoming"] && [[active valueForKey:@"text"] isEqual:verse[0]],
          "the introduction displays the real first cue");
    display(3, YES);
    NSArray *future = [verse subarrayWithRange:NSMakeRange(2, 8)];
    for (NSNumber *position in @[@4.1, @10, @14.99]) {
        NSDictionary *geometry = display(position.doubleValue, position.doubleValue < 10);
        UILabel *base = [active valueForKey:@"baseLabel"], *top = [active valueForKey:@"topLabel"];
        check([geometry[@"lyricTiming"] isEqual:@"upcoming"] && ![geometry[@"fillEnabled"] boolValue] &&
              [base.text isEqual:verse[1]] && CGColorGetAlpha(base.textColor.CGColor) == 1 &&
              top.hidden && ![[active valueForKey:@"fillMask"] animationForKey:@"ik.fill"],
              "a playing or paused long gap shows opaque unsung text without a moving word mask");
        check([[island valueForKey:@"lyricsAfter"] isEqual:future] && [geometry[@"contextRows"] unsignedIntegerValue] >= 2,
              "the preview consumes one upcoming cue and lists only its successors underneath");
    }
    CGFloat previewY = CGRectGetMidY([active convertRect:active.bounds toView:host]);
    NSDictionary *onset = display(15, NO);
    CALayer *band = active.superview.superview.layer;
    CATransition *ink = (id)[band animationForKey:@"transition"];
    check([ink isKindOfClass:CATransition.class] && [ink.type isEqual:kCATransitionFade] && fabs(ink.duration-0.24)<0.0001,
          "the preview ink and neighbors fade on the same fixed row");
    CALayer *mask = [active valueForKey:@"fillMask"];
    check([onset[@"lyricTiming"] isEqual:@"word"] && [onset[@"wordCount"] intValue] == 2 && [onset[@"fillEnabled"] boolValue] &&
          mask && mask.transform.m11 < 0.02 && [[island valueForKey:@"lyricsAfter"] isEqual:future] &&
          fabs(CGRectGetMidY([active convertRect:active.bounds toView:host]) - previewY) < 0.01,
          "at vocal onset the same preview row starts filling from zero without a second row shift");
    display(16, NO);
    CGFloat glyphWidth = [@"海" sizeWithAttributes:@{NSFontAttributeName:[active valueForKey:@"font"]}].width;
    CGFloat filledWidth = mask.bounds.size.width * mask.transform.m11;
    printf("Word boundary at 16s: %.2f pt of ink, first glyph %.2f pt\n", filledWidth, glyphWidth);
    check(fabs(filledWidth - glyphWidth) < 0.2, "at the word boundary the mask ends at the first glyph's advance");
    check([display(8, NO)[@"lyricTiming"] isEqual:@"upcoming"] && [[active valueForKey:@"text"] isEqual:verse[1]],
          "rewinding into the gap reinstates its next unsung cue");
    island.lyricEffect = 0;
    display(15, NO);
    check(![band animationForKey:@"transition"] && ![active.layer animationForKey:@"transition"],
          "no motion skips the preview ink fade");
    island.lyricEffect = 1;
    NSDictionary *last = display(45, NO);
    check([last[@"visibleAfter"] integerValue] == 0 && [last[@"visibleBefore"] integerValue] > 0 &&
          [[active valueForKey:@"text"] isEqual:verse.lastObject], "the final sung line has only genuine predecessors");
    [IKPrefs shared].showPastLyrics = NO;
    NSDictionary *futureOnly = display(16, NO);
    check([futureOnly[@"visibleBefore"] integerValue] == 0 && [futureOnly[@"visibleAfter"] integerValue] > 0 &&
          fabs(CGRectGetMidY([active convertRect:active.bounds toView:host]) - previewY) < 0.01,
          "hiding played lyrics keeps the same center and subsequent cues");
    [IKPrefs shared].showPastLyrics = YES;
    display(52, NO);
    check([[active valueForKey:@"text"] isEqual:@"歌手"] && [[heading valueForKey:@"text"] isEqual:@"间奏测试"],
          "after the last cue track identity returns");
    puts("Forward lyrics HUD: intro, 11-second gap, pause, exact word onset, rewind and outro passed");
    testNetworkHandoffLayout(center, controller, island);
}
#endif

#import "netease-link-fixture.h"

// The next track can be a replay whose identity is already known to the plugin.
// Both observations of it carry the same binding, even across the system notification.
static void testNeteaseSnapshotFirst(IKMusicCenter *center) {
    BOOL allMatched = YES;
    for (NSNumber *seconds in @[@45, @30, @30.5]) {
        [center clearPlayerScope];
        metadata = @{@"Title":@"前一首的歌词", @"Artist":@"歌手甲/前一首", @"Duration":seconds,
                     @"ElapsedTime":@1.5, @"QueueIndex":@1, @"PlaybackRate":@1};
        [center refresh];
        QQFileClient *client = [QQFileClient new];
        center.qqClient = client;
        NSMutableDictionary *old = NEPacket(@"active");
        old[@"binding_id"] = @"previous-track";
        old[@"song"] = @{@"title":@"前一首", @"artist":@"歌手甲"};
        old[@"duration_ms"] = old[@"playback"][@"duration_ms"] = @([seconds doubleValue]*1000);
        [center receiveQQSnapshot:NLSReadSnapshot(NEJSON(old),nil)];
        check([center.title isEqual:@"前一首"] && [center.bridgeSource isEqual:@"neteaseLocal"], "previous composite track linked");
        NSString *originalSession = center.recording[@"playSession"];
        [center receiveQQSnapshot:NESnapshot(@"active")];
        check([center.title isEqual:@"前一首"] && [center.recording[@"playSession"] isEqual:originalSession],
              "the next snapshot cannot replace the old composite before its system update");
        metadata = @{@"Title":@"🌠星光", @"Artist":@"合唱甲/合唱乙/星图测试", @"Duration":@30,
                     @"ElapsedTime":@1.5, @"QueueIndex":@2, @"PlaybackRate":@1};
        [center refresh];
        check([center.previousNeteaseBinding isEqual:@"previous-track"], "retire the accepted credit's binding only");
        [center receiveQQSnapshot:NESnapshot(@"active")];
        BOOL matched = [center.bridgeSource isEqual:@"neteaseLocal"] && [center.title isEqual:@"星图测试"] &&
            [center.artist isEqual:@"合唱甲/合唱乙"] && [settingsTarget()[@"title"] isEqual:@"星图测试"];
        printf("NetEase snapshot first %.1fs -> 30s: linked=%d, titleRestored=%d, artistRestored=%d\n",
               seconds.doubleValue, [center.bridgeSource isEqual:@"neteaseLocal"], [center.title isEqual:@"星图测试"],
               [center.artist isEqual:@"合唱甲/合唱乙"]);
        allMatched &= matched;
        if (matched) {
            [client complete:NECharacters()];
            check(!center.bridgeLyricWords, "replay still needs character confirmation");
            [center receiveQQSnapshot:NESnapshot(@"active")];
            check(center.bridgeLyricWords.count == 2, "replay confirmed on the same binding");
        }
    }
    check(allMatched, "early NetEase snapshot must not block a replay with a fixed binding");
    [center clearPlayerScope];
}

static void testNeteaseLink(IKMusicCenter *center) {
    [center clearPlayerScope];
    bundle = @"com.netease.cloudmusic";
    playing = YES;
    [IKPrefs shared].lyricShift = 0;
    testNeteaseSnapshotFirst(center);
    void (^system)(NSString *,NSString *,int) = ^(NSString *title,NSString *artist,int index) {
        metadata = @{@"Title":title,@"Artist":artist,@"Duration":@30,@"ElapsedTime":@1.5,@"QueueIndex":@(index),@"PlaybackRate":@1};
        [center refresh];
    };
    system(@"星图测试",@"合唱甲/合唱乙",1);
    NSString *session = center.recording[@"playSession"];
    QQFileClient *client = [QQFileClient new];
    center.qqClient = client;
    NSString *legacy = IKAdjacentFile(IKPlayerLyricsPath(bundle),IKNativeSyncName);
    [NSFileManager.defaultManager createDirectoryAtPath:legacy.stringByDeletingLastPathComponent
                           withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *native = @{@"bundleID":bundle, @"schema":@1, @"build":@"0.7.3", @"infoHook":@YES,
                             @"host":@{@"state":@"armed"}, @"wall":@(NSDate.date.timeIntervalSince1970)};
    check([native writeToFile:legacy atomically:YES], "fixture for the old NetEase adapter");
    [center receiveQQSnapshot:@{@"state":@"connection_error", @"transport_error":@{}}];
    NSString *status = [IKMusicCenter playerPluginStatus].lastObject;
    check([status containsString:@"旧版联动插件 0.7.3"] && [status containsString:@"NE-YcLDD"], "old adapter visible without the HTTP plugin");
    [center receiveQQSnapshot:NESnapshot(@"active")];
    check(![[IKMusicCenter playerPluginStatus].lastObject containsString:@"旧版联动"], "working local plugin takes precedence");
    [NSFileManager.defaultManager removeItemAtPath:legacy error:nil];
    check([center.recording[@"playSession"] isEqual:session] && center.bridgeLines.count == 5 &&
          [center.bridgeSource isEqual:@"neteaseLocal"] && [center.bridgeLyric isEqual:@"🌠星光"] && !center.bridgeLyricWords &&
          center.lyricReading.source == IKPlaybackClockMetadata, "NetEase original rows with both credits and late metadata, no session reset");
    check([settingsTarget()[@"mode"] isEqual:@"网易云音乐本机逐句时间轴"], "sentence-only HUD source");
    [client complete:NECharacters()];
    check(!center.bridgeLyricWords && center.qqPendingTimeline, "word file needs a new snapshot");
    [center receiveQQSnapshot:NESnapshot(@"active")];
    check(center.bridgeLyricWords.count == 2 && !center.bridgeLines[3][@"words"] && client.requests == 1, "confirmed file and line fallback");
    system(@"🌠星光",@"合唱甲 / 合唱乙 / 星图测试",1);
    check([center.title isEqual:@"星图测试"] && [center.artist isEqual:@"合唱甲/合唱乙"] &&
          [center.recording[@"playSession"] isEqual:session], "lyric in title and original credit");
    check([settingsTarget()[@"mode"] isEqual:@"网易云音乐本机逐字时间轴"] &&
          [[IKMusicCenter playerPluginStatus].lastObject containsString:@"逐字时间轴"], "composite metadata pairs on settings side");
    check(![center lyricTextFromReport:@"合唱甲 / 合唱乙 / 星图测试"] &&
          [[center lyricTextFromReport:@"星图测试"] isEqual:@"星图测试"], "filter credits only");
    [center publishHUDPlaybackSnapshot];
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"网易云本机联动"] && [report containsString:@"wordLines=1"] &&
          ![report containsString:@"星图测试"] && ![report containsString:@"合唱甲"] && ![report containsString:@"星光"], "private diagnostic categories");
    for (NSDictionary *s in @[@{@"state":@"connection_error",@"transport_error":@{}},NESnapshot(@"waiting_for_document"),NESnapshot(@"static")]) {
        [center receiveQQSnapshot:s];
        check([center.bridgeSource isEqual:@"neteaseLocal"] && center.bridgeLyricWords.count == 2 &&
              [center playbackReading].source == IKPlaybackClockSystem && client.requests == 1, "same score: offline, waiting or static");
    }
    for (NSString *state in @[@"waiting_for_track",@"recording_paused"]) {
        [center receiveQQSnapshot:NESnapshot(state)];
        check(!center.bridgeLyricWords && ![center.bridgeSource isEqual:@"neteaseLocal"], "no score while disabled or unidentified");
        [center receiveQQSnapshot:NESnapshot(@"active")];
    }
    NSMutableDictionary *waiting = NEPacket(@"waiting_for_document");
    waiting[@"observed_song"][@"title"] = @"另一首";
    [center receiveQQSnapshot:NLSReadSnapshot(NEJSON(waiting),nil)];
    check(![center.bridgeSource isEqual:@"neteaseLocal"], "waiting for another song releases the previous score");
    system(@"星图测试",@"合唱甲/合唱乙",1);
    for (NSString *field in @[@"title",@"artist",@"duration_ms"]) {
        NSMutableDictionary *s = NEPacket(@"active");
        if ([field isEqual:@"duration_ms"]) { s[field] = @45000; s[@"playback"][field] = @45000; }
        else s[@"song"][field] = @"不符";
        [center receiveQQSnapshot:NLSReadSnapshot(NEJSON(s),nil)];
        check(![center.bridgeSource isEqual:@"neteaseLocal"], "different song, singer or duration");
    }
    [center clearPlayerScope];
    system(@"🌠星光",@"合唱甲/合唱乙/星图测试",1);
    center.qqClient = client;
    NSString *provisional = center.recording[@"playSession"];
    [center receiveQQSnapshot:NESnapshot(@"static")];
    check(![provisional isEqual:center.recording[@"playSession"]] && [center.title isEqual:@"星图测试"] &&
          [center.bridgeSource isEqual:@"neteaseLocal"] && [settingsTarget()[@"title"] isEqual:@"星图测试"],
          "mid-song startup repairs the baseline once, including settings and static-only clocks");
    session = center.recording[@"playSession"];
    [client complete:NECharacters()];
    check(!center.bridgeLyricWords, "static word file also waits for verification");
    [center receiveQQSnapshot:NESnapshot(@"static")];
    check(center.bridgeLyricWords.count == 2 && [session isEqual:center.recording[@"playSession"]], "same static binding confirmed");
    system(@"多歌手新曲",@"合唱甲/合唱乙/星图测试",2);
    check([center.title isEqual:@"多歌手新曲"] && [center.artist isEqual:@"合唱甲/合唱乙/星图测试"] && !center.bridgeLyricWords &&
          ![center.bridgeSource isEqual:@"neteaseLocal"], "song change retracts old score and preserves ordinary artist list");
    [center receiveQQSnapshot:NESnapshot(@"active")];
    check(![center.bridgeSource isEqual:@"neteaseLocal"] && [center.title isEqual:@"多歌手新曲"], "late previous song cannot return");
    [center clearPlayerScope];
    system(@"星图测试",@"合唱甲/合唱乙",1);
    center.qqClient = client;
    [center receiveQQSnapshot:NESnapshot(@"active")];
    [client complete:NECharacters()];
    NSMutableDictionary *rebound = NEPacket(@"active");
    rebound[@"binding_id"] = @"new-binding";
    [center receiveQQSnapshot:NLSReadSnapshot(NEJSON(rebound),nil)];
    check(!center.bridgeLyricWords && !center.qqPendingTimeline, "binding changed while unconfirmed");
    NSMutableDictionary *instrumental = NEPacket(@"static");
    instrumental[@"lyrics"][0][@"document"] = @{@"kind":@"instrumental",@"document_id":@"ne-doc",
        @"lines":@[],@"line_count":@0,@"timed_lines":@0};
    [center receiveQQSnapshot:NLSReadSnapshot(NEJSON(instrumental),nil)];
    check(![center.bridgeSource isEqual:@"neteaseLocal"] && [[center qqLinkStatus][@"state"] isEqual:@"instrumental"] &&
          !center.qqConfirmedTimeline, "instrumental revokes prior lyrics for the same song");
    [center clearPlayerScope];
    check(!center.linkCredit && !center.lastInfo && !center.qqClient && IKLinkPlayerFor(@"other") == IKLinkNone &&
          IKLinkPlayerFor(@"com.tencent.QQMusic") == IKLinkQQ && IKLinkPlayerFor(bundle) == IKLinkNetease, "isolated player scope");
    puts("NetEase HUD: binding, system fallback, metadata, mid-song startup, identity, switch, settings and diagnostics passed");
}

static void testQQLink(IKMusicCenter *center) {
    [center clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    playing = YES;
    metadata = @{@"Title":@"手机联动测试", @"Artist":@"自编测试", @"Duration":@30,
                 @"ElapsedTime":@1.5, @"PlaybackRate":@1, @"ExternalContentIdentifier":@"qq-link-test"};
    [center refresh];
    [IKPrefs shared].lyricShift = 0;
    QQFileClient *client = [QQFileClient new];
    center.qqClient = client;
    __block NSString *binding = @"fixture-binding";
    __block NSString *documentID = @"fixture-original";
    NSDictionary *(^read)(double, double) = ^NSDictionary *(double position, double rate) {
        NSMutableDictionary *raw = QQFixture(NSProcessInfo.processInfo.systemUptime, position, rate);
        raw[@"binding_id"] = binding;
        NSMutableDictionary *document = [raw[@"lyrics"][0][@"document"] mutableCopy];
        document[@"document_id"] = raw[@"primary_document_id"] = documentID;
        raw[@"lyrics"] = @[@{@"role":@"original", @"document":document}];
        NSData *json = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
        return QLSReadSnapshot(json, nil);
    };
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"waiting_for_song_identity"}];
    NSString *waiting = [IKMusicCenter playerPluginStatus].firstObject;
    check([waiting containsString:@"已连接"] && [waiting containsString:@"等待"] && ![waiting containsString:@"启动记录"],
          "connected QQ plugin waiting for a song must not report a missing launch record");
    NSDictionary *packet = read(1500, 1);
    check(packet != nil, "reference QQ atomic snapshot passes wire validation");
    [center receiveQQSnapshot:packet];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.bridgeLyricWords == nil,
          "snapshot without word_spans fills by sentence while the file is pending");
    check([settingsTarget()[@"mode"] isEqual:@"QQ 音乐本机逐句时间轴"], "settings do not claim words before they arrive");
    check(client.requests == 1, "binding requests the separate character endpoint");
    [client complete:QQCharacterFixture()];
    check(center.bridgeLyricWords == nil, "file response alone cannot publish without post-request snapshot");
    [center receiveQQSnapshot:read(1500, 1)];
    check([settingsTarget()[@"mode"] isEqual:@"QQ 音乐本机逐字时间轴"], "settings report actual word intervals");
    __block NSUInteger updates = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:IKMusicDidChangeNotification object:center queue:nil
        usingBlock:^(__unused NSNotification *note) { updates++; }];
    for (NSUInteger i = 0; i < 10; i++) [center receiveQQSnapshot:read(1500, 1)];
    check(client.requests == 1 && updates == 0, "unchanged snapshots neither refetch files nor refresh the whole HUD");
    NSDictionary *lastGood = center.qqSnapshot;
    [center receiveQQSnapshot:@{@"available":@NO,@"state":@"connection_error",@"transport_error":@{}}];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.qqSnapshot == lastGood && updates == 0,
          "one failed poll retains the original clock and timeline without a refresh");
    check([[IKMusicCenter playerPluginStatus].firstObject containsString:@"重连"],
          "a missed poll shortly after a real reply shows reconnecting while its clock remains usable");
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    check([center.bridgeSource isEqual:@"qqLocal"] && [center.bridgeLyric isEqual:@"手机本机第一句"] &&
          center.bridgeLyricWords.count == 3, "QQ source timings reach the normal HUD entry point");
    check([center.bridgeLyricWords[2][@"length"] isEqual:@2] &&
          fabs([center.bridgeLyricWords[2][@"end"] doubleValue] - 2.4) < 0.0001,
          "shared word interval is preserved without invented individual times");
    check(fabs(center.bridgeLyricElapsed - 1.5) < 0.1 && center.playbackSpeed == 1, "snapshot clock selects and fills the same line");
    [center receiveQQSnapshot:read(7000, 0)];
    check([center.bridgeLyric isEqual:@"第二句随进度出现"] && center.playbackSpeed == 0 &&
          fabs(center.bridgeLyricElapsed - 1) < 0.0001, "seek into the next line and pause");
    check(center.bridgeLyricWords == nil, "null timing row falls back to sentence fill");
    [center refreshLyricTiming];
    check(fabs(center.bridgeLyricElapsed - 1) < 0.0001, "paused position stays frozen");
    NSMutableDictionary *doubleSpeed = [read(1500, 2) mutableCopy];
    doubleSpeed[@"server_uptime_seconds"] = @(NSProcessInfo.processInfo.systemUptime - 0.2);
    center.systemDiscontinuity = 0;
    [center receiveQQSnapshot:doubleSpeed];
    check(center.playbackSpeed == 2 && center.bridgeLyricElapsed > 1.89 && center.bridgeLyricElapsed < 2.1,
          "double speed uses monotonic transit time");
    NSMutableDictionary *stale = [packet mutableCopy];
    stale[@"server_uptime_seconds"] = @(NSProcessInfo.processInfo.systemUptime - 5);
    center.qqSnapshot = stale;
    center.qqLastResponseAt = NSProcessInfo.processInfo.systemUptime - 5;
    [center receiveQQSnapshot:@{@"available":@NO,@"state":@"connection_error",@"transport_error":@{}}];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.bridgeLyricWords.count == 3 &&
          center.lyricReading.source == IKPlaybackClockSystem && ![center qqPresentation],
          "after a timeout the original plugin clock expires but the system playhead still selects the confirmed words");
    check([[IKMusicCenter playerPluginStatus].firstObject containsString:@"未连接"],
          "expired connection state is distinct from waiting for song identity");
    NSDictionary *originalMetadata = metadata;
    metadata = @{@"Title":@"手机本机第一句", @"Artist":@"手机联动测试 — 自编测试", @"Duration":@30,
                 @"ElapsedTime":@1.5, @"PlaybackRate":@1, @"ExternalContentIdentifier":@"qq-link-test"};
    [center refresh];
    check(center.bridgeLyricWords.count == 3 && [center playbackReading].source == IKPlaybackClockSystem,
          "disconnected plugin can use confirmed score when the system clock and current lyric both corroborate the row");
    metadata = originalMetadata;
    [center refresh];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.lyricReading.source == IKPlaybackClockSystem,
          "a real system clock and the same recording suffice when the current-line field disappears");
    [center receiveQQSnapshot:read(5500, 1)];
    check(center.lyricsBridgeActive && !center.bridgeLyric.length, "real QRC sentence gap stays empty");
    for (NSString *reason in @[@"no_explicit_document_identity", @"ambiguous_document_identity", @"private free text"]) {
        [center receiveQQSnapshot:@{@"schema":@"qqmusic_live_v1", @"available":@NO, @"state":@"waiting_for_song_identity",
            @"diagnostics":@{@"direct_link":@{@"reason":reason, @"candidate_document_ids":@[@"private identifier"]}}}];
        NSDictionary *status = [center qqLinkStatus];
        check(IKQQDocumentStatus(reason) ? [status[@"documentMatch"] isEqual:reason] : !status[@"documentMatch"],
              "waiting status includes only a recognized plugin document-match reason");
        check(![status.description containsString:@"private"], "plugin candidate identifiers and free text stay out of the report");
    }
    check(![center.bridgeSource isEqual:@"qqLocal"], "switching song invalidates prior QQ words");
    NSDictionary *(^waitingFor)(NSString *) = ^NSDictionary *(NSString *title) {
        NSDictionary *waiting = @{@"schema":@"qqmusic_live_v1", @"available":@NO, @"state":@"waiting_for_song_identity",
            @"capture_session":@"fixture-session", @"server_uptime_seconds":@(NSProcessInfo.processInfo.systemUptime),
            @"observed_song":@{@"title":title, @"artist":@"自编测试"},
            @"observed_playback":@{@"position_ms":@1500, @"duration_ms":@30000, @"rate":@1, @"playing":@YES,
                @"sample_age_ms":@0, @"clock_source":@"published_metadata_estimate"},
            @"observed_lyric":@{@"text":@"发布的当前句", @"source":@"now_playing", @"reported_position_ms":@1500}};
        return QLSReadSnapshot([NSJSONSerialization dataWithJSONObject:waiting options:0 error:nil], nil);
    };
    [center receiveQQSnapshot:waitingFor(@"手机联动测试")];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.bridgeLyricWords.count == 3 &&
          [center playbackReading].source == IKPlaybackClockSystem, "confirmed score with waiting song and independent clock keeps real word timing");
    [center receiveQQSnapshot:waitingFor(@"另一首")];
    check(![center.bridgeSource isEqual:@"qqLocal"] && !center.reportedLyricCue,
          "waiting on a different recording cannot borrow a cached score or published line");
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"waiting_for_document", @"capture_session":@"fixture-session"}];
    check(![center.bridgeSource isEqual:@"qqLocal"], "an unidentified wait cannot undo explicit conflicting song evidence");
    NSUInteger cachedRequests = client.requests;
    binding = @"rebound-to-the-same-score";
    [center receiveQQSnapshot:read(1500, 1)];
    check(center.bridgeLyricWords.count == 3 && client.requests == cachedRequests,
          "the first frame of a new binding reuses a confirmed identical score without a request");
    NSDictionary *expired = @{@"schema":@"qqmusic_live_v1", @"available":@NO, @"state":@"stale",
        @"capture_session":@"fixture-session", @"last_sample_age_ms":@5050,
        @"diagnostics":@{@"observed_metadata":@{@"title":@"手机本机第一句", @"artist":@"手机联动测试 — 自编测试",
                                               @"duration_seconds":@30}}};
    [center receiveQQSnapshot:QLSReadSnapshot([NSJSONSerialization dataWithJSONObject:expired options:0 error:nil], nil)];
    check(center.bridgeLyricWords.count == 3 && [center playbackReading].source == IKPlaybackClockSystem &&
          [[center qqLinkStatus][@"matched"] boolValue] && [[center qqLinkStatus][@"ready"] boolValue] &&
          fabs(center.bridgeLyricElapsed - [center.clock positionAt:NSProcessInfo.processInfo.systemUptime]) < 0.05,
          "expired plugin clock advances the confirmed cue with the system playhead only");
    playing = NO;
    NSMutableDictionary *seek = [originalMetadata mutableCopy];
    seek[@"ElapsedTime"] = @7.25;
    seek[@"PlaybackRate"] = @0;
    metadata = seek;
    [center refresh];
    [center advanceLyricsBridge];
    check([center.bridgeLyric isEqual:@"第二句随进度出现"] && center.playbackSpeed == 0 &&
          fabs(center.bridgeLyricElapsed - 1.25) < 0.001, "a system seek and pause during expiry select and freeze the new cue");
    playing = YES;
    metadata = originalMetadata;
    [center refresh];
    NSMutableDictionary *earlyStale = [expired mutableCopy];
    earlyStale[@"last_sample_age_ms"] = @50;
    [center receiveQQSnapshot:earlyStale];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.lyricReading.source == IKPlaybackClockSystem,
          "a stale reply with matching identity can lose the QQ clock before its age reaches four seconds");
    for (NSDictionary *override in @[@{@"capture_session":@"other"}, @{@"state":@"preview"}, @{@"state":@"recording_paused"},
             @{@"diagnostics":@{@"preview":@YES}},
             @{@"diagnostics":@{@"observed_metadata":@{@"title":@"手机联动测试", @"artist":@"自编测试", @"duration_seconds":@40}}},
             @{@"diagnostics":@{@"observed_metadata":@{@"title":@"另一首", @"artist":@"自编测试", @"duration_seconds":@30}}}]) {
        NSMutableDictionary *rejected = [expired mutableCopy];
        [rejected addEntriesFromDictionary:override];
        [center receiveQQSnapshot:rejected];
        check(![center.bridgeSource isEqual:@"qqLocal"], "conflicting evidence cannot extend a stale clock");
    }
    center.systemHasPosition = NO;
    [center receiveQQSnapshot:expired];
    check(![center.bridgeSource isEqual:@"qqLocal"], "an estimated system clock cannot advance a stale score");
    center.systemHasPosition = YES;
    NSMutableDictionary *edited = [read(1500, 1) mutableCopy];
    NSMutableDictionary *doc = [edited[@"lyrics"][0][@"document"] mutableCopy];
    NSMutableArray *rows = [doc[@"lines"] mutableCopy];
    NSMutableDictionary *last = [rows.lastObject mutableCopy];
    last[@"text"] = @"修订原文";
    rows[rows.count-1] = last;
    doc[@"lines"] = rows;
    edited[@"lyrics"] = @[@{@"role":@"original", @"document":doc}];
    [center receiveQQSnapshot:edited];
    check(!center.bridgeLyricWords && center.qqFetching && client.requests == cachedRequests + 1,
          "an edit under the same document ID requires fresh character confirmation");

    // Completion after a newer binding, session or document must be discarded.
    for (NSString *field in @[@"capture_session", @"binding_id", @"primary_document_id"]) {
        binding = [@"request-" stringByAppendingString:field];
        documentID = [@"score-" stringByAppendingString:field];
        [center receiveQQSnapshot:read(1500, 1)];
        void (^late)(NSData *, NSError *) = client.reply;
        [client complete:QQCharacterFixture()];
        NSMutableDictionary *changed = [read(1500, 1) mutableCopy];
        changed[field] = [@"new-" stringByAppendingString:field];
        if ([field isEqual:@"primary_document_id"]) {
            NSMutableDictionary *doc = [changed[@"lyrics"][0][@"document"] mutableCopy];
            doc[@"document_id"] = changed[field];
            changed[@"lyrics"] = @[@{@"role":@"original", @"document":doc}];
        }
        [center receiveQQSnapshot:changed];
        check(center.bridgeLyricWords == nil && center.qqFetching, "changed association drops staged words and starts a new request");
        late(QQCharacterFixture(), nil);
        check(!center.qqPendingTimeline && center.qqFetching, "old completion cannot populate or cancel the newer request");
        [client complete:QQCharacterFixture()];
        [center receiveQQSnapshot:changed];
        check(center.bridgeLyricWords.count == 3, "new association is confirmed by its own post-request snapshot");
        [center receiveQQSnapshot:@{@"available":@NO,@"state":@"waiting_for_song_identity"}];
    }
    binding = @"mismatched-file";
    documentID = @"mismatched-file-score";
    [center receiveQQSnapshot:read(1500, 1)];
    NSMutableDictionary *badFile = [[NSJSONSerialization JSONObjectWithData:QQCharacterFixture() options:NSJSONReadingMutableContainers error:nil] mutableCopy];
    badFile[@"lyrics"][1] = @"别的歌词";
    [client complete:[NSJSONSerialization dataWithJSONObject:badFile options:0 error:nil]];
    NSUInteger failedCount = client.requests;
    [center receiveQQSnapshot:read(1500, 1)];
    check(center.bridgeLyricWords == nil && client.requests == failedCount && center.qqFetchAfter > NSProcessInfo.processInfo.systemUptime,
          "mismatched text stays sentence-timed and retries with backoff");
    center.qqFetchAfter = 0;
    [center receiveQQSnapshot:read(1500, 1)];
    [client complete:[NSJSONSerialization dataWithJSONObject:@{@"title":@"手机联动测试",@"artist":@"自编测试",
        @"lyrics":NSNull.null,@"timing":NSNull.null} options:0 error:nil]];
    check(!center.qqCharactersLoaded && !center.qqPendingTimeline, "pending export remains retryable");
    center.qqFetchAfter = 0;
    [center receiveQQSnapshot:read(1500, 1)];
    [client complete:QQCharacterFixture()];
    [center receiveQQSnapshot:read(1500, 1)];
    check(center.bridgeLyricWords.count == 3, "retry supplies actual word times");

    binding = @"line-only-export";
    documentID = @"line-only-score";
    // A valid LRC-only export is complete, but must not create empty word arrays.
    [center receiveQQSnapshot:@{@"available":@NO,@"state":@"waiting_for_song_identity"}];
    [center receiveQQSnapshot:read(1500, 1)];
    badFile = [[NSJSONSerialization JSONObjectWithData:QQCharacterFixture() options:NSJSONReadingMutableContainers error:nil] mutableCopy];
    badFile[@"timing"] = @[NSNull.null,NSNull.null,NSNull.null,NSNull.null,NSNull.null];
    [client complete:[NSJSONSerialization dataWithJSONObject:badFile options:0 error:nil]];
    [center receiveQQSnapshot:read(1500, 1)];
    NSUInteger sentenceCount = client.requests;
    [center receiveQQSnapshot:read(1500, 1)];
    check(center.qqCharactersLoaded && !center.bridgeLyricWords && client.requests == sentenceCount,
          "valid all-null rows remain sentence fill and are not repeatedly fetched");
    NSMutableDictionary *wrong = [read(1500, 1) mutableCopy];
    wrong[@"song"] = @{@"title":@"本机联动样例 (Live)", @"artist":@"自编测试"};
    [center receiveQQSnapshot:wrong];
    check(![center.bridgeSource isEqual:@"qqLocal"], "a different recording cannot borrow current words");
    [center receiveQQSnapshot:read(1500, 1)];
    center.systemDiscontinuity = NSProcessInfo.processInfo.systemUptime + 0.02;
    [center advanceLyricsBridge];
    check([center.bridgeSource isEqual:@"qqLocal"] && ![center qqPresentation] &&
          center.lyricReading.source == IKPlaybackClockSystem && !center.bridgeLyricWords,
          "a system seek keeps the matched sentence document and invalidates the preceding QQ clock");
    NSMutableDictionary *servedAfterSeek = [read(1500, 1) mutableCopy];
    NSMutableDictionary *oldObservation = [servedAfterSeek[@"playback"] mutableCopy];
    oldObservation[@"sample_age_ms"] = @1000;
    servedAfterSeek[@"playback"] = oldObservation;
    servedAfterSeek[@"server_uptime_seconds"] = @(NSProcessInfo.processInfo.systemUptime + 0.03);
    [center receiveQQSnapshot:servedAfterSeek];
    check([center.bridgeSource isEqual:@"qqLocal"] && ![center qqPresentation] &&
          center.lyricReading.source == IKPlaybackClockSystem, "a later HTTP reply cannot revive an observation from before the seek");
    [center receiveQQSnapshot:@{@"available":@NO,@"state":@"waiting_for_song_identity"}];
    // A waiting plugin can publish a real line before the score exists.
    center.systemDiscontinuity = 0;
    NSMutableDictionary *publishedOnly = [waitingFor(@"手机联动测试") mutableCopy];
    publishedOnly[@"capture_session"] = @"another-capture";
    [center receiveQQSnapshot:publishedOnly];
    check([center.reportedLyricCue[@"text"] isEqual:@"发布的当前句"] && [center.reportedLyricCue[@"duration"] doubleValue] > 0,
          "fresh same-recording waiting publication supplies a sentence cue without a word file");
    [center publishHUDPlaybackSnapshot];
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"已连接"] && ![report containsString:@"com.tencent.QQMusic 适配器最后记录=未读到"] &&
          ![report containsString:@"发布的当前句"], "external QQ diagnostic reports waiting without leaking the line or a missing legacy launch");
    // Real log median gap is 60 ms. Test the final frame of a cue and the onset of the next.
    for (NSNumber *at in @[@5970, @6000]) {
        NSMutableDictionary *brief = [read(at.doubleValue, 1) mutableCopy];
        NSMutableDictionary *doc = [brief[@"lyrics"][0][@"document"] mutableCopy];
        NSMutableArray *rows = [doc[@"lines"] mutableCopy];
        NSMutableDictionary *firstRow = [rows[0] mutableCopy];
        firstRow[@"end_ms"] = @5940; rows[0] = firstRow; doc[@"lines"] = rows;
        brief[@"lyrics"] = @[@{@"role":@"original", @"document":doc}];
        [center receiveQQSnapshot:brief];
        if (at.intValue == 5970) check([center.bridgeLyric isEqual:@"手机本机第一句"] &&
            center.bridgeLyricElapsed == center.bridgeLyricDuration, "brief inter-line breath holds the completed real cue");
        else check([center.bridgeLyric isEqual:@"第二句随进度出现"] && center.bridgeLyricElapsed < 0.05,
            "next real sentence starts at zero after the brief hold");
    }
    binding = @"stopped-request";
    center.systemDiscontinuity = 0;
    [center receiveQQSnapshot:read(1500, 1)];
    void (^stoppedReply)(NSData *, NSError *) = client.reply;
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"waiting_for_lyrics_or_clock", @"capture_session":@"fixture-session"}];
    check([center.bridgeSource isEqual:@"qqLocal"] && !center.bridgeLyricWords && center.lyricReading.source == IKPlaybackClockSystem,
          "the sentence score survives before the independent word file has arrived");
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"invalid_response", @"transport_error":@{}}];
    check([center.bridgeSource isEqual:@"qqLocal"] && center.lyricReading.source == IKPlaybackClockSystem,
          "one malformed reply has no new observation and preserves the confirmed score");
    [center receiveQQSnapshot:@{@"available":@NO, @"state":@"authorization_error", @"transport_error":@{}}];
    check(![center.bridgeSource isEqual:@"qqLocal"], "an explicit authorization failure withdraws the confirmed score");
    [center clearPlayerScope];
    stoppedReply(QQCharacterFixture(), nil);
    check(!center.qqPendingTimeline && !center.qqTimeline, "stop invalidates in-flight character completion");
    bundle = @"com.netease.cloudmusic";
    [center refresh];
    [center receiveQQSnapshot:read(1500, 1)];
    check(![center.bridgeSource isEqual:@"qqLocal"], "late QQ reply cannot attach to another player");
    [center clearPlayerScope];
    NSLog(@"QQ local linkage: real two-endpoint contract, pre/post binding, stale completions, fallback, retry, coalescing, seek, pause, rate and stop passed");
}

// Reproduce #727: no stable IDs, composite title/artist, temporary plain metadata.
static void testReportedFill(IKMusicCenter *m) {
    [m clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    NSString *song = @"联动样例", *singer = @"原唱", *composite = @"联动样例 — 原唱";
    void (^sample)(NSString *, NSString *, double, double) = ^(NSString *title, NSString *artist, double pos, double rate) {
        metadata = @{@"Title":title, @"Artist":artist, @"Duration":@240, @"ElapsedTime":@(pos), @"PlaybackRate":@(rate)};
        playing = rate > 0;
        [m refresh];
    };
    sample(@"第一句", composite, 46.541, 1);
    NSString *session = m.recording[@"playSession"];
    NSDictionary *first = m.reportedLyricCue;
    check([m.recording[@"title"] isEqual:song] && [first[@"text"] isEqual:@"第一句"] &&
          fabs([first[@"start"] doubleValue] - 46.541) < 0.05 && [first[@"duration"] doubleValue] > 1,
          "mid-song composite publication anchors a real sentence sweep at first observation");
    sample(composite, @"第一句", 47.141, 1);
    check([session isEqual:m.recording[@"playSession"]] && [m.reportedLyricCue isEqual:first],
          "same lyric moving between title and artist does not restart");
    sample(song, singer, 47.341, 1);
    check([m.reportedLyricCue isEqual:first], "one plain metadata callback holds the lyric briefly");
    sample(song, composite, 47.6, 1);
    sample(composite, @"第二句", 48.041, 1);
    NSDictionary *second = m.reportedLyricCue;
    check([[m contextBeforeLyric:YES] isEqual:@[@"第一句"]], "a QQ title echo between real cues never enters the visible history");
    check([second[@"text"] isEqual:@"第二句"] && fabs(m.currentElapsed - [second[@"start"] doubleValue]) < 0.05 &&
          fabs([second[@"duration"] doubleValue] - 1.5) < 0.05, "new line starts at zero and uses observed cadence");
    sample(composite, @"第二句", 48.541, 0);
    double paused = m.currentElapsed - [m.reportedLyricCue[@"start"] doubleValue];
    [m advanceLyricsBridge];
    check(fabs(paused - 0.5) < 0.05 && [second isEqual:m.reportedLyricCue] && m.playbackSpeed == 0,
          "single-line fill freezes at the paused song position");
    sample(composite, @"第二句", 48.541, 2);
    check(m.playbackSpeed == 2 && [second isEqual:m.reportedLyricCue], "resume at double speed preserves the line anchor");
    sample(composite, @"第二句", 90, 1);
    check(!m.reportedLyricCue && !m.inBriefLyricGap, "seek suppresses old lyrics and resets the metadata grace");
    sample(@"跳转后", composite, 90.1, 1);
    check([m.reportedLyricCue[@"text"] isEqual:@"跳转后"] && fabs([m.reportedLyricCue[@"start"] doubleValue] - 90.1) < 0.05,
          "first publication after a seek starts a fresh line");
    sample(song, singer, 90.2, 1);
    sample(song, singer, 91.2, 1);
    check([m.reportedLyricCue[@"text"] isEqual:@"跳转后"] && m.boundary,
          "a brief current-only dropout keeps the last real cue and schedules expiry even without a next publication");
    sample(song, singer, 91.4, 0);
    [m advanceLyricsBridge];
    check([m.reportedLyricCue[@"text"] isEqual:@"跳转后"] && m.playbackSpeed == 0 && !m.boundary,
          "pausing during a dropout freezes the held cue and its expiry");
    sample(song, singer, 92.5, 1);
    sample(song, singer, 93.4, 1);
    check(!m.reportedLyricCue && !m.inBriefLyricGap, "three seconds without a lyric restores track metadata");
    sample(@"间奏后的歌词", composite, 93.6, 1);
    check([m.reportedLyricCue[@"text"] isEqual:@"间奏后的歌词"] &&
          fabs(m.currentElapsed - [m.reportedLyricCue[@"start"] doubleValue]) < 0.05,
          "first lyric after the interlude starts its own fill");
    sample(@"另一首", @"另一位", 0, 1);
    check(!m.reportedLyricCue && !m.inBriefLyricGap && ![session isEqual:m.recording[@"playSession"]],
          "the new instrumental shows its track information immediately");
    [m clearPlayerScope];
    NSLog(@"Reported line fill: composite swap, zero start, grace, cadence, pause, speed, seek, gap and song change passed");
}

// 0.7.1：带每个字时间的时间轴（QQ 音乐的 QRC）经插件文件送到悬浮窗后，当前句里每个字的时间相对句首给出
static void testKaraokeBridge(IKMusicCenter *center, NSString *player) {
    [center clearPlayerScope];
    bundle = player;
    playing = YES;
    NSString *path = IKPlayerLyricsPath(bundle);
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    // 两句之间空 3.5 秒：短于 2 秒的空档会把上一句（填满的样子）留到下一句开始
    NSArray *lines = IKParseTimedLyrics(@"[1000,3500]上(1000,1000)句(2000,2500)\n[8000,2000]下(8000,1000)句(9000,1000)", 98);
    NSDictionary *snapshot = @{@"schema":@2, @"bundleID":bundle, @"active":@YES, @"source":@"hostModel", @"sourceKey":@"Fixture.setLyricContent",
                               @"externalID":@"karaoke", @"title":@"逐字", @"artist":@"歌手", @"duration":@98, @"lines":lines};
    check([snapshot writeToFile:path atomically:YES], "deliver a karaoke snapshot");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@0.2};
    [center refresh];
    check(center.lyricsBridgeActive && !center.bridgeLyric && center.nextLyricLineNumber == 1 &&
          [[center contextBeforeLyric:NO] isEqual:@[@"上句", @"下句"]], "the intro exposes the first unsung cue and its successor");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@2.5};
    [center refresh];
    NSArray<NSDictionary *> *words = center.bridgeLyricWords;
    check([center.bridgeLyric isEqual:@"上句"] && words.count == 2 && fabs([words[0][@"start"] doubleValue]) < 1e-9 &&
          fabs([words[1][@"start"] doubleValue] - 1.0) < 1e-9 && fabs([words[1][@"end"] doubleValue] - 3.5) < 1e-9 && [words[1][@"location"] isEqual:@1],
          "the HUD hands each character's time to the island, relative to the line");
    NSString *wordLog = [NSString stringWithFormat:@"lyrics timeline app=%@ source=hostModel key=Fixture.setLyricContent lines=2 karaoke=1 reload=",bundle];
    check([messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", wordLog]].count > 0,
          "the log says the timeline has character times");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@4.4};
    [center refresh];
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@5};
    [center refresh];
    check(!center.bridgeLyric.length && !center.bridgeLyricWords && center.inBriefLyricGap,
          "between timed lines the completed cue no longer supplies a word clock");
    check([[center contextBeforeLyric:YES] isEqual:@[@"上句"]] && [[center contextBeforeLyric:NO] isEqual:@[@"下句"]],
          "a breath exposes the next cue and the preceding lyric from the same score");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@6.5};
    [center refresh];
    playing = NO;
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98,
                 @"QueueIndex":@3, @"ElapsedTime":@7.95};
    [center refresh];
    check(!center.inBriefLyricGap && center.nextLyricLineNumber == 2 && [[center contextBeforeLyric:NO] isEqual:@[@"下句"]],
          "the next cue remains available beyond the short metadata grace period");
    check(!center.bridgeLyric, "paused just before the second line");
    [IKPrefs shared].lyricShift = 0.1;
    [center refreshLyricTiming];
    check([center.bridgeLyric isEqual:@"下句"] && fabs(center.bridgeLyricElapsed - 0.05) < 0.01 && ![center valueForKey:@"boundary"],
          "a small shift crosses the line boundary immediately without scheduling a timer when paused");
    check(fabs(center.currentElapsed - 7.95) < 0.001, "the lyric shift does not change the playback clock");
    [IKPrefs shared].lyricShift = 0;
    [center refreshLyricTiming];

    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"播放器刚上报的歌词",
                 @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@5};
    [center refresh];
    check(center.lyricsBridgeActive && !center.bridgeLyric && [center.recentReportedLyric isEqual:@"播放器刚上报的歌词"],
          "a valid timeline in a gap can fall back to the fresh live line");
    IKRecordingTracker *tracker = [center valueForKey:@"tracker"];
    [tracker setValue:@(NSProcessInfo.processInfo.systemUptime - 9) forKey:@"lyricUpdatedAt"];
    check(!center.recentReportedLyric && !center.bridgeLyric, "a genuinely quiet gap does not reuse a stale line");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"上句",
                 @"Duration":@98, @"QueueIndex":@3, @"ElapsedTime":@5};
    [center refresh];
    check([center.reportedLyric isEqual:@"上句"] && !center.recentReportedLyric,
          "a fresh report of the completed line does not prolong a known instrumental gap");

    NSString *directory = path.stringByDeletingLastPathComponent;
    [center clearPlayerScope];
    double stamp = NSProcessInfo.processInfo.systemUptime - 0.1, wall = NSDate.date.timeIntervalSince1970 - 0.1;
    NSDictionary *host = @{@"bundleID":player, @"playSession":@"karaoke-fixture", @"externalID":@"karaoke",
                           @"title":@"逐字", @"artist":@"歌手", @"duration":@98, @"uptime":@(stamp), @"wall":@(wall)};
    check([host writeToFile:[directory stringByAppendingPathComponent:@"recording.plist"] atomically:YES], "write the matching host session");
    NSMutableDictionary *clockPacket = [host mutableCopy];
    [clockPacket addEntriesFromDictionary:@{@"clockSource":@"metadata", @"position":@8.5, @"rate":@1}];
    check([clockPacket writeToFile:[directory stringByAppendingPathComponent:@"clock.plist"] atomically:YES], "write the published host clock");
    playing = YES;
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98};
    [center refresh];
    check([center.bridgeLyric isEqual:@"下句"] && center.currentElapsed >= 8.5 && center.currentElapsed < 9,
          "select the correct line using the host clock when MediaRemote has no elapsed position");
    [center publishHUDPlaybackSnapshot];
    check([[IKMusicCenter playbackDiagnosticReport] containsString:@"com.tencent.QQMusic 插件时钟来源=metadata"],
          "the diagnostic exposes the latest usable player clock");
    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"ElapsedTime":@2.25};
    [center refresh];
    check([center.bridgeLyric isEqual:@"上句"] && center.currentElapsed < 3, "a newer system seek suppresses the old host anchor");
    clockPacket[@"uptime"] = @(NSProcessInfo.processInfo.systemUptime);
    clockPacket[@"wall"] = @(NSDate.date.timeIntervalSince1970);
    check([clockPacket writeToFile:[directory stringByAppendingPathComponent:@"clock.plist"] atomically:YES], "refresh the metadata clock after the system seek");
    [center loadPlayerClock];
    [center refreshLyricTiming];
    check([center.bridgeLyric isEqual:@"上句"] && center.currentElapsed < 3,
          "prefer a known system position even to a newer metadata snapshot");
    NSDictionary *geometry = @{@"fitted":@YES, @"capsule":@[@10,@8,@190,@65], @"row":@[@20,@51,@170,@16],
                               @"lyricTiming":@"word", @"wordCount":@2, @"fillEnabled":@YES, @"native":@[@15,@12,@180,@36], @"textWidth":@183.5, @"cutoutBottom":@46,
                               @"motion":@{@"preferred":@120, @"intervals":@20, @"callbackHz":@80, @"maxGapMs":@25}};
    [NSFileManager.defaultManager removeItemAtPath:IKHUDPlaybackPath() error:nil];
    [center recordHUDPlaybackState:2 hiddenRows:2 visible:YES lyricText:YES lyricRow:1 geometry:geometry];
    check(![NSFileManager.defaultManager fileExistsAtPath:IKHUDPlaybackPath()], "rendering keeps the snapshot in memory");
    __block BOOL exported = NO, responded = NO;
    [IKMusicCenter requestPlaybackSnapshot:^(BOOL received) { exported = YES; responded = received; }];
    // Feed the real Darwin handler directly, independent of notifyd in the test host.
    IKLyricsBridgeChanged(NULL, NULL, CFSTR(IKRequestHUDPlaybackDarwin), NULL, NULL);
    double deadline = NSProcessInfo.processInfo.systemUptime + 2;
    while (!exported && NSProcessInfo.processInfo.systemUptime < deadline) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check(exported && responded && IKSnapshot(IKHUDPlaybackPath())[@"publishedAt"], "a request publishes a snapshot before export completes");
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"悬浮窗播放快照"] && [report containsString:@"clock=system systemPosition=1"] &&
          [report containsString:@"lines=2 first=1.000 last=10.000 selected=1"] &&
          [report containsString:@"island state=2 contentVisible=1 hiddenRows=2 lyricText=1 lyricRow=1"] && ![report containsString:@"上句"],
          "diagnostic exports the selected lyric number and layout without lyric text");
    check([report containsString:@"geometry fitted=1 capsule=[10.0 8.0 190.0 65.0] row=[20.0 51.0 170.0 16.0] textWidth=183.5 native=[15.0 12.0 180.0 36.0] cutoutBottom=46.0"],
          "export the screen layout and the calibrated cutout as numeric geometry");
    check([report containsString:@"lyricTiming=word wordCount=2 fillEnabled=1"], "export measured lyric timing without text");
    check([report containsString:@"preferred=120 Hz callback=80.0 Hz maxGap=25.0 ms intervals=20"],
          "export actual callback cadence separately from the requested rate");
    NSMutableDictionary *beforeSleep = [center.hudPlaybackSnapshot mutableCopy];
    beforeSleep[@"wall"] = @([beforeSleep[@"wall"] doubleValue] - 120);
    center.hudPlaybackSnapshot = beforeSleep;
    [center publishHUDPlaybackSnapshot];
    check([IKHUDPlaybackSummary(IKHUDPlaybackSample()) containsString:@"geometry fitted=1"],
          "a fresh reply keeps pre-sleep layout available even when wall and uptime ages differ");

    NSUInteger beforeHidden = messages.count;
    [center recordHUDPlaybackState:2 hiddenRows:2 visible:YES lyricText:YES lyricRow:2 geometry:nil];
    check(center.hiddenLyricSince > 0 && messages.count == beforeHidden, "begin timing a selected lyric hidden in the second row");
    center.hiddenLyricSince -= 2.1;
    [center recordHUDPlaybackState:2 hiddenRows:2 visible:YES lyricText:YES lyricRow:2 geometry:nil];
    [center recordHUDPlaybackState:2 hiddenRows:2 visible:YES lyricText:YES lyricRow:2 geometry:nil];
    NSString *hiddenEvent = [NSString stringWithFormat:@"11-29 23:03:35 %@\n", messages.lastObject];
    check(messages.count == beforeHidden + 1 && [hiddenEvent containsString:@"state=2 selected=1 row=2 hiddenRows=2 contentVisible=1"],
          "persist one event if a selected row stays hidden for two seconds");
    [center recordHUDPlaybackState:1 hiddenRows:3 visible:YES lyricText:NO lyricRow:0 geometry:nil];
    check(center.hiddenLyricSince == 0 && messages.count == beforeHidden + 1, "compact mode intentionally hides lyrics");

    metadata = @{@"ExternalContentIdentifier":@"karaoke", @"Title":@"逐字", @"Artist":@"歌手", @"Duration":@98, @"ElapsedTime":@15};
    [center refresh];
    NSTimeInterval untilGapCheck = center.boundary.fireDate.timeIntervalSinceNow;
    check(!center.bridgeLyric && center.lyricGapSince > 0 && untilGapCheck > 9 && untilGapCheck <= 10,
          "schedule a gap check even when no further lyric boundary exists");
    NSUInteger before = messages.count;
    double gapStart = center.lyricGapSince;
    [center logLyricGapAtUptime:gapStart + 9.9];
    check(messages.count == before, "short gaps do not log");
    [center logLyricGapAtUptime:gapStart + 10.01];
    [center logLyricGapAtUptime:gapStart + 11];
    check(messages.count == before + 1 && [messages.lastObject hasPrefix:@"lyric gap seconds=10.0 clock=system position=15."] &&
          [messages.lastObject hasSuffix:@"phase=after first=1.000 last=10.000"],
          "log each continuous gap once after ten seconds");
    NSString *gapEvent = [NSString stringWithFormat:@"11-29 23:03:38 %@\n", messages.lastObject];
    check([[hiddenEvent stringByAppendingString:gapEvent] writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES
                       encoding:NSUTF8StringEncoding error:nil], "write a logged gap for the export test");
    playing = NO;
    [center refresh];
    [center recordHUDPlaybackState:2 hiddenRows:3 visible:YES lyricText:NO lyricRow:1 geometry:nil];
    check([IKHUDPlaybackSummary(IKHUDPlaybackSample()) containsString:@"selected=1"], "subsequent renders do not rewrite the saved snapshot");
    [center publishHUDPlaybackSnapshot];
    report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"last=10.000 selected=0"] &&
          [report containsString:@"island state=2 contentVisible=1 hiddenRows=3 lyricText=0"] &&
          [report containsString:[gapEvent stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]] &&
          [report containsString:[hiddenEvent stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]],
          "export still contains hidden-row and gap events after playback stops");
    NSNumber *lastPublishedAt = IKSnapshot(IKHUDPlaybackPath())[@"publishedAt"];
    exported = NO;
    double requestedAt = NSProcessInfo.processInfo.systemUptime;
    [IKMusicCenter requestPlaybackSnapshot:^(BOOL received) { exported = YES; responded = received; }];
    while (!exported && NSProcessInfo.processInfo.systemUptime < requestedAt + 2) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check(exported && !responded && NSProcessInfo.processInfo.systemUptime - requestedAt >= IKPlaybackSnapshotTimeout &&
          [IKSnapshot(IKHUDPlaybackPath())[@"publishedAt"] isEqual:lastPublishedAt],
          "a nonresponding HUD releases export after the deadline and preserves the old snapshot");
    center.playerReadPending = YES;
    [center requestHUDPlaybackSnapshot];
    deadline = NSProcessInfo.processInfo.systemUptime + IKPlaybackSnapshotTimeout;
    while (center.hudSnapshotPending && NSProcessInfo.processInfo.systemUptime < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check(!center.hudSnapshotPending && center.playerReadPending &&
          [IKHUDPlaybackSample()[@"publishedAt"] doubleValue] > lastPublishedAt.doubleValue,
          "the HUD can return its own cached layout while the player read is still pending");
    center.playerReadPending = NO;
}

static void testLiveHandoff(IKMusicCenter *center) {
    [center clearPlayerScope];
    bundle = @"com.tencent.QQMusic";
    playing = YES;
    NSString *oldFile = IKPlayerLyricsPath(bundle);
    NSURL *folder = [NSURL fileURLWithPath:oldFile.stringByDeletingLastPathComponent isDirectory:YES];
    IKLiveLyricsPublisher *publisher = [[IKLiveLyricsPublisher alloc] initWithDirectory:folder];
    IKRecordingTracker *player = [IKRecordingTracker new];
    NSDictionary *raw = IKTrackIdentity(nil, nil, @"此刻播放", @"演唱者", 100.5);
    [player observe:raw album:nil queueIndex:@34 position:@30.591 bundle:bundle];
    NSDictionary *recording = [player snapshotAtUptime:NSProcessInfo.processInfo.systemUptime wall:NSDate.date.timeIntervalSince1970];
    NSMutableDictionary *timeline = [recording mutableCopy];
    timeline[@"source"] = @"hostModel";
    timeline[@"lines"] = @[@{@"start":@30, @"end":@34, @"text":@"此刻歌词"}];
    check([publisher publishSnapshot:@{@"recording":recording, @"timeline":timeline}], "publish a timeline through the real socket");
    metadata = @{@"Title":@"此刻播放", @"Artist":@"演唱者", @"Duration":@100.5, @"ElapsedTime":@30.591, @"QueueIndex":@34};
    [center refresh];
    double deadline = NSProcessInfo.processInfo.systemUptime + 1;
    while (![center.bridgeLyric isEqual:@"此刻歌词"] && NSProcessInfo.processInfo.systemUptime < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check([center.bridgeLyric isEqual:@"此刻歌词"] && [center.bridgeSource isEqual:@"player"],
          "HUD reads the current socket packet and selects its timeline at the real playhead");
    check([settingsTarget()[@"mode"] isEqual:@"播放器时间轴"] &&
          ![NSFileManager.defaultManager fileExistsAtPath:[store stringByAppendingPathComponent:@"active-recording.plist"]],
          "settings queries the live track without writing a recording file");
    [center publishHUDPlaybackSnapshot];
    check([[IKMusicCenter playbackDiagnosticReport] containsString:@"歌词桥接=内存（悬浮窗 stage=ok errno=0 playing=1"],
          "export the HUD's successful socket read");
    [NSFileManager.defaultManager removeItemAtURL:[folder URLByAppendingPathComponent:@"ls"] error:nil];
    playing = NO;
    [center refresh];
    [center requestHUDPlaybackSnapshot];
    deadline = NSProcessInfo.processInfo.systemUptime + 1;
    while (center.hudSnapshotPending && NSProcessInfo.processInfo.systemUptime < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    NSString *failedRead = [NSString stringWithFormat:@"stage=stat-node errno=%d playing=0 retainedTimeline=1", ENOENT];
    check(!center.hudSnapshotPending && [center.bridgeLyric isEqual:@"此刻歌词"] &&
          [[IKMusicCenter playbackDiagnosticReport] containsString:failedRead],
          "a paused read failure gets exported while preserving the current timeline");
    NSString *event = [NSString stringWithFormat:@"lyric bridge app=%@ stage=stat-node errno=%d playing=0", bundle, ENOENT];
    check([messages containsObject:event], "a changed bridge error is recorded in the HUD log");
    NSString *logLine = [NSString stringWithFormat:@"11-30 01:23:45 %@\n", event];
    [logLine writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    check([[IKMusicCenter playbackDiagnosticReport] containsString:event], "transport changes survive report filtering");
    playing = YES;
    metadata = @{@"Title":@"下一首", @"Artist":@"新歌歌手", @"Duration":@100.5, @"ElapsedTime":@0, @"QueueIndex":@35};
    [center refresh];
    check(!center.lyricsBridgeActive, "do not display the previous socket timeline for an equal-duration next track");
    [center clearPlayerScope];
}

static void testPublishedHandoff(IKMusicCenter *center, NSString *fixtures, NSString *player, NSString *directory) {
    [center clearPlayerScope];
    bundle = player;
    playing = NO;
    NSString *path = IKPlayerLyricsPath(bundle);
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *source = [[fixtures stringByAppendingPathComponent:directory] stringByAppendingPathComponent:@"custom-output.plist"];
    check([[NSData dataWithContentsOfFile:source] writeToFile:path atomically:YES], "deliver unmodified producer snapshot");
    NSMutableDictionary *event = [@{@"ExternalContentIdentifier":@"fixture", @"Title":@"测试录音", @"Artist":@"测试歌手",
                                    @"Duration":@98, @"QueueIndex":@1, @"ElapsedTime":@2.499} mutableCopy];
    metadata = event;
    [center refresh];
    check([center.bridgeLyric isEqual:@"甲"] && [settingsTarget()[@"mode"] isEqual:@"播放器时间轴"], "actual adapter snapshot at 2.499 seconds");
    event[@"ElapsedTime"] = @2.5;
    [center refresh];
    check([center.bridgeLyric isEqual:@"乙"] && center.bridgeLyricElapsed == 0, "HUD switches at 2.500 seconds");
    NSString *fieldLog = [NSString stringWithFormat:@"lyrics timeline app=%@ source=publishedField key=player.syncedLyrics lines=2 karaoke=0 reload=",bundle];
    check([messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@", fieldLog]].count > 0,
          "HUD records the actual field from the adapter");

    NSMutableDictionary *snapshot = [NSMutableDictionary dictionaryWithContentsOfFile:source];
    event[@"ExternalContentIdentifier"] = snapshot[@"externalID"] = @"second-fixture";
    event[@"QueueIndex"] = @2;
    event[@"ElapsedTime"] = @1;
    [snapshot writeToFile:path atomically:YES];
    [center refresh];
    event[@"Title"] = @"迟到的歌名";
    event[@"Artist"] = @"第一句";
    [center refresh];
    check([center.bridgeTitle isEqual:@"迟到的歌名"] && [center.bridgeLyric isEqual:@"甲"],
          "late corrected title also replaces the cached timeline title");

    [snapshot removeObjectForKey:@"externalID"];
    snapshot[@"unstablePersistentID"] = @YES;
    snapshot[@"persistentID"] = @"77";
    [snapshot writeToFile:path atomically:YES];
    metadata = @{@"UniqueIdentifier":@77, @"Title":@"别的录音", @"Artist":@"别的歌手", @"Duration":@102, @"QueueIndex":@3};
    [center refresh];
    check(!center.lyricsBridgeActive, "a stale timeline cannot match a different recording by a quarantined ID");
}

static void testSampleFolder(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSURL *root = [NSURL fileURLWithPath:[store stringByAppendingPathComponent:@"chosen-samples"] isDirectory:YES];
    NSURL *sub = [root URLByAppendingPathComponent:@"person-Lyric" isDirectory:YES];
    [fm createDirectoryAtURL:sub withIntermediateDirectories:YES attributes:nil error:nil];
    [@"[00:01]私有句" writeToURL:[root URLByAppendingPathComponent:@"artist.lrc"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSData *binary = [NSData dataWithBytes:"\0\1\2" length:3];
    [binary writeToURL:[sub URLByAppendingPathComponent:@"12345.dat"] atomically:YES];
    [binary writeToURL:[root URLByAppendingPathComponent:@"unrelated.dat"] atomically:YES];
    [fm createSymbolicLinkAtURL:[root URLByAppendingPathComponent:@"linked.lrc"] withDestinationURL:[sub URLByAppendingPathComponent:@"12345.dat"] error:nil];
    NSString *report = [IKMusicCenter sampleReportAtURL:root];
    check([report containsString:@"matched=2"] && [report containsString:@"<sample>/*.lrc bytes="] &&
          [report containsString:@"<sample>/<lyric-dir>/*.dat bytes=3 header=binary"], "report relevant shapes in a selected export folder");
    check(![report containsString:root.path] && ![report containsString:@"12345"] && ![report containsString:@"person"] &&
          ![report containsString:@"artist"] && ![report containsString:@"私有句"], "folder report redacts song names, directory names and content");
    for (int i=0; i<35; i++)
        [binary writeToURL:[root URLByAppendingPathComponent:[NSString stringWithFormat:@"sample-%d.yrc",i]] atomically:YES];
    report = [IKMusicCenter sampleReportAtURL:root];
    check([report containsString:@"matched=32"] && [report containsString:@"limited=1"], "limit reports from large folders");
    check(![IKMusicCenter sampleReportAtURL:[root URLByAppendingPathComponent:@"missing"]], "missing folder is distinct from no matches");
}

#pragma mark 备用头像：各种来源格式

// 现造一张 w×h 的测试图。kind 0：四色（左上红、右上绿、左下蓝、右下白）；1：全黑；2：全透明；
// 3：透明底上一个红色实心圆。bits 是每个颜色分量的位数（8 或 16）
static CGImageRef avatarFixture(size_t w, size_t h, size_t bits, int kind) CF_RETURNS_RETAINED {
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | (bits == 16 ? kCGBitmapByteOrderDefault : kCGBitmapByteOrder32Big);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, bits, 0, srgb, info);
    CGColorSpaceRelease(srgb);
    CGContextClearRect(c, CGRectMake(0, 0, w, h));
    CGFloat hw = w / 2.0, hh = h / 2.0;   // 坐标原点在左下
    if (kind == 0) {
        CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, hh, hw, hh));
        CGContextSetRGBFillColor(c, 0, 1, 0, 1); CGContextFillRect(c, CGRectMake(hw, hh, hw, hh));
        CGContextSetRGBFillColor(c, 0, 0, 1, 1); CGContextFillRect(c, CGRectMake(0, 0, hw, hh));
        CGContextSetRGBFillColor(c, 1, 1, 1, 1); CGContextFillRect(c, CGRectMake(hw, 0, hw, hh));
    } else if (kind == 1) {
        CGContextSetRGBFillColor(c, 0, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, w, h));
    } else if (kind == 3) {
        CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillEllipseInRect(c, CGRectMake(w * 0.25, h * 0.25, w * 0.5, h * 0.5));
    }
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return image;
}

// 按 type 编码，orientation 写进 EXIF/TIFF 方向（1 表示不写）。编码器不支持这种格式时返回 nil
static NSData *avatarEncode(CGImageRef image, NSString *type, int orientation) {
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef out = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, (__bridge CFStringRef)type, 1, NULL);
    if (!out) return nil;
    NSDictionary *props = orientation > 1 ? @{(__bridge id)kCGImagePropertyOrientation:@(orientation)} : @{};
    CGImageDestinationAddImage(out, image, (__bridge CFDictionaryRef)props);
    BOOL ok = CGImageDestinationFinalize(out);
    CFRelease(out);
    return ok && data.length ? data : nil;
}

// 把保存下来的头像读回来：尺寸、文件属性，以及四个象限中心和正中心的颜色（R G B W K=黑 .=透明 ?=其他）
static NSString *avatarReadBack(NSURL *file, size_t *width, size_t *height, NSDictionary **props) {
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL);
    if (!src) return nil;
    if (props) *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CGImageRef image = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    if (!image) return nil;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(srgb);
    CGContextClearRect(c, CGRectMake(0, 0, w, h));
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
    CGImageRelease(image);
    const uint8_t *base = CGBitmapContextGetData(c);
    size_t stride = CGBitmapContextGetBytesPerRow(c);
    NSMutableString *out = [NSMutableString string];
    size_t points[5][2] = {{w / 4, h / 4}, {w * 3 / 4, h / 4}, {w / 4, h * 3 / 4}, {w * 3 / 4, h * 3 / 4}, {w / 2, h / 2}};
    for (int i = 0; i < 5; i++) {   // 内存里第 0 行是图片的最上面一行
        const uint8_t *p = base + points[i][1] * stride + points[i][0] * 4;
        unsigned r = p[0], g = p[1], b = p[2], a = p[3];
        char k = a < 16 ? '.' : (r > 200 && g > 200 && b > 200) ? 'W' : (r < 40 && g < 40 && b < 40) ? 'K'
            : (r > 170 && g < 90 && b < 90) ? 'R' : (g > 170 && r < 90 && b < 90) ? 'G' : (b > 170 && r < 90 && g < 90) ? 'B' : '?';
        [out appendFormat:@"%c", k];
    }
    CGContextRelease(c);
    *width = w; *height = h;
    return out;
}

static void testAvatarFormats(NSString *root) {
    NSFileManager *fm = NSFileManager.defaultManager;
    IKLocalAvatar *avatars = [[IKLocalAvatar alloc] initWithDirectory:[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"formats"]]];
    NSString *title = @"格式会话";
    size_t w = 0, h = 0;
    NSDictionary *props = nil;

    // 方向：左上红、右上绿、左下蓝、右下白的 200×100 原始像素，按 EXIF 1…8 摆正后四个象限（左上 右上 左下 右下）应该是
    NSArray<NSString *> *expected = @[@"RGBW", @"GRWB", @"WBGR", @"BWRG", @"RBGW", @"BRWG", @"WGBR", @"GWRB"];
    CGImageRef quad = avatarFixture(200, 100, 8, 0);
    for (int o = 1; o <= 8; o++) {
        NSData *tiff = avatarEncode(quad, @"public.tiff", o);
        for (NSInteger fault = 0; fault <= 2; fault++) {
            [avatars setValue:@(fault) forKey:@"simulatedThumbnailFault"];
            IKAvatarSaveResult *r = [avatars saveImageData:tiff forTitle:title];
            NSString *seen = r.saved ? avatarReadBack([avatars imageForTitle:title], &w, &h, NULL) : nil;
            BOOL turned = o >= 5;
            BOOL ok = r.saved && !r.message && [[seen substringToIndex:4] isEqual:expected[o - 1]] &&
                w == (turned ? 80 : 160) && h == (turned ? 160 : 80) &&
                [r.detail containsString:fault == 0 ? @"缩略图接口，" : fault == 1 ? @"整图解码（缩略图接口没有结果）" : @"整图解码（缩略图接口全黑）"];
            if (!ok) fprintf(stderr, "orientation %d fault %ld: saved=%d seen=%s %zux%zu detail=%s\n", o, (long)fault, r.saved,
                             seen.UTF8String, w, h, r.detail.UTF8String);
            check(ok, "avatar is turned upright for every EXIF orientation on both decode routes");
        }
    }
    [avatars setValue:@0 forKey:@"simulatedThumbnailFault"];
    CGImageRelease(quad);

    // 大图走整图解码时按 8 倍抽样解码，方向照样摆正
    CGImageRef big = avatarFixture(3000, 2000, 8, 0);
    NSData *bigJPEG = avatarEncode(big, @"public.jpeg", 8);
    CGImageRelease(big);
    [avatars setValue:@1 forKey:@"simulatedThumbnailFault"];
    IKAvatarSaveResult *rBig = [avatars saveImageData:bigJPEG forTitle:title];
    [avatars setValue:@0 forKey:@"simulatedThumbnailFault"];
    NSString *seenBig = avatarReadBack([avatars imageForTitle:title], &w, &h, NULL);
    check(rBig.saved && [seenBig hasPrefix:@"GWRB"] && w == 107 && h == 160 && [rBig.detail containsString:@"public.jpeg 3000×2000"],
          "large JPEG on the full-decode route is subsampled and turned upright");

    // HEIC（带方向 6，相机竖拍的样子）。本机没有 HEIC 编码器时跳过
    CGImageRef photo = avatarFixture(400, 300, 8, 0);
    NSData *heic = avatarEncode(photo, @"public.heic", 6);
    if (heic) {
        NSURL *heicFile = [NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"photo.heic"]];
        [heic writeToURL:heicFile atomically:YES];
        IKAvatarSaveResult *r = [avatars saveImageAtURL:heicFile forTitle:title];
        NSString *seen = avatarReadBack([avatars imageForTitle:title], &w, &h, &props);
        check(r.saved && !r.message && [seen hasPrefix:@"BRWG"] && w == 120 && h == 160 &&
              [r.detail containsString:@"public.heic 400×300"] && [r.detail containsString:@"方向6"] &&
              [r.detail containsString:@"头像 120×160"] && [r.detail containsString:@"已回读校验"],
              "HEIC file is read whole, turned upright and described");
        check([props[(__bridge id)kCGImagePropertyDepth] intValue] == 8 &&
              [props[(__bridge id)kCGImagePropertyColorModel] isEqual:(__bridge id)kCGImagePropertyColorModelRGB],
              "stored avatar is an 8-bit RGB PNG");
    } else {
        printf("note: no HEIC encoder on this host, HEIC case skipped\n");
    }
    CGImageRelease(photo);

    // 16 位 PNG：存下来是 8 位
    CGImageRef deep = avatarFixture(320, 320, 16, 0);
    NSData *png16 = avatarEncode(deep, @"public.png", 1);
    CGImageRelease(deep);
    IKAvatarSaveResult *r16 = [avatars saveImageData:png16 forTitle:title];
    NSString *seen16 = avatarReadBack([avatars imageForTitle:title], &w, &h, &props);
    check(r16.saved && [r16.detail containsString:@"16位"] && [seen16 hasPrefix:@"RGBW"] && w == 160 && h == 160 &&
          [props[(__bridge id)kCGImagePropertyDepth] intValue] == 8, "16-bit PNG is stored as an 8-bit avatar");
    NSData *good = [NSData dataWithContentsOfURL:[avatars imageForTitle:title]];
    NSString *described = [IKLocalAvatar describeImageData:good];
    check([described hasPrefix:@"160×160 平均亮度 "] && [described containsString:@"不透明 100%"], "describe a stored avatar");
    check(![IKLocalAvatar describeImageData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]], "describe rejects non-images");

    // 透明底上的红圆：保存，角上透明、中间红
    CGImageRef dot = avatarFixture(300, 300, 8, 3);
    IKAvatarSaveResult *rDot = [avatars saveImageData:avatarEncode(dot, @"public.png", 1) forTitle:title];
    CGImageRelease(dot);
    NSString *seenDot = avatarReadBack([avatars imageForTitle:title], &w, &h, NULL);
    check(rDot.saved && !rDot.message && [rDot.detail containsString:@"带透明"] && [seenDot isEqual:@"....R"] &&
          ![rDot.detail containsString:@"不透明 100%"], "transparent picture keeps its alpha");
    good = [NSData dataWithContentsOfURL:[avatars imageForTitle:title]];

    // 全透明：不保存，原来那张不变
    CGImageRef clear = avatarFixture(120, 120, 8, 2);
    IKAvatarSaveResult *rClear = [avatars saveImageData:avatarEncode(clear, @"public.png", 1) forTitle:title];
    CGImageRelease(clear);
    check(!rClear.saved && [rClear.message containsString:@"全透明"] &&
          [[NSData dataWithContentsOfURL:[avatars imageForTitle:title]] isEqual:good], "fully transparent picture is refused and old avatar kept");

    // 全黑：照常保存但给出提示；缩略图接口给黑图时也能分清两条路都黑
    CGImageRef black = avatarFixture(200, 200, 8, 1);
    NSData *blackJPEG = avatarEncode(black, @"public.jpeg", 1);
    CGImageRelease(black);
    IKAvatarSaveResult *rBlack = [avatars saveImageData:blackJPEG forTitle:title];
    check(rBlack.saved && [rBlack.message isEqual:@"图片看起来是全黑的"] && [rBlack.detail containsString:@"public.jpeg"] &&
          [rBlack.detail containsString:@"缩略图接口（整图解码也是全黑）"], "a genuinely black picture is saved with a warning");
    [avatars setValue:@1 forKey:@"simulatedThumbnailFault"];
    rBlack = [avatars saveImageData:blackJPEG forTitle:title];
    check(rBlack.saved && [rBlack.message isEqual:@"图片看起来是全黑的"] && [rBlack.detail containsString:@"整图解码（缩略图接口没有结果）"],
          "black picture without a thumbnail still names the route");
    [avatars setValue:@0 forKey:@"simulatedThumbnailFault"];

    // 文件入口：目录、超过 16 MB、空文件、不是图片
    IKAvatarSaveResult *rDir = [avatars saveImageAtURL:[NSURL fileURLWithPath:root isDirectory:YES] forTitle:title];
    check(!rDir.saved && [rDir.message isEqual:@"请选择一个图片文件"], "a folder is not an image file");
    NSString *huge = [root stringByAppendingPathComponent:@"huge.png"];
    [fm createFileAtPath:huge contents:nil attributes:nil];
    truncate(huge.fileSystemRepresentation, 17 * 1024 * 1024);
    IKAvatarSaveResult *rHuge = [avatars saveImageAtURL:[NSURL fileURLWithPath:huge] forTitle:title];
    check(!rHuge.saved && [rHuge.message containsString:@"16 MB"], "files above 16 MB are refused before decoding");
    NSString *empty = [root stringByAppendingPathComponent:@"empty.png"];
    [fm createFileAtPath:empty contents:[NSData data] attributes:nil];
    IKAvatarSaveResult *rEmpty = [avatars saveImageAtURL:[NSURL fileURLWithPath:empty] forTitle:title];
    check(!rEmpty.saved && [rEmpty.message containsString:@"文件是空的"], "an empty file names the reason");
    IKAvatarSaveResult *rText = [avatars saveImageData:[@"not an image" dataUsingEncoding:NSUTF8StringEncoding] forTitle:title];
    check(!rText.saved && [rText.message containsString:@"不是能识别的图片格式"], "non-image data names the reason");
    IKAvatarSaveResult *rGone = [avatars saveImageAtURL:[NSURL fileURLWithPath:[root stringByAppendingPathComponent:@"missing.png"]] forTitle:title];
    check(!rGone.saved && [rGone.message hasPrefix:@"图片无法读取："] && [rGone.message containsString:@"errno"], "a missing file names errno");
    IKAvatarSaveResult *rRemove = [avatars saveImageAtURL:nil forTitle:title];
    IKAvatarSaveResult *rRemoveAgain = [avatars saveImageAtURL:nil forTitle:title];
    check(rRemove.saved && rRemoveAgain.saved && ![avatars imageForTitle:title], "removing twice is fine");
}

// 0.6.8：任何应用的自定义图标（应用级）和会话头像（按标题），以及清单
static void testAppIcons(NSString *root) {
    NSString *base = [root stringByAppendingPathComponent:@"icons"];
    IKLocalAvatar *avatars = [[IKLocalAvatar alloc] initWithDirectory:[NSURL fileURLWithPath:[base stringByAppendingPathComponent:@"WeChatAvatars"]]];
    CGImageRef picture = avatarFixture(120, 90, 8, 0);
    NSData *png = avatarEncode(picture, @"public.png", 1);
    CGImageRelease(picture);
    NSString *app = @"com.example.Chat", *wechat = @"com.tencent.xin";
    check(![avatars imageForBundle:app title:nil] && avatars.bindings.count == 0, "no icon before binding");
    IKAvatarSaveResult *icon = [avatars saveImageData:png forBundle:app title:nil];
    NSURL *iconFile = [avatars imageForBundle:app title:nil];
    check(icon.saved && iconFile && [iconFile.path containsString:@"/NotifIcons/"], "app-level icon is stored in NotifIcons");
    check(![avatars imageForBundle:app title:@"小明"], "an app icon does not answer a conversation lookup");
    IKAvatarSaveResult *talk = [avatars saveImageData:png forBundle:app title:@" 小明 "];
    NSURL *talkFile = [avatars imageForBundle:app title:@"小明"];
    check(talk.saved && talkFile && ![talkFile isEqual:iconFile], "conversation avatar is separate and title is trimmed");
    check([[avatars imageForBundle:@"COM.EXAMPLE.CHAT" title:@"小明"] isEqual:talkFile], "bundle id compares case-insensitively");
    check(![avatars imageForBundle:@"com.example.Other" title:@"小明"], "bindings do not leak across apps");
    NSArray<NSDictionary *> *rows = avatars.bindings;
    check(rows.count == 2 && [rows[0][@"title"] isEqual:@""] && [rows[1][@"title"] isEqual:@"小明"] &&
          [rows[0][@"bundleID"] isEqual:app] && [rows[1][@"path"] isEqual:talkFile.path], "bindings list app icon first, then conversations");
    // 微信的旧绑定（只按标题）仍然认；新绑定优先；移除时两处一起清
    check([avatars setImageData:png forTitle:@"老朋友"] == nil && [[avatars imageForBundle:wechat title:@"老朋友"].path containsString:@"/WeChatAvatars/"],
          "legacy WeChat title binding still answers");
    check(![avatars imageForBundle:app title:@"老朋友"], "legacy fallback is WeChat only");
    IKAvatarSaveResult *renew = [avatars saveImageData:png forBundle:wechat title:@"老朋友"];
    check(renew.saved && [[avatars imageForBundle:wechat title:@"老朋友"].path containsString:@"/NotifIcons/"], "new binding wins over the legacy file");
    IKAvatarSaveResult *gone = [avatars removeImageForBundle:wechat title:@"老朋友"];
    check(gone.saved && ![avatars imageForBundle:wechat title:@"老朋友"] && ![avatars imageForTitle:@"老朋友"], "removing clears new and legacy files");
    check([avatars removeImageForBundle:app title:nil].saved && ![avatars imageForBundle:app title:nil] && avatars.bindings.count == 1,
          "removing the app icon keeps the conversation avatar");
    check(![avatars saveImageData:png forBundle:@"" title:nil].saved &&
          ![avatars saveImageData:[@"x" dataUsingEncoding:NSUTF8StringEncoding] forBundle:app title:nil].saved, "invalid app or image is refused");
    NSString *longTitle = [@"" stringByPaddingToLength:300 withString:@"长" startingAtIndex:0];
    check(![avatars saveImageData:png forBundle:app title:longTitle].saved, "titles above 256 characters are refused");
}

// 0.6.8：联网匹配默认关；“从播放器内部读取整首歌词”的开关送进播放器容器；诊断和设置页里的原生同步状态
static void testNativeSync(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    check([IKLegacyPlayerEvents()[@"com.islandkit.lyrics/changed"] isEqual:@IKLyricsChangedDarwin] &&
          [IKLegacyPlayerEvents()[@"com.islandkit.lyrics/diagnostic"] isEqual:@IKPlaybackDiagnosticsNotification],
          "previous player releases still notify YcLDD");
    prefsFile = [store stringByAppendingPathComponent:@"prefs.plist"];
    [fm removeItemAtPath:prefsFile error:nil];
    check(!IKNetLyricsEnabled(), "network matching is off unless the user turned it on");
    NSString *qq = @"com.tencent.QQMusic";
    NSString *path = IKPlayerLyricsPath(qq), *directory = path.stringByDeletingLastPathComponent;
    NSString *options = [directory stringByAppendingPathComponent:IKPlayerOptionsName];
    [fm removeItemAtPath:directory error:nil];
    NSString *older = [directory.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"IslandKit"];
    check([fm createDirectoryAtPath:older withIntermediateDirectories:YES attributes:nil error:nil] &&
          [IKPlayerLyricsPath(qq).stringByDeletingLastPathComponent isEqual:older], "old player can keep its directory");
    check([fm removeItemAtPath:older error:nil] && [IKPlayerLyricsPath(qq) isEqual:path], "new player uses current directory");
    [@{@"hostLyrics":@YES, @"hostLyricsEpoch":@4} writeToFile:prefsFile atomically:YES];
    check(!IKSyncPlayerOptions(path) && ![fm fileExistsAtPath:directory], "the plugin directory is never created from outside");
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    check(IKSyncPlayerOptions(path) && [[NSDictionary dictionaryWithContentsOfFile:options] isEqual:@{@"hostModel":@YES, @"epoch":@4}],
          "the switch and its epoch reach the player container");
    check(!IKSyncPlayerOptions(path), "unchanged options are not rewritten");
    [@{@"hostLyrics":@NO, @"hostLyricsEpoch":@4} writeToFile:prefsFile atomically:YES];
    check(IKSyncPlayerOptions(path) && [[NSDictionary dictionaryWithContentsOfFile:options][@"hostModel"] isEqual:@NO], "turning it off is delivered too");
    NSString *other = IKPlayerLyricsPath(@"com.netease.cloudmusic").stringByDeletingLastPathComponent;
    [fm removeItemAtPath:other error:nil];
    [fm createDirectoryAtPath:other.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createSymbolicLinkAtPath:other withDestinationPath:directory error:nil];
    [@{@"hostLyrics":@YES, @"hostLyricsEpoch":@5} writeToFile:prefsFile atomically:YES];
    check(!IKSyncPlayerOptions([other stringByAppendingPathComponent:@"lyrics.plist"]) &&
          [[NSDictionary dictionaryWithContentsOfFile:options][@"hostModel"] isEqual:@NO], "a symlinked plugin directory is refused");
    [fm removeItemAtPath:other error:nil];

    [fm removeItemAtPath:[directory stringByAppendingPathComponent:IKPlaybackLaunchName] error:nil];
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"com.tencent.QQMusic 插件检查：容器里的 Library/YcLDD 存在"] && [report containsString:@"options.plist"],
          "a missing launch record says what is and is not there");
    NSDictionary *native = @{@"schema":@1, @"bundleID":qq, @"build":@"0.6.8", @"infoHook":@YES, @"infoCalls":@12,
        @"wall":@(NSDate.date.timeIntervalSince1970), @"uptime":@1,
        @"host":@{@"state":@"armed", @"classes":@3, @"hooks":@2, @"names":@[@"QMLyricView.setLyricInfo:", @"bad name!"], @"offers":@5,
                  @"candidates":@1, @"adopted":@1, @"confirmed":@YES, @"type":@"QMLyricInfo.sentences"},
        @"trace":@[@{@"t":@0.5, @"pos":@12.0, @"rate":@1, @"f":@[@1, @2, @0]}, @{@"t":@"x"}]};
    [native writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"原生同步 插件=0.6.8 即时上报=已接入 次数=12 内部歌词=已启用"] && [report containsString:@"来源=QMLyricInfo.sentences"],
          "the report carries the native sync state");
    check([report containsString:@"QMLyricView.setLyricInfo:"] && ![report containsString:@"bad name"] && [report containsString:@"0.50 12.00 x1.0 1,2,0"],
          "wrapped method names and the field trace are validated before export");
    NSArray<NSString *> *status = [IKMusicCenter playerPluginStatus];
    check(status.count == 2 && [status[0] hasPrefix:@"QQ 音乐：插件 0.6.8 已接入即时上报"] && [status[0] containsString:@"已读到整首歌词"] &&
          [status[1] hasPrefix:@"网易云音乐：暂无本机联动状态"], "settings page status per player");
    check([status[0] containsString:@"这是旧版插件，请换成与主 App 同版本的插件"], "an old plugin build is called out");
    NSMutableDictionary *current = [native mutableCopy];
    current[@"build"] = @"0.7.0";
    [current writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    check([[IKMusicCenter playerPluginStatus][0] containsString:@"逐字填色"], "0.7.0 is asked to upgrade for character times");
    current[@"build"] = @"0.7.1";
    [current writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    check([[IKMusicCenter playerPluginStatus][0] containsString:@"切歌时串词"], "0.7.1 is asked to upgrade for the track matching fix");
    current[@"build"] = @"0.7.2";
    [current writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    check([[IKMusicCenter playerPluginStatus][0] containsString:@"流媒体播放进度"], "0.7.2 is asked to upgrade for the streaming clock");
    current[@"build"] = @"0.7.3";
    [current writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    check(![[IKMusicCenter playerPluginStatus][0] containsString:@"请换成"], "the 0.7.3 plugin remains compatible");
    [native writeToFile:[directory stringByAppendingPathComponent:IKNativeSyncName] atomically:YES];
    // 真机 #185：文件在、但系统不让读（这里用去掉读权限来模拟）。不能再说成“没有检测到插件”
    NSString *nativeFile = [directory stringByAppendingPathComponent:IKNativeSyncName];
    chmod(nativeFile.fileSystemRepresentation, 0);
    status = [IKMusicCenter playerPluginStatus];
    check([status[0] hasPrefix:@"QQ 音乐：插件记录无法读取：读取被系统拒绝（"], "unreadable plugin files are reported as such");
    NSString *launchFile = [directory stringByAppendingPathComponent:IKPlaybackLaunchName];
    [@{@"bundleID":qq, @"phase":@"sampling", @"version":@"15.2.3", @"wall":@1000} writeToFile:launchFile atomically:YES];
    chmod(launchFile.fileSystemRepresentation, 0);
    report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"com.tencent.QQMusic 旧版联动插件 适配器最后记录=启动记录存在，但读取被系统拒绝（"], "the report separates a denied read from a missing record");
    chmod(nativeFile.fileSystemRepresentation, 0644);
    chmod(launchFile.fileSystemRepresentation, 0644);
    [fm removeItemAtPath:nativeFile error:nil];
    check([[IKMusicCenter playerPluginStatus][0] containsString:@"有启动记录，尚未读到即时上报记录"],
          "a previous launch alone cannot identify the installed version or current load status");
    NSString *line = @"11-29 12:00:00 lyrics timeline app=com.tencent.QQMusic source=hostModel key=QMLyricInfo.sentences lines=42\n11-29 12:00:01 record yield reason=tap\n11-29 12:00:02 touch passthrough=1 supported=1\n11-29 12:00:03 free text 不导出\n11-29 12:00:04 record yield reason=dot\n11-29 12:00:05 system island frames: {{126.33, 11.33}, {177.67, 36.67}}\n11-29 12:00:06 windowLevel applied=2147483000 context=1234\n11-29 12:00:07 player files unreadable errno=1\n11-29 12:00:08 lyrics timeline app=com.tencent.QQMusic source=hostModel key=KSQrcLyricParser.setLyricContent lines=81 karaoke=1\n";
    line = [line stringByAppendingString:@"11-29 12:00:09 glass material=mesh\n11-29 12:00:10 glass material=thermal\n11-29 12:00:11 glass material=unknown-value\n11-29 12:00:12 glass material=meshConfigured\n11-29 12:00:13 glass material=transition\n"];
    NSMutableString *noisy = [line mutableCopy];
    [noisy appendString:@"11-29 12:00:10 code copy kind=live result=unchanged\n"
                         "11-29 12:00:10 code copy kind=live result=foregroundWritten\n"
                         "11-29 12:00:10 code copy kind=live result=foregroundDenied raw=private-copy-data\n"
                         "11-29 12:00:11 code copy kind=sample result=written\n"
                         "11-29 12:00:12 code copy kind=live result=exception raw=private-copy-data\n"];
    [noisy appendString:@"11-29 12:00:13 lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=qqOff\n"
                         "11-29 12:00:14 lyrics timeline app=com.tencent.QQMusic source=qqLocal lines=59 karaoke=1 reload=recording,imports,qqRevision\n"
                         "11-29 12:00:15 lyrics timeline app=com.tencent.QQMusic source=qqLocal lines=59 karaoke=1 reload=qqOn,privateSongTitle\n"
                         "11-29 12:00:16 lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=qqOff qqDrop=identity\n"
                         "11-29 12:00:17 lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=qqOff qqDrop=privateText\n"
                         "11-29 12:00:18 lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=network netDrop=localConflict\n"
                         "11-29 12:00:19 lyrics timeline app=com.tencent.QQMusic source=none lines=0 karaoke=0 reload=network netDrop=privateText\n"];
    for (int i = 0; i < 60; i++)
        [noisy appendString:@"11-29 12:00:14 glass material=transition\n11-29 12:00:15 glass material=meshConfigured\n"];
    [noisy writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    report = [IKMusicCenter playbackDiagnosticReport];
    check(![report containsString:@"code copy kind="] && ![report containsString:@"private-copy-data"],
          "retired clipboard events do not displace playback diagnostics on upgrade");
    check([report containsString:@"glass material=mesh"] && [report containsString:@"glass material=thermal"] &&
          [[report componentsSeparatedByString:@"glass material=meshConfigured"] count] == 2 &&
          ![report containsString:@"glass material=transition"] && ![report containsString:@"unknown-value"],
          "legacy mesh transitions cannot displace lyric events from the most recent forty");
    check([report containsString:@"source=hostModel key=QMLyricInfo.sentences lines=42"] && [report containsString:@"record yield reason=tap"] &&
          [report containsString:@"touch passthrough=1 supported=1"] && ![report containsString:@"不导出"], "new HUD events are exported, free text is not");
    check([report containsString:@"record yield reason=dot"] && [report containsString:@"system island frames: {{126.33, 11.33}, {177.67, 36.67}}"] &&
          [report containsString:@"windowLevel applied=2147483000 context=1234"] && [report containsString:@"player files unreadable errno=1"],
          "island geometry, window level and denied reads are exported");
    check([report containsString:@"key=KSQrcLyricParser.setLyricContent lines=81 karaoke=1"], "the karaoke flag is exported");
    check([report containsString:@"source=none lines=0 karaoke=0 reload=qqOff"] &&
          [report containsString:@"reload=recording,imports,qqRevision"] && [report containsString:@"qqDrop=identity"] &&
          [report containsString:@"reload=network netDrop=localConflict"] &&
          ![report containsString:@"privateSongTitle"] && ![report containsString:@"privateText"],
          "reload diagnostics export only named causes, including withdrawal and simultaneous changes");
    [noisy appendString:@"11-29 12:01:00 glass material=rimResample reason=mapKeysMissing parameters=readback visual=unverified\n"
                        @"11-29 12:01:01 glass material=rimResample reason=mapReadback parameters=readback visual=unverified\n"
                        @"11-29 12:01:02 glass material=rimResample reason=mapReadback parameters=readback visual=untrusted-detail\n"
                        @"11-29 12:01:03 glass material=rimResample reason=mapReadback parameters=readback visual=unverified\n"];
    for (int i = 0; i < 42; i++) [noisy appendString:@"11-29 12:01:03 record yield reason=tap\n"];
    [noisy writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"12:01:03 glass material=rimResample reason=mapReadback parameters=readback visual=unverified"] &&
          ![report containsString:@"12:01:01 glass material=rimResample"] &&
          ![report containsString:@"untrusted-detail"] && ![report containsString:@"reason=mapKeysMissing"],
          "the latest material reason remains available after forty events, using only known fields");
    [noisy appendString:@"11-29 12:01:05 glass material=thermalRim reason=thermalSerious parameters=readback visual=unverified\n"
                        @"11-29 12:01:06 glass material=thermal reason=thermalCritical\n"
                        @"11-29 12:01:07 glass material=rimResample reason=maskSubtract parameters=readback visual=unverified\n"];
    [noisy writeToFile:[store stringByAppendingPathComponent:@"island.log"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"rimResample reason=maskSubtract parameters=readback visual=unverified"] &&
          [report containsString:@"thermalRim reason=thermalSerious parameters=readback visual=unverified"] &&
          [report containsString:@"thermal reason=thermalCritical"], "export distinguishes reduced live refraction from a critical stop");
}

// Optional local replay. Only event counts are printed; the device's lyrics stay in the input file.
static void replayQQExport(NSString *path, IKMusicCenter *m) {
    NSString *input = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    check(input.length && input.length < 32 * 1024 * 1024, "bounded QQ export readable");
    __block NSString *capture = nil;
    __block double previousUptime = 0, previousPosition = 0, previousRate = 0;
    __block NSUInteger observations = 0, composite = 0, newCues = 0, retained = 0, titleEchoes = 0;
    [input enumerateLinesUsingBlock:^(NSString *json, BOOL *stop) { @autoreleasepool {
        NSDictionary *event = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
        if (![event[@"event"] isEqual:@"now_playing"]) return;
        NSDictionary *fields = event[@"payload"][@"fields"];
        if (!fields[@"title"] || !fields[@"artist"] || !fields[@"elapsed_seconds"] || !fields[@"duration_seconds"]) return;
        double eventUptime = [event[@"uptime_seconds"] doubleValue];
        if (![capture isEqual:event[@"session"]]) { [m clearPlayerScope]; capture = event[@"session"]; }
        else if (previousUptime > 0 && eventUptime >= previousUptime) {
            // Advance the previous MediaRemote clock by the recorded interval without wall-clock sleeps.
            [m.clock updatePosition:@(previousPosition) stamp:nil playing:previousRate > 0 rate:previousRate sameTrack:NO
                               wall:NSDate.date uptime:NSProcessInfo.processInfo.systemUptime - (eventUptime - previousUptime)];
        }
        NSDictionary *previous = m.reportedLyricCue;
        metadata = @{@"Title":fields[@"title"], @"Artist":fields[@"artist"], @"Duration":fields[@"duration_seconds"],
                     @"ElapsedTime":fields[@"elapsed_seconds"], @"PlaybackRate":fields[@"playback_rate"] ?: @1,
                     @"Album":fields[@"album"] ?: @""};
        playing = [metadata[@"PlaybackRate"] doubleValue] > 0;
        [m refresh]; observations++;
        previousUptime = eventUptime;
        previousPosition = m.currentElapsed;
        previousRate = m.playbackSpeed;
        NSString *explicit = m.qqSystemLine;
        if (!explicit.length) return;
        composite++;
        NSDictionary *cue = m.reportedLyricCue;
        NSString *pair = [fields[@"artist"] containsString:@" — "] ? fields[@"artist"] : fields[@"title"];
        NSString *name = [[pair componentsSeparatedByString:@" — "].firstObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if ([explicit isEqual:name]) {
            titleEchoes++;
            check(!cue || (cue == previous && ![cue[@"text"] isEqual:name] && m.currentElapsed - m.missingReportAt <= IKLyricMetadataDelay + 0.01),
                  "title echoed in the published lyric field is never drawn as the next line");
            check(![m.reportedLines containsObject:name], "the metadata replay keeps title echoes out of played lyric rows");
            return;
        }
        if (!cue) return; // a seek invalidates an old line still present in metadata
        check([cue[@"text"] isEqual:explicit], "displayed cue matches the composite lyric field in the export");
        if (previous == cue) { retained++; return; }
        check([cue[@"duration"] doubleValue] > 0 && fabs(m.currentElapsed - [cue[@"start"] doubleValue]) < 0.2,
              "new exported single line starts at the current song position");
        newCues++;
    }}];
    check(composite && newCues && retained, "export includes new and repeated current lines");
    printf("QQ device metadata replay: %lu observations, %lu composite publications, %lu new line anchors, %lu retained anchors, %lu title echoes suppressed\n",
           (unsigned long)observations, (unsigned long)composite, (unsigned long)newCues, (unsigned long)retained, (unsigned long)titleEchoes);
    [m clearPlayerScope];
}

int main(int argc, const char **argv) { @autoreleasepool {
    BOOL replay = argc == 3 && strcmp(argv[1], "--qq-export") == 0;
    if (!replay && argc != 2) return 2;
    char scratch[] = "/tmp/ik-hud.XXXXXX";
    const char *directory = mkdtemp(scratch);
    if (!directory) return 2;
    store = @(directory);
    bundle = @"com.tencent.QQMusic";
    messages = [NSMutableArray array];
    playing = YES;
    metadata = @{@"Title":@"歌曲", @"Artist":@"歌手", @"Duration":@180, @"ElapsedTime":@42,
                 @"QueueIndex":@1, @"ArtworkData":[@"cover" dataUsingEncoding:NSUTF8StringEncoding]};
    IKMusicCenter *m = IKMusicCenter.shared;
#if TARGET_OS_MACCATALYST
    if (argc == 2 && !strcmp(argv[1], "--qq-layout")) {
        testQQSeekLayout(m);
        [NSFileManager.defaultManager removeItemAtPath:store error:nil];
        return 0;
    }
#endif
    if (replay) {
        replayQQExport(@(argv[2]), m);
        [NSFileManager.defaultManager removeItemAtPath:store error:nil];
        return 0;
    }
    NSString *emptyExport = [IKMusicCenter playbackDiagnosticReport];
    check([emptyExport containsString:@"未读到启动记录"] && [emptyExport containsString:@"悬浮窗尚无可导出"],
          "empty first launch can export the absence of each source");
    [m refresh];
    UIImage *cover = m.artwork;
    NSString *session = m.recording[@"playSession"];
    check(m.hasTrack && m.isPlaying && cover && session, "initial song and cover");
    metadata = @{@"Title":@"甲", @"Artist":@"歌手", @"Duration":@180};
    [m refresh];
    metadata = @{@"Title":@"乙", @"Artist":@"歌手", @"Duration":@180};
    [m refresh];
    metadata = @{@"Title":@"乙", @"Artist":@"丙", @"Duration":@180};
    [m refresh];
    check([m.reportedLyric isEqual:@"丙"] && [m.recording[@"title"] isEqual:@"歌曲"], "alternate car fields use latest line and stable title");
    check([session isEqual:m.recording[@"playSession"]] && m.currentElapsed >= 42 && m.artwork == cover, "line-only packets retain session, position and cover");
    NSDictionary *target = settingsTarget();
    check([target[@"title"] isEqual:@"歌曲"] && [target[@"artist"] isEqual:@"歌手"], "settings opened mid-song sees same canonical target");
    NSURL *file = [NSURL fileURLWithPath:[store stringByAppendingPathComponent:@"fixture.lrc"]];
    NSStringEncoding gb = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
    check([@"[00:00]首句\n[00:40]当前\n[01:00]下句" writeToURL:file atomically:YES encoding:gb error:nil], "write GBK fixture");
    check(![IKMusicCenter importLyricsAtURL:file target:target], "normal settings import");
    [m refresh];
    check(m.lyricsBridgeActive && [m.bridgeLyric isEqual:@"当前"] && [m.bridgeTitle isEqual:@"歌曲"], "matching imported line at real clock");
    metadata = @{@"Title":@"丁", @"Artist":@"丙", @"UniqueIdentifier":@75, @"Duration":@180};
    [m refresh];
    check([m.bridgeLyric isEqual:@"当前"] && m.artwork == cover && m.currentElapsed >= 42, "late stable ID preserves old import and artwork");
    check([settingsTarget()[@"mode"] isEqual:@"已绑定本地时间轴"], "settings can find original metadata filename after ID arrives");
    playing = NO; [m refresh];
    double parked = m.currentElapsed;
    check(m.playbackSpeed == 0 && parked >= 42, "missing position on pause stays at playhead");
    playing = YES; [m refresh];
    check(fabs(m.currentElapsed-parked)<0.5 && m.playbackSpeed > 0, "resume has no jump");
    check(![IKMusicCenter removeImport:settingsTarget()], "remove through actual settings entry");
    [m refresh];
    check(!m.lyricsBridgeActive && [m.reportedLyric isEqual:@"丁"], "remove old filename returns to current car line");
    metadata = @{@"Title":@"同长歌曲", @"Artist":@"歌手", @"Duration":@180, @"QueueIndex":@2};
    [m refresh];
    check(![session isEqual:m.recording[@"playSession"]] && !m.artwork && m.currentElapsed < 1, "real track switch clears artwork and resets a missing position");
    check([[messages filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH %@",@"recording app="]] count] == 2,
          "identity availability logged once per track");
    bundle = @"com.netease.cloudmusic";
    metadata = @{@"Title":@"网易曲目",@"Artist":@"歌手",@"Duration":@180,@"ElapsedTime":@28};
    delayBundle = YES;
    [m applicationChanged];
    check([m.title isEqual:@"网易曲目"] && m.currentElapsed >= 28 && !m.lyricsBridgeActive && !m.mediaApplicationID,
          "now-playing display does not depend on app-ID callback");
    delayBundle = NO; bundleReply(bundle);
    check([settingsTarget()[@"bundleID"] isEqual:bundle] && !m.artwork, "late app-ID scopes handoff to new player");
    IKRecordingTracker *producer = [IKRecordingTracker new];
    [producer observe:IKTrackIdentity(nil,nil,@"原曲",@"原唱",212) album:nil queueIndex:@3 position:@0 bundle:bundle];
    NSDictionary *raw = IKTrackIdentity(nil,nil,@"原曲",@"播放器当前句",212);
    [producer observe:raw album:nil queueIndex:@3 position:@63 bundle:bundle];
    NSURL *recordingFile = [NSURL fileURLWithPath:IKAdjacentFile(IKPlayerLyricsPath(bundle),@"recording.plist")];
    [NSFileManager.defaultManager createDirectoryAtURL:recordingFile.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    check([[producer snapshotAtUptime:NSProcessInfo.processInfo.systemUptime wall:NSDate.date.timeIntervalSince1970] writeToURL:recordingFile atomically:YES], "host publishes no-ID handoff in its container");
    metadata = @{@"Title":@"原曲",@"Artist":@"播放器当前句",@"Duration":@212,@"QueueIndex":@3,@"ElapsedTime":@63};
    [m refresh];
    check([m.reportedLyric isEqual:@"播放器当前句"] && [m.recording[@"artist"] isEqual:@"原唱"], "HUD joins host mid-verse");
    check([settingsTarget()[@"mode"] isEqual:@"播放器单句（无时间标签）"], "settings distinguishes host single cue from a timeline");
    metadata = @{@"Title":@"原曲",@"Artist":@"系统新句",@"Duration":@212,@"UniqueIdentifier":@98};
    [m refresh];
    check([m.reportedLyric isEqual:@"系统新句"] && [m.recording[@"persistentID"] isEqual:@"98"], "HUD keeps newer line and fills late ID with a paired host");
    check([settingsTarget()[@"artist"] isEqual:@"原唱"], "settings still has canonical artist on staggered callbacks");
    // When the host restarts, its new session ID alone does not imply a different song.
    IKRecordingTracker *restarted = [IKRecordingTracker new];
    [restarted observe:IKTrackIdentity(nil,@98,@"原曲",@"原唱",212) album:nil queueIndex:@3 position:@63 bundle:bundle];
    [[restarted snapshotAtUptime:NSProcessInfo.processInfo.systemUptime wall:NSDate.date.timeIntervalSince1970] writeToURL:recordingFile atomically:YES];
    [m refresh];
    check(m.currentElapsed >= 63, "reopening adapter during same recording preserves playhead");
    metadata = @{@"Title":@"播放标题",@"Artist":@"演唱者",@"Duration":@100,@"QueueIndex":@8,
                 @"UniqueIdentifier":@400,@"ElapsedTime":@18,@"ArtworkData":[@"cover" dataUsingEncoding:NSUTF8StringEncoding]};
    [m refresh];
    session = m.recording[@"playSession"]; cover = m.artwork;
    metadata = @{@"Title":@"车载标题",@"Artist":@"第一句",@"Duration":@100,@"QueueIndex":@8,
                 @"UniqueIdentifier":@401,@"ElapsedTime":@21};
    [m refresh];
    check([m.recording[@"playSession"] isEqual:session] && m.artwork == cover && [m.reportedLyric isEqual:@"第一句"],
          "changing persistent ID during continuous car playback preserves track, cover and lyric");
    check([m.recording[@"unstablePersistentID"] isEqual:@YES] && ![IKMusicCenter importLyricsAtURL:file target:settingsTarget()],
          "bind the canonical recording after its ID becomes unstable");
    metadata = @{@"Title":@"播放标题",@"Artist":@"第二句",@"Duration":@100,@"QueueIndex":@8,@"UniqueIdentifier":@402};
    [m refresh];
    check([session isEqual:m.recording[@"playSession"]] && [settingsTarget()[@"mode"] isEqual:@"已绑定本地时间轴"] && m.currentElapsed>=21,
          "sparse next lyric keeps binding and clock despite another new ID");
    check([messages containsObject:@"lyric field=2"], "log selected numeric car field");
    metadata = @{@"Title":@"播放标题",@"Artist":@"演唱者乙",@"Duration":@121,@"QueueIndex":@9,@"ElapsedTime":@0};
    [m refresh]; session = m.recording[@"playSession"];
    metadata = @{@"Title":@"新歌名",@"Artist":@"新歌第一句",@"Duration":@121,@"QueueIndex":@9,@"ElapsedTime":@2};
    [m refresh];
    check([m.recording[@"title"] isEqual:@"新歌名"] && [m.reportedLyric isEqual:@"新歌第一句"] &&
          [session isEqual:m.recording[@"playSession"]], "correct inherited stale title, select artist on simultaneous first update");
    metadata = @{@"Title":@"电台节目一",@"Artist":@"电台",@"Duration":@0,@"QueueIndex":@12}; [m refresh];
    metadata = @{@"Title":@"电台节目二",@"Artist":@"电台",@"Duration":@0,@"QueueIndex":@12}; [m refresh];
    check([m.recording[@"title"] isEqual:@"电台节目二"] && !m.reportedLyric, "zero-duration program changes display as titles");
    metadata = @{@"Title":@"播报一",@"Artist":@"电台",@"UniqueIdentifier":@912,@"QueueIndex":@13}; [m refresh];
    metadata = @{@"Title":@"播报二",@"Artist":@"电台",@"UniqueIdentifier":@912,@"QueueIndex":@13}; [m refresh];
    check([m.recording[@"title"] isEqual:@"播报二"] && [settingsTarget()[@"mode"] isEqual:@"电台 / 直播节目"],
          "missing duration and a reused station ID cannot bind a program to an old timeline");
    metadata = @{@"Title":@"播报二",@"Artist":@"电台",@"Duration":@130,@"UniqueIdentifier":@912,@"QueueIndex":@13}; [m refresh];
    check(![m.recording[@"live"] boolValue] && m.duration == 130, "a delayed positive duration restores timed playback");
    metadata = @{@"Title":@"播放标题",@"Artist":@"演唱者",@"Duration":@100,@"QueueIndex":@14,@"UniqueIdentifier":@800,@"ElapsedTime":@10};
    [m refresh];
    metadata = @{@"Title":@"播放标题",@"Artist":@"重播第一句",@"Duration":@100,@"QueueIndex":@14,@"UniqueIdentifier":@801,@"ElapsedTime":@11};
    [m refresh];
    check(m.lyricsBridgeActive && [settingsTarget()[@"mode"] isEqual:@"已绑定本地时间轴"], "replay with different unstable ID finds metadata binding");
    NSString *diagnosticDir = IKPlayerLyricsPath(bundle).stringByDeletingLastPathComponent;
    [NSFileManager.defaultManager createDirectoryAtPath:diagnosticDir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *launchFile = [diagnosticDir stringByAppendingPathComponent:IKPlaybackLaunchName];
    [@{@"bundleID":bundle, @"phase":@"loaded", @"version":@"15.2.3", @"wall":@1000} writeToFile:launchFile atomically:YES];
    NSString *launchOnly = [IKMusicCenter playbackDiagnosticReport];
    check([launchOnly containsString:@"等待播放器前台"] && [launchOnly containsString:@"播放器版本=15.2.3"] &&
          [launchOnly containsString:@"未读到可用的播放器采样"], "early exit report identifies version before first sample");
    NSDictionary *diagnostic = @{@"bundleID":bundle,@"schema":@1,@"fields":@{@"title":@"text"},@"customFields":@{@"vendorLyrics":@"text"},
        @"unknown":@1,@"jumpEvents":@1,@"accessEvents":@2,@"asset":@"remote",@"wall":@1000,@"uptime":@10,
        @"result":@{@"source":@"publishedField",@"key":@"vendorLyrics",@"lines":@3}};
    IKRememberDiagnostic([NSURL fileURLWithPath:diagnosticDir],diagnostic);
    [m clearPlayerScope];
    NSString *logPath = [store stringByAppendingPathComponent:@"island.log"];
    NSString *log = @"11-27 21:22:36 recording app=com.tencent.QQMusic externalID=0 persistentID=0 queueIndex=0\n11-27 21:22:44 lyric field=2\n11-27 21:24:37 interaction longPress state=compact\n11-27 21:24:38 lyric field=1 private-text\nprivate-text";
    [log writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *report = [IKMusicCenter playbackDiagnosticReport];
    check([report containsString:@"queueIndex=0"] && [report containsString:@"lyric field=2"] &&
          [report containsString:@"longPress state=compact"] && ![report containsString:@"private-text"], "export recovers only whitelisted historical HUD events");
    check([report containsString:@"1970-"] && [report containsString:@"vendorLyrics/text"] &&
          [report containsString:@"timeline=publishedField key=vendorLyrics lines=3"], "settings exports old host evidence with no active player");
    check([report containsString:@"selected/*.lrc bytes="] && ![report containsString:@"fixture.lrc"] && ![report containsString:@"当前"],
          "settings exports selected file shape without real file name or lyrics");
    metadata = @{}; [m refresh];
    check(!m.hasTrack && !m.reportedLyric && !m.recording, "empty playback clears song");
    testPublishedHandoff(m,@(argv[1]),@"com.tencent.QQMusic",@"qq");
    testPublishedHandoff(m,@(argv[1]),@"com.netease.cloudmusic",@"netease");
    testKaraokeBridge(m,@"com.tencent.QQMusic");
    testQQLink(m);
    testNeteaseLink(m);
    testQQSystemCorrections(m, nil);
    testReportedFill(m);
    testLiveHandoff(m);
    testSampleFolder();
    IKLocalAvatar *avatars = [[IKLocalAvatar alloc] initWithDirectory:[NSURL fileURLWithPath:[store stringByAppendingPathComponent:@"avatars"]]];
    NSURL *picture = [NSURL fileURLWithPath:@"Resources/icon.png"];
    check(![avatars setImage:picture forTitle:@" 测试会话 "], "save chosen image under normalized notification title");
    NSURL *saved = [avatars imageForTitle:@"测试会话"];
    check(saved && ![saved.path containsString:@"测试会话"] && ![avatars imageForTitle:@"另一个会话"], "title digest isolates two conversations");
    CGImageSourceRef icon = CGImageSourceCreateWithURL((__bridge CFURLRef)saved,NULL);
    NSDictionary *dimensions = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(icon,0,NULL));
    CFRelease(icon);
    check([dimensions[(__bridge id)kCGImagePropertyPixelWidth] intValue] == 160, "stored picture is a downsampled thumbnail");
    check([avatars setImage:file forTitle:@"测试会话"] && [avatars imageForTitle:@"测试会话"], "invalid replacement preserves selected photo");
    check([avatars setImage:picture forTitle:@"微信"] != nil, "generic hidden notification title cannot receive a shared photo");
    check(![avatars setImage:nil forTitle:@"测试会话"] && ![avatars imageForTitle:@"测试会话"], "removing binding restores automatic fallback");
    NSData *pictureData = [NSData dataWithContentsOfURL:picture];
    check(pictureData && ![avatars setImageData:pictureData forTitle:@"相册会话"] && [avatars imageForTitle:@"相册会话"],
          "photo library data is stored as a bound avatar");
    check([avatars setImageData:[@"not an image" dataUsingEncoding:NSUTF8StringEncoding] forTitle:@"相册会话"] != nil &&
          [avatars imageForTitle:@"相册会话"], "undecodable photo data keeps the previous avatar");
    check([avatars setImageData:[NSData data] forTitle:@"相册会话"] != nil, "empty photo data is rejected");
    NSString *lockedRoot = [store stringByAppendingPathComponent:@"locked"];
    [NSFileManager.defaultManager createDirectoryAtPath:lockedRoot withIntermediateDirectories:YES attributes:nil error:nil];
    chmod(lockedRoot.fileSystemRepresentation, 0555);
    IKLocalAvatar *locked = [[IKLocalAvatar alloc] initWithDirectory:[NSURL fileURLWithPath:[lockedRoot stringByAppendingPathComponent:@"WeChatAvatars"]]];
    NSString *lockedMessage = [locked setImageData:pictureData forTitle:@"相册会话"];
    check([lockedMessage containsString:@"无法创建目录"] && [lockedMessage containsString:@"WeChatAvatars"],
          "an unwritable data directory names the failing step and path");
    chmod(lockedRoot.fileSystemRepresentation, 0755);
    testAvatarFormats(store);
    testAppIcons(store);
    testNativeSync();
    if (![NSFileManager.defaultManager removeItemAtPath:store error:nil]) return 2;
    printf("HUD and settings: %d checks passed\n",count);
    return 0;
} }
