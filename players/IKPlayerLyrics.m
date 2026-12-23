#import "IKStorage.h"
#import <AVFoundation/AVFoundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import "IKLyricsTimeline.h"
#import "IKPlaybackDiagnostics.h"
#import "IKPlaybackDiagnostic.h"
#import "IKHostModel.h"
#import <objc/runtime.h>
#import <os/lock.h>
#import <mach/mach.h>
#import <unistd.h>
#import <errno.h>

#ifndef IK_PLUGIN_BUILD
#define IK_PLUGIN_BUILD "dev"
#endif

// 播放器每次调用 -[MPNowPlayingInfoCenter setNowPlayingInfo:]（公开接口）时立刻拿到这份信息，不用等 0.5 秒一次的轮询。
// 只包这一个方法：先调原实现，再把同一份字典交给 published。调用约定对不上就不包，仍然靠轮询
static BOOL IKHookNowPlayingInfo(void (^published)(id info)) {
    SEL sel = @selector(setNowPlayingInfo:);
    Method method = class_getInstanceMethod(MPNowPlayingInfoCenter.class, sel);
    if (!method || method_getNumberOfArguments(method) != 3) return NO;
    char returns[8] = {0}, argument[8] = {0};
    method_getReturnType(method, returns, sizeof(returns));
    method_getArgumentType(method, 2, argument, sizeof(argument));
    IMP original = method_getImplementation(method);
    if (strcmp(returns, "v") != 0 || strcmp(argument, "@") != 0 || !original) return NO;
    IMP wrapper = imp_implementationWithBlock(^(id center, id info) {
        ((void (*)(id, SEL, id))original)(center, sel, info);
        @try { published(info); } @catch (__unused NSException *e) {}
    });
    method_setImplementation(method, wrapper);
    return YES;
}

// Runs inside the player. Read its own published playback metadata and local asset only.
static NSArray *IKAssetLyrics(NSURL *url, double duration) {
    if (!url.isFileURL) return nil;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
    for (AVMetadataItem *item in asset.metadata) {
        if ([item.identifier isEqual:AVMetadataIdentifieriTunesMetadataLyrics] ||
            [item.identifier isEqual:AVMetadataIdentifierID3MetadataUnsynchronizedLyric] ||
            [item.identifier isEqual:AVMetadataIdentifierID3MetadataSynchronizedLyric]) {
            NSString *value = IKLyricString(item.stringValue, IKMaxLyricBytes);
            NSArray *lines = IKParseTimedLyrics(value, duration);
            if (lines.count) return lines;
        }
    }
    return nil;
}

// Copy only the published timing fields. A mutable host dictionary must not change the previous cache key.
static id IKCuePayload(id value, BOOL *ms, NSUInteger depth, id previous) {
    if ([value isKindOfClass:NSString.class]) return [value length] && [value length]<=IKMaxLyricBytes ? [value copy] : nil;
    if ([value isKindOfClass:NSData.class]) return [value length] && [value length]<=IKMaxLyricBytes ? [value copy] : nil;
    if ([value isKindOfClass:NSDictionary.class] && depth<2) {
        NSDictionary *d = value;
        BOOL inherited = *ms;
        if (d[@"timeUnit"]) inherited = [@[@"ms",@"milliseconds",@"millisecond",@YES] containsObject:d[@"timeUnit"]];
        for (NSString *key in @[@"lines",@"timeline",@"lyricsLines",@"lrc",@"qrc",@"yrc",@"lyric",@"lyrics"]) {
            BOOL unit = inherited;
            id inner = IKCuePayload(d[key],&unit,depth+1,previous);
            if (inner) { *ms=unit; return inner; }
        }
        return nil;
    }
    if (![value isKindOfClass:NSArray.class] || ![value count] || [value count]>4000) return nil;
    if (previous && [value isEqual:previous]) return previous;
    static NSSet *columns;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        columns = [NSSet setWithArray:@[@"start",@"startMs",@"time",@"timeMs",@"timestamp",@"timestampMs",@"begin",@"beginMs",
            @"end",@"endMs",@"endTime",@"endTimeMs",@"duration",@"durationMs",@"text",@"lyric",@"line",@"timeUnit",@"clearAfter"]];
    });
    NSMutableArray *rows = [NSMutableArray array];
    NSUInteger size = 0;
    for (NSDictionary *row in value) {
        if (![row isKindOfClass:NSDictionary.class] || [row count]>40) continue;
        NSMutableDictionary *copy = [NSMutableDictionary dictionary];
        for (id key in row) {
            if (![columns containsObject:key]) continue;
            id v = row[key];
            if ([v isKindOfClass:NSNumber.class]) size += 16;
            else if ([v isKindOfClass:NSString.class] && [v length]<=2048) size += [v lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            else continue;
            size += [key length];
            if (size>IKMaxLyricBytes) return nil;
            copy[key] = [v copy];
        }
        if (copy.count) [rows addObject:copy];
    }
    return rows.count ? rows : nil;
}

static NSArray *IKPublishedInputs(NSDictionary *info, NSArray *previous) {
    NSMutableArray *inputs = [NSMutableArray array];
    for (NSArray<NSString *> *path in IKPublishedLyricPaths(info)) {
        NSString *key = [path componentsJoinedByString:@"."];
        id value = info[path.firstObject];
        BOOL ms = NO;
        if (path.count==2) {
            NSDictionary *group = value;
            ms = [@[@"ms",@"millisecond",@"milliseconds",@YES] containsObject:group[@"timeUnit"] ?: @""];
            value = group[path.lastObject];
        }
        id last = nil;
        for (NSArray *entry in previous) {
            if ([entry[0] isEqual:key]) { last = entry[1]; break; }
        }
        id payload = IKCuePayload(value,&ms,0,last);
        if (payload) [inputs addObject:@[key,payload,@(ms)]];
        if (inputs.count==8) break;
    }
    return inputs;
}

static NSArray *IKPlayerLines(NSArray *inputs, NSURL *assetURL, double duration, NSString **source, NSString **field) {
    NSArray *lines = nil;
    for (NSArray *entry in inputs) {
        id value = entry[1];
        if ([value isKindOfClass:NSData.class]) value = IKDecodeLyricText(value);
        BOOL ms = [entry[2] boolValue];
        NSString *text = IKLyricString(value,IKMaxLyricBytes);
        // Some providers publish a JSON object or a JSON array as a string.
        NSScanner *scanner = text ? [NSScanner scannerWithString:text] : nil;
        BOOL jsonArray = [scanner scanString:@"[" intoString:nil] && [scanner scanString:@"{" intoString:nil];
        if (jsonArray || [text hasPrefix:@"{"]) {
            NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
            id json = bytes.length<=IKMaxLyricBytes ? [NSJSONSerialization JSONObjectWithData:bytes options:0 error:nil] : nil;
            value = IKCuePayload(json,&ms,0,nil);
        }
        lines = [value isKindOfClass:NSArray.class] ? IKNormalizeLyricLines(value,ms,duration) : IKParseTimedLyrics(value,duration);
        if (lines.count) {
            *field = entry[0];
            *source = [*field isEqual:MPMediaItemPropertyLyrics] ? @"metadata" : @"publishedField";
            return lines;
        }
    }
    if (assetURL.isFileURL) {
        NSURL *stem = assetURL.URLByDeletingPathExtension;
        for (NSString *ext in @[@IK_PLAYER_FORMAT, @"lrc"]) {
            NSData *d = IKReadLyricFile([stem URLByAppendingPathExtension:ext]);
            NSString *s = d ? IKDecodeLyricText(d) : nil;
            lines = IKParseTimedLyrics(s, duration);
            if (lines.count) { *source = @"sidecar"; return lines; }
        }
        lines = IKAssetLyrics(assetURL, duration);
        if (lines.count) { *source = @"audio"; return lines; }
    }
    *source = @"clock";
    return @[];
}

@interface IKPlayerLyrics : NSObject <AVPlayerItemMetadataOutputPushDelegate>
@property(nonatomic, strong) dispatch_queue_t queue;
@property(nonatomic, weak) AVPlayerItem *candidate;
@property(nonatomic, weak) AVPlayerItem *observedItem;
@property(nonatomic, strong) AVPlayerItemMetadataOutput *output;
@property(nonatomic, copy) NSDictionary *observedTrack;
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, NSDictionary *> *streamCues;
@property(nonatomic) NSUInteger streamRevision;
@property(nonatomic, copy) NSArray *lastInput;
@property(nonatomic, copy) NSDictionary *lastClock;
@property(nonatomic, strong) IKPlaybackClock *metadataClock;
@property(nonatomic, copy) NSString *clockSession;
@property(nonatomic) double lastInfoObservedAt;
- (void)consumeInfo:(NSDictionary *)info bundle:(NSString *)bundle observedAt:(double)observedAt;
@property(nonatomic, strong) IKRecordingTracker *tracker;
@property(nonatomic, copy) NSDictionary *recordingSample, *timelineSample;
@property(nonatomic) NSUInteger timelineRevision;
@property(nonatomic, strong) IKLiveLyricsPublisher *livePublisher;
@property(nonatomic, copy) NSDictionary *liveStatus;
@property(nonatomic) double liveRetryAt, livePublishedAt;
@property(nonatomic, copy) NSDictionary *lyricEvidence;
@property(nonatomic) NSUInteger accessEvents, jumpEvents;
@property(nonatomic, strong) NSURL *file;
@property(nonatomic, strong) dispatch_source_t timer;
@property(nonatomic) BOOL samplePending;
@property(nonatomic, copy) NSString *phase;
// 即时上报和显示字段变化的轨迹（只记编号，不记文字）
@property(nonatomic) BOOL infoHooked;
@property(nonatomic) NSUInteger infoCalls, traceCounter;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *trace;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *traceLabels;
@property(nonatomic, copy) NSArray *traceLast;
@property(nonatomic) double traceOrigin, nativeWrittenAt, optionsCheckedAt;
@property(nonatomic) BOOL nativeDirty;
// 从播放器内部读取整首歌词（实验功能，由悬浮窗写的 options.plist 打开）
@property(atomic) BOOL hostEnabled;
@property(nonatomic, copy) NSString *hostState, *hostType, *hostSession, *hostEvaluatedLyric;
@property(nonatomic, copy) NSDictionary *hostHooks;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary *> *hostCandidates;
@property(nonatomic, copy) NSArray *hostLines;
@property(nonatomic) NSUInteger hostOffers, hostRevision, hostEvaluated, hostChoiceToken, hostAdopted, hostMisses;
@property(nonatomic) double hostSessionAt;
@property(nonatomic) BOOL hostConfirmed, hostEvaluatedWithPosition;
// 这次运行的记录（session.plist）和之前几次的（sessions.plist），用来看播放器是不是在播放中被结束
@property(nonatomic, strong) NSMutableDictionary *session;
@property(nonatomic, copy) NSArray<NSDictionary *> *pastSessions;
@property(atomic, copy) NSDictionary *launchGuard;   // 启动保护这一次的记录（launch-guard.plist）
@property(nonatomic) double sessionWrittenAt;
@end

// 本进程此刻占用的内存（MB），系统按这个数决定要不要结束后台应用
static double IKFootprintMB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return round(info.phys_footprint / 1048576.0);
}

@implementation IKPlayerLyrics
- (void)watchItem:(AVPlayerItem *)item track:(NSDictionary *)track {
    if (self.observedItem == item && (item ? [track[@"playSession"] isEqual:self.observedTrack[@"playSession"]] : !self.output)) return;
    AVPlayerItem *previous = self.observedItem;
    if (self.output && [previous.outputs containsObject:self.output]) [previous removeOutput:self.output];
    self.observedItem = item;
    self.observedTrack = track;
    self.output = nil;
    self.streamCues = nil;
    self.streamRevision++;
    if (!item) return;
    NSArray *identifiers = @[AVMetadataIdentifierID3MetadataSynchronizedLyric,
                             AVMetadataIdentifierID3MetadataUnsynchronizedLyric, AVMetadataIdentifieriTunesMetadataLyrics];
    self.output = [[AVPlayerItemMetadataOutput alloc] initWithIdentifiers:identifiers];
    self.output.advanceIntervalForDelegateInvocation = 0.5;
    [self.output setDelegate:self queue:self.queue];
    [item addOutput:self.output];
    self.streamCues = [NSMutableDictionary dictionary];
}

- (void)metadataOutput:(AVPlayerItemMetadataOutput *)output didOutputTimedMetadataGroups:(NSArray<AVTimedMetadataGroup *> *)groups
   fromPlayerItemTrack:(AVPlayerItemTrack *)itemTrack {
    if (output != self.output) return;
    BOOL changed = NO;
    for (AVTimedMetadataGroup *group in groups) {
        for (AVMetadataItem *tag in group.items) {
            NSString *text = IKLyricString(tag.stringValue, IKMaxLyricBytes);
            if (!text) continue;
            NSArray *rows = IKParseTimedLyrics(text, [self.observedTrack[@"duration"] doubleValue]);
            if (!rows.count) {
                double start = CMTimeGetSeconds(group.timeRange.start);
                if (!isfinite(start) || start < 0 || text.length > 2048) continue;
                double length = CMTimeGetSeconds(group.timeRange.duration);
                rows = @[@{@"start":@(start), @"duration":@(isfinite(length) && length>0 ? length : 0), @"text":text}];
            }
            for (NSDictionary *row in rows) {
                NSNumber *key = row[@"start"];
                if (!self.streamCues[key] && self.streamCues.count >= 4000) continue;
                if (![self.streamCues[key] isEqual:row]) { self.streamCues[key] = row; changed = YES; }
            }
        }
    }
    if (changed) { self.streamRevision++; [self publish]; }
}

- (BOOL)writeInfo:(NSDictionary *)info bundle:(NSString *)bundle {
    NSDictionary *track = IKReportedTrack(info[MPNowPlayingInfoPropertyExternalContentIdentifier],
        info[MPMediaItemPropertyPersistentID], info[MPMediaItemPropertyTitle], info[MPMediaItemPropertyArtist],
        info[MPMediaItemPropertyPlaybackDuration], [info[MPNowPlayingInfoPropertyIsLiveStream] isEqual:@YES]);
    if (!self.tracker) self.tracker = [IKRecordingTracker new];
    if (!track && info.count && self.tracker.recording) track = @{};
    [self.tracker observe:track album:IKLyricString(info[MPMediaItemPropertyAlbumTitle],512)
               queueIndex:info[MPNowPlayingInfoPropertyPlaybackQueueIndex]
                 position:info[MPNowPlayingInfoPropertyElapsedPlaybackTime] bundle:bundle];
    track = self.tracker.recording;
    self.recordingSample = [self.tracker snapshotAtUptime:NSProcessInfo.processInfo.systemUptime wall:NSDate.date.timeIntervalSince1970];
    id candidate = info[MPNowPlayingInfoPropertyAssetURL] ?: info[MPMediaItemPropertyAssetURL];
    NSURL *assetURL = [candidate isKindOfClass:NSURL.class] ? candidate : nil;
    AVPlayerItem *item = self.candidate;
    AVURLAsset *asset = [item.asset isKindOfClass:AVURLAsset.class] ? (AVURLAsset *)item.asset : nil;
    // Players may prepare multiple items. Accept events only from the asset actually published as playing.
    if (item && assetURL && [asset.URL isEqual:assetURL] && track) [self watchItem:item track:track];
    else if (![self.observedItem.asset isKindOfClass:AVURLAsset.class] ||
             ![((AVURLAsset *)self.observedItem.asset).URL isEqual:assetURL] || !IKSameRecording(track,self.observedTrack))
        [self watchItem:nil track:nil];
    NSURL *url = assetURL.isFileURL ? assetURL : nil;
    NSArray *published = track ? IKPublishedInputs(info,self.lastInput[1]) : @[];
    [self evaluateHostTimeline:track position:info[MPNowPlayingInfoPropertyElapsedPlaybackTime]];
    NSArray *input = @[track ?: @{}, published, url ?: NSNull.null, @(self.streamRevision), @(self.hostChoiceToken)];
    if ([self.lastInput isEqual:input]) return NO;
    NSString *source = @"idle", *field = nil;
    double duration = [track[@"duration"] doubleValue];
    NSArray *lines = track ? IKPlayerLines(published,url,duration,&source,&field) : @[];
    if (!lines.count && self.streamCues.count) {
        lines = IKNormalizeLyricLines(self.streamCues.allValues, NO, duration);
        if (lines.count) source = @"timedAudio";
    }
    if (!lines.count && track && self.hostLines.count) {
        lines = self.hostLines;
        source = @"hostModel";
        field = IKMetadataSymbol(self.hostType) ? self.hostType : nil;
    }
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionaryWithDictionary:track ?: @{}];
    snapshot[@"schema"] = @2;
    snapshot[@"bundleID"] = bundle;
    snapshot[@"active"] = @(track != nil);
    snapshot[@"revision"] = @(++self.timelineRevision);
    snapshot[@"source"] = source;
    snapshot[@"lines"] = lines;
    if (field) snapshot[@"sourceKey"] = field;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!data.length || data.length > IKMaxLyricBytes) {
        snapshot[@"lines"] = @[];
        snapshot[@"source"] = @"oversized";
        [snapshot removeObjectForKey:@"sourceKey"];
    }
    self.timelineSample = snapshot;
    self.lyricEvidence = @{@"source":snapshot[@"source"], @"key":snapshot[@"sourceKey"] ?: @"", @"lines":@([snapshot[@"lines"] count])};
    self.lastInput = input;
    return YES;
}

- (void)publishClockForBundle:(NSString *)bundle info:(NSDictionary *)info observedAt:(double)observedAt {
    NSDictionary *track = self.tracker.recording;
    NSString *session = track[@"playSession"];
    if (self.clockSession != session && ![self.clockSession isEqualToString:session]) {
        self.clockSession = session;
        self.metadataClock = nil;
    }
    double uptime = NSProcessInfo.processInfo.systemUptime;
    NSDate *now = NSDate.date;
    NSNumber *elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime];
    id rateValue = info[MPNowPlayingInfoPropertyPlaybackRate];
    double publishedRate = [rateValue isKindOfClass:NSNumber.class] ? [rateValue doubleValue] : NAN;
    BOOL validRate = isfinite(publishedRate) && publishedRate >= 0 && publishedRate <= 8;
    double duration = [track[@"duration"] doubleValue];
    BOOL validElapsed = [elapsed isKindOfClass:NSNumber.class] && isfinite(elapsed.doubleValue) &&
        elapsed.doubleValue >= 0 && (duration <= 0 || elapsed.doubleValue <= duration + 2);

    // An MPNowPlayingInfo snapshot can repeat the last position or omit it during pause/resume.
    // Keep that anchor within one session, including when an AVPlayerItem is available.
    if (session && (validElapsed || validRate) && (self.metadataClock || (validElapsed && validRate))) {
        BOOL continuing = self.metadataClock != nil;
        if (!continuing) self.metadataClock = [IKPlaybackClock new];
        double speed = validRate ? publishedRate : self.metadataClock.speed;
        [self.metadataClock updatePosition:validElapsed ? elapsed : nil stamp:nil playing:speed > 0
                                      rate:speed sameTrack:continuing wall:now uptime:observedAt];
    }
    AVPlayerItem *item = self.observedItem;
    CMTimebaseRef timebase = item.timebase;
    double position = NAN, rate = NAN;
    NSString *source = nil;
    if (timebase && session && [self.observedTrack[@"playSession"] isEqual:session]) {
        position = CMTimeGetSeconds(item.currentTime);
        rate = CMTimebaseGetEffectiveRate(timebase);
        if (isfinite(position) && position >= 0 && isfinite(rate) && rate >= 0 && rate <= 8) source = @"item";
    }
    if (!source && self.metadataClock && (validElapsed || validRate)) {
        position = [self.metadataClock positionAt:uptime];
        rate = self.metadataClock.speed;
        source = @"metadata";
    }
    if (!source) {
        self.lastClock = nil;
        return;
    }
    if (duration > 0) position = MIN(duration, position);
    NSDictionary *last = self.lastClock;
    double dt = uptime - [last[@"uptime"] doubleValue];
    double predicted = [last[@"position"] doubleValue] + dt*[last[@"rate"] doubleValue];
    if ([last[@"playSession"] isEqual:session] && [last[@"clockSource"] isEqual:source] &&
        dt < 4 && fabs(rate-[last[@"rate"] doubleValue]) < 0.001 &&
        fabs(position-predicted) < 0.035) return;
    NSMutableDictionary *sample = [track mutableCopy];
    [sample addEntriesFromDictionary:@{@"bundleID":bundle, @"clockSource":source, @"position":@(position), @"rate":@(rate),
                                       @"uptime":@(uptime), @"wall":@(now.timeIntervalSince1970)}];
    self.lastClock = sample;
}

- (void)recordLiveStatus:(NSDictionary *)status {
    if (!status || [status isEqual:self.liveStatus]) return;
    self.liveStatus = status;
    self.nativeDirty = YES;
    self.nativeWrittenAt = 0;
}

- (void)publishLivePlayback:(BOOL)changed {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!self.livePublisher && self.file && now >= self.liveRetryAt) {
        self.liveRetryAt = now + 5;
        NSDictionary *status = nil;
        self.livePublisher = [[IKLiveLyricsPublisher alloc] initWithDirectory:self.file.URLByDeletingLastPathComponent
                                                                    readerUID:geteuid() status:&status];
        [self recordLiveStatus:status];
    }
    if (!self.livePublisher || (!changed && now - self.livePublishedAt < 4)) return;
    NSDictionary *packet = @{@"recording":self.recordingSample ?: @{}, @"timeline":self.timelineSample ?: @{}, @"clock":self.lastClock ?: @{}};
    if ([self.livePublisher publishSnapshot:packet]) {
        if (![self.liveStatus[@"stage"] isEqual:@"ready"]) [self recordLiveStatus:@{@"stage":@"ready", @"errno":@0}];
        self.livePublishedAt = now;
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(IKLyricsChangedDarwin), NULL, NULL, true);
    } else [self recordLiveStatus:@{@"stage":@"publish", @"errno":@(EMSGSIZE)}];
}

- (void)recordPhase:(NSString *)phase bundle:(NSString *)bundle {
    self.phase = IKRecordPlaybackPhase(self.file.URLByDeletingLastPathComponent, bundle, self.phase, phase);
}

#pragma mark 即时上报与轨迹

// 在播放器调用 setNowPlayingInfo: 的线程上：只做一次浅拷贝，其余放到自己的队列
- (void)hostPublished:(id)info {
    double uptime = NSProcessInfo.processInfo.systemUptime;
    id copy = [info isKindOfClass:NSDictionary.class] ? [info copy] : nil;
    dispatch_queue_t queue = self.queue;
    if (!queue) return;
    dispatch_async(queue, ^{
        self.infoCalls++;
        [self traceInfo:copy uptime:uptime];
        [self consumeInfo:copy bundle:self.hostBundleID observedAt:uptime];
    });
}

// 测试里换成测试用的包名
- (NSString *)hostBundleID { return NSBundle.mainBundle.bundleIdentifier; }

// 标题、歌手、专辑三个显示字段每变一次记一条：相对时间、当时的进度、三个字段各自的编号（同样的文字同一个编号）。
// 用来看清播放器是怎么滚动车载歌词的，例如歌手一栏是不是总比标题慢一句
- (void)traceInfo:(NSDictionary *)info uptime:(double)uptime {
    if (!self.trace) {
        self.trace = [NSMutableArray array];
        self.traceLabels = [NSMutableDictionary dictionary];
        self.traceOrigin = uptime;
    }
    NSMutableArray *labels = [NSMutableArray array];
    for (NSString *key in @[MPMediaItemPropertyTitle, MPMediaItemPropertyArtist, MPMediaItemPropertyAlbumTitle]) {
        NSString *text = IKLyricString(info[key], 512);
        NSNumber *label = text.length ? self.traceLabels[text] : @0;
        if (!label) {
            if (self.traceLabels.count >= 400) [self.traceLabels removeAllObjects];
            label = @(self.traceCounter++ % 999 + 1);
            self.traceLabels[text] = label;
        }
        [labels addObject:label];
    }
    if ([labels isEqual:self.traceLast]) return;
    self.traceLast = labels;
    id elapsed = info[MPNowPlayingInfoPropertyElapsedPlaybackTime], rate = info[MPNowPlayingInfoPropertyPlaybackRate];
    double position = [elapsed isKindOfClass:NSNumber.class] && isfinite([elapsed doubleValue]) ? [elapsed doubleValue] : -1;
    double speed = [rate isKindOfClass:NSNumber.class] && isfinite([rate doubleValue]) ? [rate doubleValue] : -1;
    [self.trace addObject:@{@"t":@(uptime - self.traceOrigin), @"pos":@(position), @"rate":@(speed), @"f":labels}];
    if (self.trace.count > 40) [self.trace removeObjectAtIndex:0];
    self.nativeDirty = YES;
}

- (void)writeNativeStatus:(NSString *)bundle {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!self.nativeDirty || !bundle.length || (self.nativeWrittenAt && now - self.nativeWrittenAt < 2)) return;
    NSDictionary *hooks = self.hostHooks ?: @{};
    NSDictionary *host = @{@"state":self.hostState ?: @"off", @"classes":hooks[@"classes"] ?: @0, @"hooks":hooks[@"hooks"] ?: @0,
        @"names":hooks[@"names"] ?: @[], @"offers":@(MIN(self.hostOffers,999999)), @"candidates":@(self.hostCandidates.count),
        @"adopted":@(MIN(self.hostAdopted,999999)), @"confirmed":@(self.hostConfirmed), @"type":self.hostType ?: @""};
    NSDictionary *packet = @{@"schema":@1, @"bundleID":bundle, @"build":@IK_PLUGIN_BUILD, @"uptime":@(now),
        @"wall":@(NSDate.date.timeIntervalSince1970), @"infoHook":@(self.infoHooked), @"infoCalls":@(MIN(self.infoCalls,999999)),
        @"host":host, @"trace":[self.trace copy] ?: @[], @"mb":@(IKFootprintMB()), @"sessions":self.pastSessions ?: @[],
        @"transport":self.liveStatus ?: @{@"stage":@"waiting", @"errno":@0}};
    NSURL *file = [self.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:IKNativeSyncName];
    if ([packet writeToURL:file atomically:YES]) {
        self.nativeDirty = NO;
        self.nativeWrittenAt = now;
    }
}

#pragma mark 从播放器内部读取整首歌词（实验）

- (void)setHostState:(NSString *)state {
    if (_hostState != state && ![_hostState isEqual:state]) self.nativeDirty = YES;
    _hostState = [state copy];
}

- (NSURL *)guardFile {
    return [self.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"host-model.plist"];
}

// kills（装着钩子时连续几次播放中被结束）跟着同一个开关编号和插件版本走，换了就清零
- (void)writeGuard:(NSString *)state epoch:(id)epoch {
    NSDictionary *old = [NSDictionary dictionaryWithContentsOfURL:self.guardFile];
    BOOL same = [old[@"epoch"] isEqual:epoch ?: @0] && [old[@"build"] isEqual:@IK_PLUGIN_BUILD];
    id kills = same && [old[@"kills"] isKindOfClass:NSNumber.class] ? old[@"kills"] : @0;
    [@{@"state":state, @"build":@IK_PLUGIN_BUILD, @"epoch":epoch ?: @0, @"kills":kills, @"wall":@(NSDate.date.timeIntervalSince1970)}
        writeToURL:self.guardFile atomically:YES];
}

#pragma mark 启动保护

- (NSURL *)launchGuardFile { return [self.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"launch-guard.plist"]; }

// 读上一次的记录、写下这一次的（见 IKLaunchGuardNext）。只用到目录、一次读和一次写。记不下来返回 nil：不做保护，照常工作
static NSDictionary *IKLaunchGuardBegin(NSURL *directory) {
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *file = [directory URLByAppendingPathComponent:@"launch-guard.plist"];
    NSDictionary *next = IKLaunchGuardNext([NSDictionary dictionaryWithContentsOfURL:file], @IK_PLUGIN_BUILD, NSDate.date.timeIntervalSince1970);
    return [next writeToURL:file atomically:YES] ? next : nil;
}

// 返回 NO：这一次插件什么都不做
- (BOOL)beginLaunchGuard {
    self.launchGuard = IKLaunchGuardBegin(self.file.URLByDeletingLastPathComponent);
    return ![self.launchGuard[@"state"] isEqual:@"safe"];
}

// 只能按一次运行的先后往下走：init → loaded → starting ⇄ left → stable。别的改法一律不理（safe 和 stable 不再变）
- (void)markLaunch:(NSString *)state {
    static NSDictionary<NSString *, NSArray<NSString *> *> *comesFrom;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        comesFrom = @{@"loaded":@[@"init"], @"starting":@[@"loaded", @"left"], @"left":@[@"starting"], @"stable":@[@"starting", @"left"]};
    });
    @synchronized (self) {
        NSDictionary *old = self.launchGuard;
        if (!old || ![comesFrom[state] containsObject:old[@"state"] ?: @""]) return;
        NSMutableDictionary *next = [old mutableCopy];
        next[@"state"] = state;
        if ([state isEqual:@"stable"]) next[@"streak"] = @0;   // 只有活过观察期才清零
        next[@"wall"] = @(NSDate.date.timeIntervalSince1970);
        [next writeToURL:self.launchGuardFile atomically:YES];
        self.launchGuard = next;
    }
}

#pragma mark 运行记录

- (NSURL *)sessionFile { return [self.file.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"session.plist"]; }

// 加载时调用一次（同步）：把上一次运行的记录归档，装着钩子时播放中被结束就给保护记录的 kills 加一，否则清零；再开始这一次的记录
- (void)beginSession {
    NSURL *directory = self.file.URLByDeletingLastPathComponent;
    [NSFileManager.defaultManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *previous = [NSDictionary dictionaryWithContentsOfURL:self.sessionFile];
    NSURL *historyFile = [directory URLByAppendingPathComponent:@"sessions.plist"];
    NSMutableArray *history = [[NSArray arrayWithContentsOfURL:historyFile] mutableCopy] ?: [NSMutableArray array];
    if ([previous isKindOfClass:NSDictionary.class] && ![previous[@"pid"] isEqual:@(getpid())]) {
        [history addObject:previous];
        while (history.count > 5) [history removeObjectAtIndex:0];
        [history writeToURL:historyFile atomically:YES];
        NSMutableDictionary *guard = [[NSDictionary dictionaryWithContentsOfURL:self.guardFile] mutableCopy];
        if (guard) {
            BOOL killed = IKSessionEndedWhilePlaying(previous) && [previous[@"hooks"] isEqual:@YES];
            guard[@"kills"] = killed ? @([guard[@"kills"] integerValue] + 1) : @0;
            [guard writeToURL:self.guardFile atomically:YES];
        }
    }
    self.pastSessions = history;
    double wall = NSDate.date.timeIntervalSince1970;
    self.session = [@{@"pid":@(getpid()), @"started":@(wall), @"wall":@(wall), @"lived":@0, @"state":@"launch",
                      @"rate":@0, @"mb":@(IKFootprintMB()), @"hooks":@NO, @"clean":@NO} mutableCopy];
    [self.session writeToURL:self.sessionFile atomically:YES];
    self.sessionWrittenAt = NSProcessInfo.processInfo.systemUptime;
}

// 有变化（前后台、播放 / 暂停、钩子）时马上写，否则 10 秒一次
- (void)beatSession:(NSDictionary *)info state:(NSString *)state clean:(BOOL)clean {
    NSMutableDictionary *s = self.session;
    if (!s) return;
    double now = NSProcessInfo.processInfo.systemUptime, wall = NSDate.date.timeIntervalSince1970;
    BOOL changed = clean;
    if (state && ![s[@"state"] isEqual:state]) { s[@"state"] = state; changed = YES; }
    if (info) {
        id rate = info[MPNowPlayingInfoPropertyPlaybackRate];
        NSNumber *value = @([rate isKindOfClass:NSNumber.class] && isfinite([rate doubleValue]) ? [rate doubleValue] : 0);
        if (![s[@"rate"] isEqual:value]) { s[@"rate"] = value; changed = YES; }
    }
    NSNumber *hooks = @(self.hostHooks != nil && self.hostEnabled);
    if (![s[@"hooks"] isEqual:hooks]) { s[@"hooks"] = hooks; changed = YES; }
    if (!changed && now - self.sessionWrittenAt < 10) return;
    if (clean) s[@"clean"] = @YES;
    s[@"wall"] = @(wall);
    s[@"lived"] = @(round(wall - [s[@"started"] doubleValue]));
    s[@"mb"] = @(IKFootprintMB());
    [s writeToURL:self.sessionFile atomically:YES];
    self.sessionWrittenAt = now;
    self.nativeDirty = YES;
}

// 每 5 秒看一次悬浮窗写进来的开关。第一次打开时先写下“正在探测”的保护记录再装钩子；
// 下次启动发现记录还停在“正在探测”，说明上次没活过观察期，这个功能就此停用，直到用户重新打开开关
- (void)refreshHostOptions {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (self.optionsCheckedAt && now - self.optionsCheckedAt < 5) return;
    self.optionsCheckedAt = now;
    NSURL *directory = self.file.URLByDeletingLastPathComponent;
    NSDictionary *options = [NSDictionary dictionaryWithContentsOfURL:[directory URLByAppendingPathComponent:@"options.plist"]];
    BOOL wanted = [options isKindOfClass:NSDictionary.class] && [options[@"hostModel"] isEqual:@YES];
    if (self.hostHooks) { // 钩子装上就拿不下来，关掉开关后只是不再看送来的对象
        if ([self.hostState hasPrefix:@"disabled"]) return;
        self.hostEnabled = wanted;
        if (!wanted) self.hostState = @"paused";
        else if ([self.hostState isEqual:@"paused"]) self.hostState = @"armed";
        return;
    }
    if (!wanted) { self.hostState = @"off"; return; }
    NSDictionary *guard = [NSDictionary dictionaryWithContentsOfURL:[directory URLByAppendingPathComponent:@"host-model.plist"]];
    id epoch = [options[@"epoch"] isKindOfClass:NSNumber.class] ? options[@"epoch"] : @0;
    if ([IKHostModelDecision(options, guard, @IK_PLUGIN_BUILD) isEqual:@"disabled"]) {
        if (![guard[@"state"] isEqual:@"disabled"]) [self writeGuard:@"disabled" epoch:epoch];
        self.hostState = [guard[@"kills"] integerValue] >= 2 ? @"disabled-kills" : @"disabled";
        return;
    }
    [self writeGuard:@"probing" epoch:epoch];
    NSDictionary *written = [NSDictionary dictionaryWithContentsOfURL:[directory URLByAppendingPathComponent:@"host-model.plist"]];
    if (![written[@"state"] isEqual:@"probing"]) { self.hostState = @"unwritable"; return; } // 记不下保护记录就不探测
    self.hostState = @"probing";
    self.hostCandidates = [NSMutableArray array];
    __weak typeof(self) weak = self;
    self.hostHooks = IKInstallHostLyricHooks(self.hostImagePrefix, ^(id text, NSString *source) { [weak hostOffered:text source:source]; });
    self.hostEnabled = YES;
    void (^survived)(void) = ^{
        typeof(self) me = weak;
        if (![me.hostState isEqual:@"probing"]) return;
        [me writeGuard:@"armed" epoch:epoch];
        me.hostState = @"armed";
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), self.queue, survived);
    // 正常退到后台、被用户划掉都不算崩溃
    for (NSString *name in @[@"UIApplicationWillResignActiveNotification", @"UIApplicationWillTerminateNotification"]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            typeof(self) me = weak;
            if (me.queue) dispatch_async(me.queue, survived);
        }];
    }
}

// 默认只看播放器自己的应用包；测试里换成测试程序所在的目录
- (NSString *)hostImagePrefix { return NSBundle.mainBundle.bundlePath; }

// 在播放器自己的线程上（刚调完原方法）：只做限流和一次拷贝，解析放到插件自己的低优先级队列。
// 限流：同一个对象 3 秒内只收一次，10 秒内最多 20 次，排队等解析的最多 2 份
- (void)hostOffered:(id)text source:(NSString *)source {
    dispatch_queue_t queue = self.queue;
    if (!self.hostEnabled || !text || !queue) return;
    @try {
        static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
        static void *recent[8];
        static double recentAt[8], windowStart;
        static int cursor, windowCount, pending;
        double now = NSProcessInfo.processInfo.systemUptime;
        BOOL skip = NO;
        os_unfair_lock_lock(&lock);
        for (int i = 0; i < 8; i++) if (recent[i] == (__bridge void *)text && now - recentAt[i] < 3) skip = YES;
        if (now - windowStart > 10) { windowStart = now; windowCount = 0; }
        if (!skip && (++windowCount > 20 || pending >= 2)) skip = YES;
        if (!skip) { recent[cursor] = (__bridge void *)text; recentAt[cursor] = now; cursor = (cursor + 1) % 8; pending++; }
        os_unfair_lock_unlock(&lock);
        if (skip) return;
        id copy = [text copy];
        dispatch_async(queue, ^{
            os_unfair_lock_lock(&lock);
            pending--;
            os_unfair_lock_unlock(&lock);
            NSDictionary *candidate = IKHostLyricCandidate(copy);
            self.hostOffers++;
            self.nativeDirty = YES;
            if (!candidate) return;
            NSMutableDictionary *entry = [candidate mutableCopy];
            entry[@"uptime"] = @(now);
            if (IKMetadataSymbol(source)) entry[@"type"] = source;
            NSUInteger same = [self.hostCandidates indexOfObjectPassingTest:^BOOL(NSDictionary *c, NSUInteger i, BOOL *stop) {
                return [c[@"payload"] isEqual:candidate[@"payload"]];
            }];
            if (same != NSNotFound) {
                entry[@"session"] = self.hostCandidates[same][@"session"];
                [self.hostCandidates removeObjectAtIndex:same];
            }
            [self.hostCandidates insertObject:entry atIndex:0];
            while (self.hostCandidates.count > 3) [self.hostCandidates removeLastObject];
            self.hostRevision++;
            [self publish];
        });
    } @catch (__unused NSException *e) {}
}

// 预加载的时间轴需要与当前句及附近的播放位置一致，才可以归到新曲目。
static BOOL IKPrefetchMatches(NSArray<NSDictionary *> *lines, NSString *lyric, double position) {
    double low = MAX(0, position - 2), high = position + 2;
    NSUInteger first = IKCurrentLyricIndex(lines, low);
    if (first == NSNotFound) first = IKNextLyricIndex(lines, low);
    NSUInteger limit = IKNextLyricIndex(lines, high);
    if (first >= limit) return NO;
    return IKTimelineContainsLyric([lines subarrayWithRange:NSMakeRange(first, limit-first)], lyric);
}

- (void)evaluateHostTimeline:(NSDictionary *)track position:(NSNumber *)position {
    if (!self.hostCandidates) return;
    NSString *session = track[@"playSession"] ?: @"";
    if (![session isEqual:self.hostSession ?: @""]) {
        self.hostSession = session;
        self.hostSessionAt = NSProcessInfo.processInfo.systemUptime;
        self.hostConfirmed = NO;
        self.hostMisses = 0;
        self.hostEvaluated = NSNotFound;
        if (self.hostLines) { self.hostLines = nil; self.hostChoiceToken++; }
    }
    if (!track || !self.hostEnabled) {
        if (self.hostLines) { self.hostLines = nil; self.hostChoiceToken++; }
        return;
    }
    NSString *car = self.tracker.carLyric ?: @"";
    BOOL hasPosition = [position isKindOfClass:NSNumber.class] && isfinite(position.doubleValue) && position.doubleValue >= 0;
    if (self.hostEvaluated == self.hostRevision && [car isEqual:self.hostEvaluatedLyric ?: @""] &&
        (!hasPosition || self.hostEvaluatedWithPosition)) return;
    BOOL newLyric = ![car isEqual:self.hostEvaluatedLyric ?: @""];
    self.hostEvaluated = self.hostRevision;
    self.hostEvaluatedLyric = car;
    self.hostEvaluatedWithPosition = hasPosition;
    double duration = [track[@"duration"] doubleValue];
    NSArray *chosen = nil;
    NSMutableDictionary *selected = nil;
    BOOL confirmed = NO, hasWords = NO;
    for (NSMutableDictionary *candidate in self.hostCandidates) {
        NSString *owner = candidate[@"session"];
        if (owner && ![owner isEqual:session]) continue;
        double received = [candidate[@"uptime"] doubleValue];
        BOOL prefetch = !owner && received < self.hostSessionAt;
        if (prefetch && (!car.length || !hasPosition || received < self.hostSessionAt - 20)) continue;
        NSArray *lines = IKResolveHostCandidate(candidate, duration);
        if (!lines) continue;
        BOOL match = car.length && (prefetch ? IKPrefetchMatches(lines, car, position.doubleValue) :
                                    IKTimelineContainsLyric(lines, car));
        if (car.length && !match) continue;
        if (match) candidate[@"session"] = session;
        // 确认候选属于本曲后，再在同曲的版本中优先选带字时间的那份。
        BOOL words = IKKaraokeLineCount(lines) > 0;
        if (!selected || (words && !hasWords)) {
            selected = candidate;
            chosen = lines;
            confirmed = match;
            hasWords = words;
        }
    }
    if (!chosen && car.length && self.hostLines && !self.hostConfirmed) {
        // 还没核对过的那份对不上刚出现的车载歌词：连着两句都对不上才放弃（车载歌词偶尔会夹一句不在歌词里的提示）
        if (newLyric) self.hostMisses++;
        if (self.hostMisses < 2) return;
    }
    if (!chosen && self.hostConfirmed) return; // 核对过的不因为某一句对不上就丢
    if (selected) {
        selected[@"session"] = session;
        self.hostMisses = 0;
    }
    if (chosen != self.hostLines && ![chosen isEqual:self.hostLines]) {
        self.hostLines = chosen;
        self.hostType = selected[@"type"];
        self.hostChoiceToken++;
        if (chosen) self.hostAdopted++;
        self.nativeDirty = YES;
    }
    if (selected && self.hostConfirmed != confirmed) {
        self.hostConfirmed = confirmed;
        self.nativeDirty = YES;
    }
}

- (void)consumeInfo:(NSDictionary *)info bundle:(NSString *)bundle observedAt:(double)observedAt {
    if (info && ![info isKindOfClass:NSDictionary.class]) {
        [self recordPhase:@"invalid-metadata" bundle:bundle];
        return;
    }
    if (observedAt < self.lastInfoObservedAt) return;
    self.lastInfoObservedAt = observedAt;
    @try {
        [self refreshHostOptions];
        NSDictionary *previousRecording = self.recordingSample;
        NSDictionary *previousClock = self.lastClock;
        BOOL timelineChanged = [self writeInfo:info bundle:bundle];
        [self publishClockForBundle:bundle info:info observedAt:observedAt];
        BOOL lineChanged = ![(previousRecording[@"observed"] ?: @"") isEqual:(self.recordingSample[@"observed"] ?: @"")];
        [self publishLivePlayback:(timelineChanged || lineChanged || previousClock != self.lastClock)];
        IKWritePlaybackSignals(self.file.URLByDeletingLastPathComponent,bundle,info,self.accessEvents,self.jumpEvents,self.lyricEvidence);
        [self recordPhase:info.count ? @"sampling" : @"idle" bundle:bundle];
        [self beatSession:info ?: @{} state:nil clean:NO];
        [self writeNativeStatus:bundle];
    } @catch (__unused NSException *exception) {
        [self recordPhase:@"sample-error" bundle:bundle];
    }
}

// The timer and AV callbacks share the serial queue. Take one snapshot at a time on the main queue.
- (void)publish {
    if (self.samplePending) return;
    self.samplePending = YES;
    IKReadPlaybackInfo(self.queue, ^(NSDictionary *info, NSString *issue, double observedAt) {
        self.samplePending = NO;
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        if (issue) [self recordPhase:issue bundle:bundle];
        else [self consumeInfo:info bundle:bundle observedAt:observedAt];
    });
}

- (void)start {
    if (self.timer) return;
    // 启动保护：先记下“开始工作”，下面任何一步把播放器带崩，下次启动都看得到；只有活过 10 秒才算稳定
    [self markLaunch:@"starting"];
    // 低优先级：插件的活不和播放器的解码、界面抢
    dispatch_queue_t q = dispatch_queue_create("com.ycldd.player.lyrics",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    self.queue = q;
    __weak typeof(self) weakGuard = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), q, ^{ [weakGuard markLaunch:@"stable"]; });
    for (NSNotificationName name in @[AVPlayerItemNewAccessLogEntryNotification, AVPlayerItemTimeJumpedNotification]) {
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (![note.object isKindOfClass:AVPlayerItem.class]) return;
            dispatch_async(q, ^{
                if ([note.name isEqual:AVPlayerItemTimeJumpedNotification]) self.jumpEvents++;
                else self.accessEvents++;
                self.candidate = note.object;
                [self publish];
            });
        }];
    }
    __weak typeof(self) weak = self;
    self.infoHooked = IKHookNowPlayingInfo(^(id info) { [weak hostPublished:info]; });
    self.nativeDirty = YES;
    NSDictionary *states = @{@"UIApplicationDidEnterBackgroundNotification":@"background",
                             @"UIApplicationWillEnterForegroundNotification":@"foreground",
                             @"UIApplicationWillTerminateNotification":@"terminated"};
    for (NSString *name in states) {
        NSString *state = states[name];
        [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            typeof(self) me = weak;
            BOOL clean = [state isEqual:@"terminated"];
            dispatch_queue_t queue = me.queue;
            if (!queue) return;
            // 观察期内退到后台、被用户关掉：不算“很快就没了”，但也不算活过了观察期（不清零）；回到前台接着观察
            [me markLaunch:[state isEqual:@"foreground"] ? @"starting" : @"left"];
            // 退出通知之后进程随时会没，等它写完再返回。插件的队列从不同步等主线程，这里不会互相卡住
            if (clean) dispatch_sync(queue, ^{ [me beatSession:nil state:state clean:YES]; });
            else dispatch_async(queue, ^{ [me beatSession:nil state:state clean:NO]; });
        }];
    }
    // 接上即时上报以后，播放器一更新就会收到，轮询只是兜底：5 秒一次，少唤醒播放器的主线程
    uint64_t interval = self.infoHooked ? 5 * NSEC_PER_SEC : NSEC_PER_SEC / 2;
    self.timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, q);
    dispatch_source_set_timer(self.timer, DISPATCH_TIME_NOW, interval, interval / 5);
    dispatch_source_set_event_handler(self.timer, ^{ @autoreleasepool { [self publish]; } });
    dispatch_resume(self.timer);
}
@end

__attribute__((constructor)) static void IKStartLyrics(void) {
    // 启动记录在加载时就同步写下：以前放在主队列里异步写，播放器启动途中被杀掉或主线程迟迟不空时，
    // 悬浮窗就读不到任何记录，分不清是“没注入”还是“注入了但没跑到”
    static IKPlayerLyrics *player;
    @try {
        NSString *bid = NSBundle.mainBundle.bundleIdentifier;
        if (!bid.length || [bid caseInsensitiveCompare:@IK_PLAYER_BUNDLE] != NSOrderedSame) return;
        NSURL *library = [NSFileManager.defaultManager URLsForDirectory:NSLibraryDirectory inDomains:NSUserDomainMask].firstObject;
        if (!library) return;
        NSURL *directory = [NSURL fileURLWithPath:IKDataPathInLibrary(library.path) isDirectory:YES];
        NSURL *file = [directory URLByAppendingPathComponent:@"lyrics.plist"];
        // 启动保护是插件加载后做的第一件事，排在建对象、清旧文件、写运行记录之前：这些步骤里出事，下次启动也看得到（审查 #313）。
        // 前两次都是加载途中或开始工作后很快就没了：这一次只留一条阶段记录，其余什么都不做
        NSDictionary *launch = IKLaunchGuardBegin(directory);
        if ([launch[@"state"] isEqual:@"safe"]) {
            IKRecordPlaybackPhase(directory, bid, nil, @"safe-mode");
            return;
        }
        player = [IKPlayerLyrics new];
        player.file = file;
        player.launchGuard = launch;
        // Remove old automatic snapshots in the player's own directory on upgrade.
        for (NSString *name in @[@"lyrics.plist", @"recording.plist", @"clock.plist"]) {
            NSURL *old = [directory URLByAppendingPathComponent:name];
            NSNumber *regular = nil;
            if ([old getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] && regular.boolValue)
                [NSFileManager.defaultManager removeItemAtURL:old error:nil];
        }
        [player recordPhase:@"loaded" bundle:bid];
        [player beginSession];
        [player markLaunch:@"loaded"];   // 构造函数里的工作做完了，等播放器到前台
    } @catch (__unused NSException *e) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        IKWhenPlayerIsActive(^{ [player start]; });
    });
}
