#import <fcntl.h>
#import <errno.h>
#import <unistd.h>
#import "IKMusicCenter.h"
#import "MediaRemote.h"
#import "IKPlaybackDiagnostic.h"
#import "IKPrefs.h"
#import "IKNetLyrics.h"
#import "IKQQMusicLink.h"
#import "IKNeteaseLink.h"
#import "NLSProtocol.h"
#import "QLSClient.h"
#import "QLSProtocol.h"
#import "QMLPublishedLine.h"
#import <objc/message.h>
#import <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

NSString *const IKMusicDidChangeNotification = @"IKMusicDidChangeNotification";

static double IKNumber(id value) {
    if (![value isKindOfClass:NSNumber.class] && ![value isKindOfClass:NSString.class]) return 0;
    double n = [value doubleValue];
    return isfinite(n) ? n : 0;
}

typedef NS_ENUM(NSInteger, IKLinkPlayer) { IKLinkNone, IKLinkQQ, IKLinkNetease };

static IKLinkPlayer IKLinkPlayerFor(NSString *bid) {
    if ([bid.lowercaseString isEqual:@"com.tencent.qqmusic"]) return IKLinkQQ;
    if ([bid.lowercaseString isEqual:@"com.netease.cloudmusic"]) return IKLinkNetease;
    return IKLinkNone;
}

static BOOL IKLinkMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bid) {
    return IKLinkPlayerFor(bid) == IKLinkNetease ? IKNeteaseMatchesTrack(snapshot,track,bid)
                                                 : IKQQMusicMatchesTrack(snapshot,track,bid);
}

static NSArray *IKLinkDocumentKey(IKLinkPlayer player, NSDictionary *snapshot) {
    return player == IKLinkNetease ? IKNeteaseDocumentKey(snapshot) : IKQQMusicDocumentKey(snapshot);
}

static NSDictionary *IKLinkTimeline(IKLinkPlayer player, NSDictionary *snapshot) {
    return player == IKLinkNetease ? IKNeteaseTimeline(snapshot) : IKQQMusicTimeline(snapshot);
}

static NSDictionary *IKLinkReadCharacters(IKLinkPlayer player, NSDictionary *snapshot, NSData *data, NSString **reason) {
    return player == IKLinkNetease ? IKNeteaseReadCharacters(snapshot,data,reason) : IKQQMusicReadCharacters(snapshot,data,reason);
}

static NSDictionary *IKLinkPresentation(IKLinkPlayer player, NSDictionary *snapshot) {
    double now = NSProcessInfo.processInfo.systemUptime;
    return player == IKLinkNetease ? NLSPresentation(snapshot,now) : QLSPresentation(snapshot,now);
}

static NSDictionary *IKSystemTrack(NSDictionary *d, NSString *bundle, NSString **singleLine, NSDictionary *credit) {
    NSString *title = IKLyricString(d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoTitle], 512);
    NSString *artist = IKLyricString(d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoArtist], 512);
    if (IKLinkPlayerFor(bundle) == IKLinkNetease && IKNeteaseResolveCredit(title,artist,credit,singleLine)) {
        title = credit[@"title"];
        artist = credit[@"artist"];
    }
    // QQ puts “song — artist” in either field and the current lyric in the other.
    if ([bundle.lowercaseString isEqual:@"com.tencent.qqmusic"] && title && artist) {
        BOOL inTitle = [title containsString:@" — "], inArtist = [artist containsString:@" — "];
        NSArray *parts = inTitle != inArtist ? [(inTitle ? title : artist) componentsSeparatedByString:@" — "] : nil;
        if (parts.count == 2) {
            NSString *name = IKLyricString(parts[0],512), *singer = IKLyricString(parts[1],512);
            if (name && singer && ![singer isEqual:@"未知歌手"]) {
                NSDictionary *fields = @{@"title":title, @"artist":artist,
                    @"elapsed_seconds":d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoElapsedTime] ?: NSNull.null};
                NSDictionary *line = QMLPublishedLine(fields, @{@"title":name, @"artist":singer});
                title = name;
                artist = singer;
                if (singleLine) *singleLine = line[@"text"];
            }
        }
    }
    return IKReportedTrack(d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoExternalContentIdentifier],
        d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoUniqueIdentifier], title, artist,
        d[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoDuration], NO);
}

static BOOL IKSupportedPlayer(NSString *bid) {
    return IKLinkPlayerFor(bid) != IKLinkNone;
}

static NSString *IKPlayerLyricsPath(NSString *bundleID) {
    if (!IKSupportedPlayer(bundleID)) return nil;
    Class proxyClass = NSClassFromString(@"LSApplicationProxy");
    SEL makeProxy = NSSelectorFromString(@"applicationProxyForIdentifier:");
    SEL containerSelector = NSSelectorFromString(@"dataContainerURL");
    if (!proxyClass || ![proxyClass respondsToSelector:makeProxy]) return nil;

    id proxy = nil;
    @try {
        proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, makeProxy, bundleID);
        NSURL *container = proxy && [proxy respondsToSelector:containerSelector]
            ? ((id (*)(id, SEL))objc_msgSend)(proxy, containerSelector) : nil;
        if (![container isKindOfClass:[NSURL class]] || !container.isFileURL) return nil;
        return [IKDataPathInLibrary([container.path stringByAppendingPathComponent:@"Library"])
                stringByAppendingPathComponent:@"lyrics.plist"];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static NSArray<NSURL *> *IKImportURLs(NSString *bid, NSDictionary *track) {
    NSURL *directory = [NSURL fileURLWithPath:[IKDataDir stringByAppendingPathComponent:@"Timelines"] isDirectory:YES];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *name in IKRecordingFilenames(bid, track)) [urls addObject:[directory URLByAppendingPathComponent:name]];
    return urls;
}

static NSString *IKAdjacentFile(NSString *playerPath, NSString *name) {
    return [playerPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
}

static NSDictionary *IKReadPlayerPacket(NSString *path, NSDictionary **status) {
    return IKReadLiveLyricsWithStatus(path.length ? [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent isDirectory:YES] : nil, status);
}

static NSDictionary *IKSnapshot(NSString *path);

static void IKRemoveOldLyricCaches(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *directory = [IKDataDir stringByAppendingPathComponent:@"NetTimelines"];
    struct stat info;
    if (lstat(directory.fileSystemRepresentation, &info) == 0 && S_ISDIR(info.st_mode)) {
        for (NSString *name in [fm contentsOfDirectoryAtPath:directory error:nil] ?: @[]) {
            if (![name.pathExtension isEqual:@"plist"]) continue;
            NSString *file = [directory stringByAppendingPathComponent:name];
            if (lstat(file.fileSystemRepresentation, &info) == 0 && S_ISREG(info.st_mode) &&
                [IKSnapshot(file)[@"source"] isEqual:@"net"])
                unlink(file.fileSystemRepresentation);
        }
        if ([fm contentsOfDirectoryAtPath:directory error:nil].count == 0) rmdir(directory.fileSystemRepresentation);
    }
    NSString *active = [IKDataDir stringByAppendingPathComponent:@"active-recording.plist"];
    if (lstat(active.fileSystemRepresentation, &info) == 0 && S_ISREG(info.st_mode)) unlink(active.fileSystemRepresentation);
}

// ---- 联网时间轴 ----
// 换歌后等这么久再查：IKRecordingTracker 在换歌后 5 秒内可能纠正继承来的旧歌名
static double IKNetSettleSeconds = 6;

// 悬浮进程按 IKPrefs 判断。单测宿主的 IKPrefs 只桩了 +log:，没有 +shared 时按关闭处理，也就不会联网
static BOOL IKNetLyricsEnabled(void) {
    return [IKPrefs respondsToSelector:@selector(shared)] && [IKPrefs shared].netLyrics;
}

// “从播放器内部读取整首歌词”（实验功能）的开关要让播放器里的插件看到：写进它容器里我们自己的目录。
// 这个目录由插件创建；不存在说明插件还没加载过，这里不替它建（悬浮进程是 root，建出来的目录插件写不进去）。
// 是符号链接的也不写。返回这次有没有写
static BOOL IKSyncPlayerOptions(NSString *playerPath) {
    if (!playerPath.length) return NO;
    NSString *directory = playerPath.stringByDeletingLastPathComponent;
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:directory error:nil];
    if (![attributes[NSFileType] isEqual:NSFileTypeDirectory]) return NO;
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:IKPrefsPath];
    BOOL on = [prefs[@"hostLyrics"] isKindOfClass:NSNumber.class] && [prefs[@"hostLyrics"] boolValue];
    NSInteger epoch = [prefs[@"hostLyricsEpoch"] isKindOfClass:NSNumber.class] ? [prefs[@"hostLyricsEpoch"] integerValue] : 0;
    NSDictionary *wanted = @{@"hostModel":@(on), @"epoch":@(epoch)};
    NSString *file = [directory stringByAppendingPathComponent:IKPlayerOptionsName];
    NSDictionary *current = [NSDictionary dictionaryWithContentsOfFile:file];
    if ([current isEqual:wanted] || (!current && !on)) return NO; // 没变；从没开过的也不用写
    return [wanted writeToFile:file atomically:YES];
}

static NSString *IKNetProviderName(id value) {
    if ([value isEqual:IKNetProviderQQ]) return @"QQ 音乐";
    if ([value isEqual:IKNetProviderNetease]) return @"网易云音乐";
    return nil;
}

static NSString *IKQQDocumentStatus(id reason) {
    if ([reason isEqual:@"no_explicit_document_identity"]) return @"缺少能确认属于本曲的歌词文档";
    if ([reason isEqual:@"ambiguous_document_identity"]) return @"多个候选文档，无法唯一匹配";
    if ([reason isEqual:@"ready"]) return @"已匹配唯一文档，等待可用时间轴";
    return nil;
}

// 日志只记播放器、提供方、结果、句数和时长差，不记歌名、歌手和歌词
static NSString *IKNetLogLine(NSString *bid, NSString *provider, NSString *result, NSUInteger lines, id delta, NSString *reason) {
    BOOL known = [delta isKindOfClass:NSNumber.class] && [delta doubleValue] >= 0 && [delta doubleValue] < 1000;
    NSString *line = [NSString stringWithFormat:@"net lyrics app=%@ provider=%@ result=%@ lines=%lu dt=%@", bid, provider, result,
            (unsigned long)MIN(lines, (NSUInteger)9999), known ? [NSString stringWithFormat:@"%.1f", [delta doubleValue]] : @"-"];
    if (([result isEqual:@"miss"] || [result isEqual:@"error"]) &&
        [@[@"no-match", @"no-lyrics", @"no-timeline", @"lyric-mismatch", @"instrumental", @"api",
           @"http", @"network", @"bad-response", @"bad-request"] containsObject:reason ?: @""])
        return [line stringByAppendingFormat:@" reason=%@", reason];
    return line;
}

// The network provider's result belongs only to this in-memory playback session.
static NSDictionary *IKNetTimelinePacket(NSString *bid, NSDictionary *track, IKNetLyricsResult *result) {
    if (!result.lines.count) return nil;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    for (NSString *k in @[@"externalID", @"persistentID", @"title", @"artist", @"duration", @"unstablePersistentID"]) {
        if (track[k]) d[k] = track[k];
    }
    d[@"bundleID"] = bid;
    d[@"lines"] = result.lines;
    d[@"source"] = @"net";
    if (IKNetProviderName(result.provider)) d[@"provider"] = result.provider;
    return d;
}

typedef NS_ENUM(NSInteger, IKPlaybackClockSource) {
    IKPlaybackClockEstimated,
    IKPlaybackClockSystem,
    IKPlaybackClockItem,
    IKPlaybackClockMetadata,
};

typedef struct {
    double position;
    double rate;
    IKPlaybackClockSource source;
} IKPlaybackReading;

#define IKRequestHUDPlaybackDarwin "com.ycldd.lyrics/request-hud-playback"
static const double IKLyricGapLogDelay = 10;
static const double IKLyricMetadataDelay = 3;
static const double IKPlaybackSnapshotTimeout = 1.0;

static NSString *IKHUDPlaybackPath(void) {
    return [IKDataDir stringByAppendingPathComponent:@"hud-playback.plist"];
}

static NSString *IKPlaybackClockName(IKPlaybackClockSource source) {
    switch (source) {
        case IKPlaybackClockEstimated: return @"estimated";
        case IKPlaybackClockSystem: return @"system";
        case IKPlaybackClockItem: return @"item";
        case IKPlaybackClockMetadata: return @"metadata";
    }
    return @"-";
}

@interface IKMusicCenter ()
// The accepted credit and its provenance belong together. qqSnapshot can already
// describe the next song while MediaRemote is still publishing the previous one.
@property(nonatomic, copy) NSDictionary *linkCredit, *lastInfo;
@property(nonatomic, copy) NSString *previousNeteaseBinding;
// One active local player at a time. The qq-prefixed state is shared by both protocols.
@property(nonatomic, strong) QLSClient *qqClient;
@property(nonatomic, copy) NSDictionary *qqSnapshot, *qqTimeline;
@property(nonatomic) BOOL qqLinkEnabled;
@property(nonatomic, copy) NSArray *qqDocumentKey;
@property(nonatomic, copy) NSDictionary *qqPendingTimeline, *qqConfirmedTimeline;
@property(nonatomic, copy) NSDictionary *qqConfirmedScore;
@property(nonatomic, copy) NSString *qqConfirmedSession, *qqPollState, *qqFileState;
@property(nonatomic, copy) NSString *qqContinuityBlock;
@property(nonatomic, copy) NSString *qqSystemLine;
@property(nonatomic) double qqSystemLineAt;
- (NSString *)qqPublishedLine;
- (NSDictionary *)qqWaitingPresentation;
- (NSDictionary *)usableQQTimeline;
@property(nonatomic) NSUInteger qqRequestGeneration, qqFetchFailures;
@property(nonatomic) BOOL qqFetching, qqCharactersLoaded, qqConfirmedFile, qqWasReady;
@property(nonatomic) double qqFetchAfter, qqLastResponseAt;
- (void)requestQQCharacters;
- (void)resetQQCharacters;
- (void)receiveQQSnapshot:(NSDictionary *)snapshot;
- (NSDictionary *)qqPresentation;
- (void)updateQQLink;

@property(nonatomic, copy) NSString *title, *artist, *album, *mediaApplicationID, *playerPath;
@property(nonatomic, copy) NSDictionary *recording, *nativeClock;
@property(nonatomic, copy) NSDictionary *playerPacket;
@property(nonatomic, copy) NSDictionary *playerReadStatus;
@property(nonatomic) double playerReadAt;
@property(nonatomic) BOOL playerReadPlaying, hudSnapshotPending;
@property(nonatomic) BOOL playerReadPending, playerReadAgain;
@property(nonatomic) NSUInteger playerScope;
@property(nonatomic, strong) IKLiveLyricsPublisher *activeRecordingPublisher;
@property(nonatomic) double activeRecordingRetryAt;
- (void)requestPlayerPacket;
- (void)loadPlayerClock;
- (void)syncRecording;
- (void)publishActiveRecording;
- (void)logPlayerDiagnostic;
- (void)publishHUDPlaybackSnapshot;
- (void)requestHUDPlaybackSnapshot;
@property(nonatomic, strong) IKRecordingTracker *tracker;
@property(nonatomic, copy) NSDictionary *rawTrack, *pairedBase;
@property(nonatomic, strong) NSNumber *queueIndex;
@property(nonatomic, copy) NSString *playerLine, *loggedSession, *lastDiagnostic;
@property(nonatomic) double playerLineExpiry, playerLineChangedAt;
@property(nonatomic) NSInteger loggedField;
@property(nonatomic) int loggedReadErrno;
@property(nonatomic, strong) UIImage *artwork;
@property(nonatomic, strong) NSData *artworkData;
@property(nonatomic) BOOL isPlaying, lyricsBridgeActive, singleCue;
@property(nonatomic) double systemDiscontinuity;
@property(nonatomic) BOOL systemHasPosition;
@property(nonatomic) double duration, bridgeLyricElapsed, bridgeLyricDuration;
@property(nonatomic, copy) NSString *bridgeLyric, *bridgeNextLyric, *bridgeTitle;
@property(nonatomic) NSUInteger nextLyricLineNumber;
@property(nonatomic, copy) NSArray<NSDictionary *> *bridgeLyricWords;
@property(nonatomic, strong) IKPlaybackClock *clock;
@property(nonatomic, copy) NSArray *bridgeLines;
@property(nonatomic, copy) NSString *lyricTimelineID;
@property(nonatomic, copy) NSDictionary *loadedKey;
@property(nonatomic) IKPlaybackReading lyricReading;
@property(nonatomic) double lyricSelectionPosition, lyricSelectionUptime, lyricGapSince;
@property(nonatomic) NSUInteger lyricLineNumber;
@property(nonatomic, copy) NSString *lyricGapSession;
@property(nonatomic) BOOL lyricGapLogged;
@property(nonatomic) double hiddenLyricSince;
@property(nonatomic, copy) NSString *hiddenLyricSession;
@property(nonatomic) BOOL hiddenLyricLogged;
@property(nonatomic, copy) NSDictionary *hudPlaybackSnapshot;
@property(nonatomic, strong) NSTimer *boundary;
@property(nonatomic) NSUInteger generation;
// 当前时间轴来源：import / player / net / legacy。
@property(nonatomic, copy) NSString *bridgeSource;
@property(nonatomic, copy) NSString *importFailure;
// 联网查询的状态。netToken 在换歌、换播放器、关开关时递增，用来丢弃过期回调
@property(nonatomic, copy) NSString *netSession;
@property(nonatomic, copy) NSArray *netQueryKey;
@property(nonatomic) double netSessionSeen;
@property(nonatomic) NSUInteger netToken;
@property(nonatomic, strong) NSProgress *netLookup;
@property(nonatomic, copy) NSDictionary *netTimeline;
@property(nonatomic) BOOL networkScoreAccepted;
@property(nonatomic, copy) NSString *unmatchedLocalText;
@property(nonatomic) NSUInteger unmatchedNetworkSlot;
@property(nonatomic) NSUInteger matchedNetworkLine;
@property(nonatomic, copy) NSString *matchedNetworkText;
@property(nonatomic, strong) NSTimer *netTimer;
// A local publication controls lookup consent and has priority over network text.
@property(nonatomic, copy) NSString *localLineSession;
@property(nonatomic, strong) NSMutableArray<NSString *> *reportedLines;
@property(nonatomic, copy) NSString *lineBeforeSeek;
@property(nonatomic, copy) NSDictionary *reportedLyricCue;
@property(nonatomic, copy) NSString *lastReportedText;
@property(nonatomic) double reportedStart, reportedEstimateDuration, missingReportAt;
@property(nonatomic) double lyricMetadataDeadline;
- (void)resetReportedCue;
- (void)updateReportedCueAt:(double)position;
- (void)considerNetLyrics;
@end

// Previously installed player adapters can still publish their original notifications.
static NSDictionary<NSString *, NSString *> *IKLegacyPlayerEvents(void) {
    static NSDictionary *events;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *aliases = [NSMutableDictionary dictionary];
        for (NSString *event in @[@IKLyricsChangedDarwin, @IKClockChangedDarwin, @IKRecordingChangedDarwin,
                                  @IKPlaybackDiagnosticsNotification]) {
            NSString *legacy = [event stringByReplacingOccurrencesOfString:@".ycldd."
                withString:[NSString stringWithFormat:@".%@.", IKLegacyStorageName().lowercaseString]];
            aliases[legacy] = event;
        }
        events = [aliases copy];
    });
    return events;
}

static void IKLyricsBridgeChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                  const void *object, CFDictionaryRef info) {
    NSString *canonical = IKLegacyPlayerEvents()[(__bridge NSString *)name];
    if (canonical) name = (__bridge CFStringRef)canonical;
    BOOL clockOnly = CFEqual(name,CFSTR(IKClockChangedDarwin));
    BOOL recording = CFEqual(name,CFSTR(IKRecordingChangedDarwin));
    BOOL request = CFEqual(name,CFSTR(IKRequestRecordingDarwin));
    BOOL snapshot = CFEqual(name,CFSTR(IKRequestHUDPlaybackDarwin));
    BOOL diagnostic = CFEqual(name,CFSTR(IKPlaybackDiagnosticsNotification));
    dispatch_async(dispatch_get_main_queue(), ^{
        IKMusicCenter *m = [IKMusicCenter shared];
        if (diagnostic) { [m logPlayerDiagnostic]; return; }
        if (request) { [m syncRecording]; [m publishActiveRecording]; return; }
        if (snapshot) { [m requestHUDPlaybackSnapshot]; return; }
        [m requestPlayerPacket];
        if (recording) [m syncRecording];
        else if (clockOnly) [m loadPlayerClock];
        [m refreshLyricsBridge];
        [[NSNotificationCenter defaultCenter] postNotificationName:IKMusicDidChangeNotification object:m];
    });
}

// 设置里开关“联网匹配逐句歌词”。IKController 收到同一个通知后在主队列上 reload IKPrefs，
// 这里在主队列上再排一轮，保证读到的是新值
static void IKNetPrefsChanged(CFNotificationCenterRef center, void *observer, CFStringRef name,
                              const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            IKMusicCenter *m = [IKMusicCenter shared];
            IKSyncPlayerOptions(m.playerPath);
            if ([m refreshLyricsBridge])
                [[NSNotificationCenter defaultCenter] postNotificationName:IKMusicDidChangeNotification object:m];
        });
    });
}

@implementation IKMusicCenter

+ (instancetype)shared {
    static IKMusicCenter *music;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ music = [IKMusicCenter new]; music.clock = [IKPlaybackClock new]; music.tracker = [IKRecordingTracker new]; });
    return music;
}

- (void)start {
    self.qqLinkEnabled = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ IKRemoveOldLyricCaches(); });
    MRMediaRemoteRegisterForNowPlayingNotifications(dispatch_get_main_queue());
    for (NSString *name in @[kMRMediaRemoteNowPlayingInfoDidChangeNotification,
                             kMRMediaRemoteNowPlayingApplicationIsPlayingDidChangeNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refresh) name:name object:nil];
    }
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationChanged)
                                               name:kMRMediaRemoteNowPlayingApplicationDidChangeNotification object:nil];
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKLyricsBridgeChanged,
                                    CFSTR(IKLyricsChangedDarwin), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKLyricsBridgeChanged,
                                    CFSTR(IKClockChangedDarwin), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    for (NSString *event in IKLegacyPlayerEvents())
        CFNotificationCenterAddObserver(center, NULL, IKLyricsBridgeChanged, (__bridge CFStringRef)event, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    for (NSString *name in @[@IKRecordingChangedDarwin, @IKRequestRecordingDarwin, @IKRequestHUDPlaybackDarwin, @IKPlaybackDiagnosticsNotification])
        CFNotificationCenterAddObserver(center, NULL, IKLyricsBridgeChanged, (__bridge CFStringRef)name, NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    // 用自己做 observer，和 IKController 对同一通知的登记区分开
    CFNotificationCenterAddObserver(center, (__bridge const void *)self, IKNetPrefsChanged, CFSTR(IKPrefsChangedDarwin), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    [self refresh];
}

- (void)updateQQLink {
    IKLinkPlayer player = IKLinkPlayerFor(self.mediaApplicationID);
    if (!self.qqLinkEnabled || player == IKLinkNone || self.qqClient) return;
    QLSClient *client = [QLSClient new];
    self.qqClient = client;
    __weak IKMusicCenter *weakSelf = self;
    __weak QLSClient *weakClient = client;
    client.onSnapshot = ^(NSDictionary *snapshot) {
        IKMusicCenter *center = weakSelf;
        if (center.qqClient && center.qqClient == weakClient && IKLinkPlayerFor(center.mediaApplicationID) == player)
            [center receiveQQSnapshot:snapshot];
    };
    if (player == IKLinkNetease) {
        client.reader = ^NSDictionary *(NSData *data, NSError **error) { return NLSReadSnapshot(data,error); };
        [client start:NLSDirectConnection()];
    } else [client start:QLSDirectConnection()];
}

- (NSDictionary *)matchedQQPresentation {
    if (![self.qqTimeline[@"lines"] count] || !IKLinkMatchesTrack(self.qqSnapshot, self.recording, self.mediaApplicationID)) return nil;
    // A matching document can outlive the clock in its last response.
    return IKLinkPresentation(IKLinkPlayerFor(self.mediaApplicationID),self.qqSnapshot);
}

- (BOOL)qqClockPredatesSystemChange {
    double observedAt = [self.qqSnapshot[@"server_uptime_seconds"] doubleValue] -
        [self.qqSnapshot[@"playback"][@"sample_age_ms"] doubleValue] / 1000;
    return observedAt + 0.002 < self.systemDiscontinuity;
}

- (NSDictionary *)qqPresentation {
    // Only a post-correction observation may select the cue or drive its fill.
    if (self.qqContinuityBlock || [self qqClockPredatesSystemChange]) return nil;
    if (IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease &&
        ([self.qqPollState isEqual:@"connection_error"] || [self.qqPollState isEqual:@"invalid_response"])) return nil;
    NSDictionary *matched = [self matchedQQPresentation];
    return [matched[@"available"] boolValue] ? matched : nil;
}

// A waiting response may still carry a dated, published current line. It must
// belong to the current recording and postdate any system seek or pause.
- (NSDictionary *)qqWaitingPresentation {
    NSDictionary *s = self.qqSnapshot;
    NSDictionary *details = [s[@"diagnostics"] isKindOfClass:NSDictionary.class] ? s[@"diagnostics"] : nil;
    if (![s[@"state"] hasPrefix:@"waiting_"] || !s[@"observed_playback"] || [details[@"preview"] isEqual:@YES]) return nil;
    NSDictionary *clock = s[@"observed_playback"];
    NSDictionary *identity = @{@"song":s[@"observed_song"] ?: @{}, @"duration_ms":clock[@"duration_ms"]};
    if (!IKLinkMatchesTrack(identity, self.recording, self.mediaApplicationID)) return nil;
    double observed = [s[@"server_uptime_seconds"] doubleValue] - [clock[@"sample_age_ms"] doubleValue] / 1000;
    if (observed + 0.002 < self.systemDiscontinuity) return nil;
    NSDictionary *value = IKLinkPresentation(IKLinkPlayerFor(self.mediaApplicationID),s);
    return [value[@"clock_available"] boolValue] ? value : nil;
}

- (NSString *)qqPublishedLine {
    NSDictionary *clock = self.qqSnapshot[@"observed_playback"];
    double observed = [self.qqSnapshot[@"server_uptime_seconds"] doubleValue] - [clock[@"sample_age_ms"] doubleValue] / 1000;
    if (self.qqSystemLine && self.qqSystemLineAt > observed + 0.002) return nil;
    return [self qqWaitingPresentation][@"published_lyric"][@"text"];
}

// The plugin can temporarily lose its binding, its clock, or both. Check what
// a new reply says about the score independently of the age of its playhead.
- (NSString *)qqBlockForSnapshot:(NSDictionary *)s {
    NSString *state = s[@"state"];
    if (IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease) {
        if ([[s[@"lyrics"] firstObject][@"document"][@"kind"] isEqual:@"instrumental"]) return @"unavailable";
        if ([s[@"available"] boolValue]) return nil;
        if ([state isEqual:@"static"]) return IKNeteaseMatchesTrack(s,self.recording,self.mediaApplicationID) ? nil : @"identity";
        if (![state isEqual:@"waiting_for_document"]) return @"unavailable";
        if (![self.qqConfirmedScore[@"capture_session"] isEqual:s[@"capture_session"]]) return @"capture";
        double ms = IKNumber(s[@"observed_playback"][@"duration_ms"]);
        if (ms <= 0) ms = IKNumber(s[@"duration_ms"]);
        if (ms <= 0) ms = IKNumber(self.qqConfirmedScore[@"duration_ms"]);
        NSDictionary *observed = @{@"song":s[@"observed_song"] ?: @{}, @"duration_ms":@(ms)};
        return IKNeteaseMatchesTrack(observed,self.recording,self.mediaApplicationID) ? nil : @"identity";
    }
    NSDictionary *details = [s[@"diagnostics"] isKindOfClass:NSDictionary.class] ? s[@"diagnostics"] : nil;
    if ([state isEqual:@"preview"] || [details[@"preview"] isEqual:@YES]) return @"preview";
    if ([s[@"available"] boolValue]) return nil;
    if (!([state isEqual:@"waiting_for_song_identity"] || [state isEqual:@"waiting_for_document"] ||
          [state isEqual:@"waiting_for_lyrics_or_clock"] || [state isEqual:@"stale"])) return @"unavailable";
    if (![self.qqConfirmedScore[@"capture_session"] isEqual:s[@"capture_session"]]) return @"capture";

    NSDictionary *song = s[@"observed_song"];
    double durationMS = IKNumber(s[@"observed_playback"][@"duration_ms"]);
    if (song && !IKQQMusicMatchesTrack(@{@"song":song, @"duration_ms":durationMS > 0 ? @(durationMS) : self.qqConfirmedScore[@"duration_ms"]},
                                       self.recording, self.mediaApplicationID)) return @"identity";
    NSDictionary *fields = details[@"observed_metadata"];
    if (fields && ![fields isKindOfClass:NSDictionary.class]) return @"identity";
    NSDictionary *info = @{(__bridge NSString *)kMRMediaRemoteNowPlayingInfoTitle:fields[@"title"] ?: @"",
                           (__bridge NSString *)kMRMediaRemoteNowPlayingInfoArtist:fields[@"artist"] ?: @"",
                           (__bridge NSString *)kMRMediaRemoteNowPlayingInfoDuration:fields[@"duration_seconds"] ?: @0};
    NSDictionary *observed = IKSystemTrack(info, self.mediaApplicationID, NULL, nil);
    for (NSString *key in @[@"title", @"artist"])
        if ([observed[key] length] && ![observed[key] isEqual:self.recording[key]]) return @"identity";
    double duration = [observed[@"duration"] doubleValue];
    if (duration > 0 && fabs(duration - [self.recording[@"duration"] doubleValue]) >= 1) return @"identity";
    if (song || ([observed[@"title"] length] && [observed[@"artist"] length])) return nil;
    // A reply without identifying fields cannot revoke an earlier conflict.
    return self.qqContinuityBlock;
}

- (NSString *)qqSystemTimelineBlock {
    if (self.qqContinuityBlock) return self.qqContinuityBlock;
    if (!self.qqConfirmedTimeline) return @"noScore";
    if (![self.qqConfirmedSession isEqual:self.recording[@"playSession"]]) return @"session";
    if (![self.qqConfirmedScore[@"capture_session"] isEqual:self.qqSnapshot[@"capture_session"]]) return @"capture";
    if (!IKLinkMatchesTrack(self.qqConfirmedScore, self.recording, self.mediaApplicationID)) return @"identity";
    return self.systemHasPosition ? nil : @"noClock";
}

- (NSDictionary *)usableQQTimeline {
    if ([self qqPresentation]) return self.qqTimeline;
    return [self qqSystemTimelineBlock] ? nil : self.qqConfirmedTimeline;
}

- (NSDictionary *)qqLinkStatus {
    IKLinkPlayer player = IKLinkPlayerFor(self.mediaApplicationID);
    if (player == IKLinkNone || !(self.qqClient || self.qqPollState)) return nil;
    NSDictionary *timeline = [self usableQQTimeline];
    NSString *state = self.qqPollState ?: @"connecting";
    if (([state isEqual:@"connection_error"] || [state isEqual:@"invalid_response"]) && self.qqLastResponseAt > 0 &&
        NSProcessInfo.processInfo.systemUptime - self.qqLastResponseAt < 4) state = @"reconnecting";
    BOOL matched = timeline || IKLinkMatchesTrack(self.qqSnapshot,self.recording,self.mediaApplicationID) || [self qqWaitingPresentation] != nil;
    if (!timeline && player == IKLinkNetease && ([state isEqual:@"active"] || [state isEqual:@"gap"] || [state isEqual:@"static"])) {
        NSDictionary *doc = [self.qqSnapshot[@"lyrics"] firstObject][@"document"];
        if (matched && [doc[@"kind"] isEqual:@"instrumental"]) state = @"instrumental";
        else if (!matched || !self.qqTimeline) state = @"waiting_for_document";
        else if (![state isEqual:@"static"]) state = @"stale";
    } else if (!timeline && ([state isEqual:@"active"] || [state isEqual:@"gap"])) state = matched ? @"stale" : @"waiting_for_song_identity";
    NSMutableDictionary *status = [@{@"state":state, @"matched":@(matched),
        @"ready":@(timeline != nil), @"wordLines":@(IKKaraokeLineCount(timeline[@"lines"])),
        @"file":(timeline && ![self.qqSnapshot[@"available"] boolValue]) ? (self.qqConfirmedFile ? @"cached" : @"cachedLines") : self.qqFileState ?: @"waiting"} mutableCopy];
    if (player == IKLinkQQ && !timeline && [state hasPrefix:@"waiting_"] && [state isEqual:self.qqSnapshot[@"state"]]) {
        NSDictionary *details = self.qqSnapshot[@"diagnostics"];
        id direct = [details isKindOfClass:NSDictionary.class] ? details[@"direct_link"] : nil;
        id reason = [direct isKindOfClass:NSDictionary.class] ? direct[@"reason"] : nil;
        if (IKQQDocumentStatus(reason)) status[@"documentMatch"] = reason;
    }
    return status;
}

- (void)resetQQCharacters {
    self.qqRequestGeneration++;
    self.qqFetching = NO;
    self.qqCharactersLoaded = NO;
    self.qqPendingTimeline = nil;
    self.qqFetchAfter = 0;
    self.qqFetchFailures = 0;
    self.qqFileState = nil;
}

// A static original still has a verifiable binding. Only the system can supply its playhead.
- (BOOL)matchedStaticScore {
    return IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease && [self.qqSnapshot[@"state"] isEqual:@"static"] &&
        !self.qqContinuityBlock && [self.qqTimeline[@"lines"] count] &&
        IKNeteaseMatchesTrack(self.qqSnapshot,self.recording,self.mediaApplicationID);
}

- (void)requestQQCharacters {
    if (!self.qqClient || self.qqFetching || self.qqCharactersLoaded || self.qqPendingTimeline ||
        NSProcessInfo.processInfo.systemUptime < self.qqFetchAfter || (![self qqPresentation] && ![self matchedStaticScore])) return;
    NSDictionary *requestedSnapshot = self.qqSnapshot;
    NSArray *key = self.qqDocumentKey;
    NSUInteger generation = ++self.qqRequestGeneration;
    self.qqFetching = YES;
    self.qqFileState = @"requesting";
    __weak IKMusicCenter *weakSelf = self;
    [self.qqClient fetchCurrentLyrics:^(NSData *data, NSError *error) {
        IKMusicCenter *self = weakSelf;
        if (!self || generation != self.qqRequestGeneration || ![key isEqual:self.qqDocumentKey]) return;
        self.qqFetching = NO;
        NSString *reason = nil;
        NSDictionary *timeline = error ? nil : IKLinkReadCharacters(IKLinkPlayerFor(self.mediaApplicationID), requestedSnapshot, data, &reason);
        if (timeline) {
            // Never publish directly from the file response: the next snapshot must
            // confirm session, binding, document, song and every original line.
            self.qqPendingTimeline = timeline;
            self.qqFileState = @"confirming";
            self.qqFetchFailures = 0;
        } else {
            self.qqFileState = reason ?: (error.code == 503 ? @"http503" : @"requestError");
            self.qqFetchFailures = MIN(self.qqFetchFailures + 1, 4U);
            self.qqFetchAfter = NSProcessInfo.processInfo.systemUptime + (1U << self.qqFetchFailures);
        }
    }];
}

- (void)adoptLinkCredit:(NSDictionary *)snapshot {
    NSDictionary *song = snapshot[@"song"] ?: snapshot[@"observed_song"];
    NSString *artist = IKLyricString(song[@"artist"],512), *title = IKLyricString(song[@"title"],512);
    if (!artist || !title) return;
    double ms = IKNumber(snapshot[@"duration_ms"]);
    if (ms <= 0) ms = IKNumber(snapshot[@"observed_playback"][@"duration_ms"]);
    double seconds = IKNumber(self.lastInfo[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoDuration]);
    if (ms > 0 && seconds > 0 && fabs(ms/1000 - seconds) >= 1) return;
    NSDictionary *credit = @{@"artist":artist, @"title":title, @"duration":@(ms/1000),
                             @"binding":snapshot[@"binding_id"] ?: @""};
    NSString *rawArtist = IKLyricString(self.lastInfo[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoArtist],512);
    NSString *rawTitle = IKLyricString(self.lastInfo[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoTitle],512);
    BOOL was = IKNeteaseResolveCredit(nil,rawArtist,self.linkCredit,NULL) != nil;
    BOOL now = IKNeteaseResolveCredit(nil,rawArtist,credit,NULL) != nil;
    BOOL agrees = [self.recording[@"title"] isEqual:title] && [self.recording[@"artist"] isEqual:artist];
    if (!agrees && [self.previousNeteaseBinding isEqual:snapshot[@"binding_id"]]) return;
    // A match for the OLD composite alone proves nothing about the incoming song,
    // even when the durations coincide. Wait for its own metadata or composite.
    BOOL plain = [rawTitle isEqual:title] && [rawArtist isEqual:artist];
    if (!now && !agrees && !(was && plain)) return;
    if ([credit isEqual:self.linkCredit]) return;
    self.linkCredit = credit;
    if (!agrees) {
        [self.tracker observe:nil album:nil queueIndex:nil position:nil bundle:nil];
        self.pairedBase = nil;
        [self applyInfo:self.lastInfo playing:self.isPlaying];
    }
}

- (void)receiveQQSnapshot:(NSDictionary *)snapshot {
    IKLinkPlayer player = IKLinkPlayerFor(self.mediaApplicationID);
    if (player == IKLinkNone) return;
    if (snapshot[@"schema"] && ![snapshot[@"schema"] isEqual:player == IKLinkNetease ? NCLLiveSchema : @"qqmusic_live_v1"]) return;
    if (player == IKLinkNetease) [self adoptLinkCredit:snapshot];
    NSDictionary *before = [self qqPresentation];
    NSDictionary *oldTimeline = self.qqTimeline;
    double oldRate = [self.qqSnapshot[@"playback"][@"rate"] doubleValue];
    BOOL transportFailure = snapshot[@"transport_error"] != nil;
    // A connection loss supplies no new observation. The last clock keeps its
    // original expiry; afterwards a confirmed score can use the system clock.
    NSString *oldState = self.qqPollState;
    NSDictionary *oldUsable = [self usableQQTimeline];
    NSString *oldReported = self.qqPublishedLine;
    if (!transportFailure) self.qqLastResponseAt = NSProcessInfo.processInfo.systemUptime;
    self.qqPollState = snapshot[@"state"] ?: @"connecting";
    id detail = snapshot[@"transport_error"];
    id http = [detail isKindOfClass:NSDictionary.class] ? detail[@"http_status"] : nil;
    BOOL missedObservation = transportFailure && ![http isEqual:@401] && ![http isEqual:@403] &&
        ([self.qqPollState isEqual:@"connection_error"] || [self.qqPollState isEqual:@"invalid_response"]);
    if (!missedObservation) {
        NSArray *key = IKLinkDocumentKey(player,snapshot);
        NSDictionary *score = key.firstObject;
        BOOL sameDocument = key && [key isEqual:self.qqDocumentKey];
        self.qqContinuityBlock = [self qqBlockForSnapshot:snapshot];
        self.qqSnapshot = snapshot;
        if (player == IKLinkNetease && [[snapshot[@"lyrics"] firstObject][@"document"][@"kind"] isEqual:@"instrumental"]) {
            self.qqConfirmedTimeline = nil;
            self.qqConfirmedScore = nil;
            self.qqConfirmedSession = nil;
            self.qqConfirmedFile = NO;
        }
        if (!sameDocument) {
            [self resetQQCharacters];
            self.qqDocumentKey = key;
            BOOL cached = [score isEqual:self.qqConfirmedScore] &&
                [self.qqConfirmedSession isEqual:self.recording[@"playSession"]] &&
                IKLinkMatchesTrack(snapshot, self.recording, self.mediaApplicationID);
            self.qqTimeline = cached ? self.qqConfirmedTimeline : IKLinkTimeline(player,snapshot);
            self.qqCharactersLoaded = cached && self.qqConfirmedFile;
            if (self.qqCharactersLoaded) self.qqFileState = @"cached";
            if (key && !cached) {
                self.qqConfirmedScore = nil;
                self.qqConfirmedTimeline = nil;
                self.qqConfirmedSession = nil;
                self.qqConfirmedFile = NO;
            }
        } else if (self.qqPendingTimeline && ([self qqPresentation] || [self matchedStaticScore])) {
            self.qqTimeline = self.qqPendingTimeline;
            self.qqPendingTimeline = nil;
            self.qqCharactersLoaded = YES;
            self.qqFileState = @"confirmed";
        }
    }
    NSDictionary *after = [self qqPresentation];
    // A matched snapshot already contains a complete sentence score. Word
    // timings can replace it only after the separate file is confirmed above.
    if ((after || [self matchedStaticScore]) && !transportFailure && self.qqConfirmedTimeline != self.qqTimeline) {
        self.qqConfirmedTimeline = self.qqTimeline;
        self.qqConfirmedScore = self.qqDocumentKey.firstObject;
        self.qqConfirmedSession = self.recording[@"playSession"];
        self.qqConfirmedFile = self.qqCharactersLoaded;
    }
    BOOL ready = after != nil;
    NSString *reported = self.qqPublishedLine;
    if (oldReported && !reported && [oldReported isEqual:self.lastReportedText]) [self resetReportedCue];
    BOOL changed = oldTimeline != self.qqTimeline || oldUsable != [self usableQQTimeline] ||
        ![(reported ?: @"") isEqual:oldReported ?: @""] || ready != self.qqWasReady ||
        ![before[@"current_sentence"] ?: NSNull.null isEqual:after[@"current_sentence"] ?: NSNull.null] ||
        ![before[@"playing"] ?: NSNull.null isEqual:after[@"playing"] ?: NSNull.null] ||
        (before && after && fabs([before[@"position_ms"] doubleValue] - [after[@"position_ms"] doubleValue]) > 150);
    // Rate changes can keep playing=true (e.g. 1x -> 2x); rephase the fill too.
    if (ready && fabs(oldRate - [self.qqSnapshot[@"playback"][@"rate"] doubleValue]) > 0.001) changed = YES;
    self.qqWasReady = ready;
    if (changed) {
        [self refreshLyricsBridge];
        [NSNotificationCenter.defaultCenter postNotificationName:IKMusicDidChangeNotification object:self];
    } else if (![self.qqPollState isEqual:oldState] || transportFailure) {
        [self publishActiveRecording];
    }
    if (!transportFailure) [self requestQQCharacters];
}

- (BOOL)hasTrack { return self.title.length > 0; }
- (BOOL)nativePosition:(double *)position rate:(double *)rate {
    if (self.systemHasPosition && [self.nativeClock[@"clockSource"] isEqual:@"metadata"]) return NO;
    double now = NSProcessInfo.processInfo.systemUptime;
    double samplePosition, sampleRate;
    if (!IKPlayerPosition(self.nativeClock,self.mediaApplicationID,self.recording,self.isPlaying,
                          now,NSDate.date.timeIntervalSince1970,&samplePosition,&sampleRate)) return NO;
    if ([self.nativeClock[@"uptime"] doubleValue] < self.systemDiscontinuity &&
        ((sampleRate == 0 && self.clock.speed > 0) ||
         (self.systemHasPosition && fabs(samplePosition-[self.clock positionAt:now]) > 0.35))) return NO;
    if (position) *position = samplePosition;
    if (rate) *rate = sampleRate;
    return YES;
}
- (IKPlaybackReading)playbackReading {
    IKPlaybackReading reading;
    NSDictionary *qq = [self qqPresentation];
    if (qq) {
        reading.position = [qq[@"position_ms"] doubleValue] / 1000;
        reading.rate = [self.qqSnapshot[@"playback"][@"rate"] doubleValue];
        reading.source = IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease ? IKPlaybackClockMetadata : IKPlaybackClockItem;
    } else if (self.qqConfirmedTimeline && [self usableQQTimeline]) {
        reading.position = [self.clock positionAt:NSProcessInfo.processInfo.systemUptime];
        reading.rate = self.clock.speed;
        reading.source = IKPlaybackClockSystem;
    } else if ([self nativePosition:&reading.position rate:&reading.rate]) {
        reading.source = [self.nativeClock[@"clockSource"] isEqual:@"metadata"] ? IKPlaybackClockMetadata : IKPlaybackClockItem;
    } else {
        reading.position = [self.clock positionAt:NSProcessInfo.processInfo.systemUptime];
        reading.rate = self.clock.speed;
        reading.source = self.systemHasPosition ? IKPlaybackClockSystem : IKPlaybackClockEstimated;
    }
    if (self.duration > 0) reading.position = MIN(self.duration, reading.position);
    return reading;
}

- (double)playbackSpeed { return [self playbackReading].rate; }
- (double)currentElapsed { return [self playbackReading].position; }

static id IKFileStamp(NSString *path) {
    NSDictionary *attrs = path ? [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] : nil;
    if (![attrs[NSFileType] isEqual:NSFileTypeRegular] || [attrs fileSize] > IKMaxLyricBytes) return NSNull.null;
    return @[path, attrs[NSFileSystemFileNumber], attrs[NSFileModificationDate], attrs[NSFileSize]];
}

// 文件读不读得到。返回 0 = 读得到；否则是 errno（ENOENT = 不存在）。
// 真机上出现过“文件在（stat 成功）但打不开（EPERM）”：没有读取应用数据容器的权限时，系统拒绝访问其它应用的容器
static int IKReadErrno(NSString *path) {
    if (!path.length) return ENOENT;
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (fd >= 0) { close(fd); return 0; }
    return errno ?: EIO;
}

static NSString *IKReadDenied(NSString *path) {
    int code = IKReadErrno(path);
    return code && code != ENOENT ? [NSString stringWithFormat:@"读取被系统拒绝（%s）", strerror(code)] : nil;
}

static NSDictionary *IKSnapshot(NSString *path) {
    NSData *d = path ? IKReadLyricFile([NSURL fileURLWithPath:path]) : nil;
    id value = d ? [NSPropertyListSerialization propertyListWithData:d options:NSPropertyListImmutable format:nil error:nil] : nil;
    return [value isKindOfClass:NSDictionary.class] ? value : nil;
}

static NSDictionary *IKImportedTimeline(NSDictionary *binding, double duration, NSString **failure) {
    NSData *bookmark = binding[@"bookmark"];
    if (!bookmark) return binding;
    if (![bookmark isKindOfClass:NSData.class]) { if (failure) *failure = @"bookmark"; return nil; }
    NSURL *original = [NSURL URLByResolvingBookmarkData:bookmark options:NSURLBookmarkResolutionWithoutUI
                                         relativeToURL:nil bookmarkDataIsStale:nil error:nil];
    if (!original.isFileURL) { if (failure) *failure = @"resolve"; return nil; }
    BOOL scoped = [original startAccessingSecurityScopedResource];
    NSData *bytes = IKReadLyricFile(original);
    if (scoped) [original stopAccessingSecurityScopedResource];
    if (!bytes) { if (failure) *failure = @"read"; return nil; }
    NSArray *lines = IKParseTimedLyrics(IKDecodeLyricText(bytes), duration);
    if (!lines.count) { if (failure) *failure = @"parse"; return nil; }
    NSMutableDictionary *timeline = [binding mutableCopy];
    timeline[@"lines"] = lines;
    return timeline;
}

static NSURL *IKActiveRecordingDirectory(void) {
    return [NSURL fileURLWithPath:[IKDataDir stringByAppendingPathComponent:@IKPlaybackDirectoryName] isDirectory:YES];
}

- (NSString *)currentLyricSource {
    if (self.bridgeSource) return self.bridgeSource;
    if (self.playerLine.length && NSProcessInfo.processInfo.systemUptime <= self.playerLineExpiry) return @"playerLine";
    if (self.qqPublishedLine && self.reportedLyricCue) return IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease ? @"neteaseLine" : @"qqLine";
    if (self.qqSystemLine.length || self.tracker.carLyric.length) return @"systemLine";
    return @"none";
}

- (NSString *)activeNetProvider {
    if (![self.bridgeSource isEqual:@"net"]) return nil;
    NSDictionary *selected = self.loadedKey[@"network"];
    id provider = [selected isKindOfClass:NSDictionary.class] ? selected[@"provider"] : nil;
    return IKNetProviderName(provider) ? provider : nil;
}

- (void)publishActiveRecording {
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!self.activeRecordingPublisher && IKSupportedPlayer(self.mediaApplicationID) && now >= self.activeRecordingRetryAt) {
        self.activeRecordingRetryAt = now + 5;
        self.activeRecordingPublisher = [[IKLiveLyricsPublisher alloc] initWithDirectory:IKActiveRecordingDirectory()
                                                                              readerUID:geteuid() == 0 ? 501 : geteuid()];
    }
    if (!self.activeRecordingPublisher) return;
    NSMutableDictionary *recording = [[self.tracker snapshotAtUptime:now wall:NSDate.date.timeIntervalSince1970] mutableCopy];
    if (self.recording) [recording addEntriesFromDictionary:self.recording];
    NSMutableDictionary *status = [@{@"recording":recording ?: @{}, @"source":self.currentLyricSource,
        @"importFailure":self.importFailure ?: @""} mutableCopy];
    NSString *provider = [self activeNetProvider];
    if (provider) status[@"netProvider"] = provider;
    NSDictionary *link = [self qqLinkStatus];
    if (link) status[IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease ? @"neteaseLink" : @"qqLink"] = link;
    if (self.linkCredit) status[@"neteaseCredit"] = @{@"artist":self.linkCredit[@"artist"], @"title":self.linkCredit[@"title"]};
    [self.activeRecordingPublisher publishSnapshot:status];
}

- (void)requestPlayerPacket {
    NSString *path = self.playerPath;
    if (!path.length) {
        if (self.hudSnapshotPending) [self publishHUDPlaybackSnapshot];
        return;
    }
    if (self.playerReadPending) { self.playerReadAgain = YES; return; }
    self.playerReadPending = YES;
    NSUInteger scope = self.playerScope;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *status = nil;
        NSDictionary *packet = IKReadPlayerPacket(path, &status);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.playerReadPending = NO;
            BOOL current = scope == self.playerScope && [path isEqualToString:self.playerPath];
            if (current) {
                BOOL playing = self.isPlaying;
                if (![status isEqual:self.playerReadStatus]) {
                    NSString *brief = IKLyricTransportSummary(status);
                    if (brief && IKSupportedPlayer(self.mediaApplicationID))
                        [IKPrefs log:[NSString stringWithFormat:@"lyric bridge app=%@ %@ playing=%d", self.mediaApplicationID, brief, playing]];
                }
                self.playerReadStatus = status;
                self.playerReadAt = NSProcessInfo.processInfo.systemUptime;
                self.playerReadPlaying = playing;
                // A transient failure leaves the last validated timeline available to this recording.
                if (packet) {
                    self.playerPacket = packet;
                    [self syncRecording];
                    [self loadPlayerClock];
                    [self refreshLyricsBridge];
                    [[NSNotificationCenter defaultCenter] postNotificationName:IKMusicDidChangeNotification object:self];
                }
                if (self.hudSnapshotPending) [self publishHUDPlaybackSnapshot];
            }
            BOOL again = self.playerReadAgain || self.hudSnapshotPending;
            self.playerReadAgain = NO;
            if (again) [self requestPlayerPacket];
        });
    });
}

- (void)logPlayerDiagnostic {
    if (!IKSupportedPlayer(self.mediaApplicationID)) return;
    // 插件每隔几秒发一次诊断通知：借这个时机把开关补送过去（插件的目录可能是在悬浮窗认出播放器之后才建出来的）
    IKSyncPlayerOptions(self.playerPath);
    // 插件的文件在却读不到：记一行，导出诊断时能看到是悬浮进程这边被系统拦了
    int denied = IKReadErrno(IKAdjacentFile(self.playerPath,IKPlaybackLaunchName));
    if (denied && denied != ENOENT && denied != self.loggedReadErrno)
        [IKPrefs log:[NSString stringWithFormat:@"player files unreadable errno=%d", denied]];
    self.loggedReadErrno = denied;
    NSDictionary *packet = IKSnapshot(IKAdjacentFile(self.playerPath,IKPlaybackDiagnosticsName));
    NSString *summary = IKDiagnosticSummary(packet,self.mediaApplicationID,NSProcessInfo.processInfo.systemUptime,
                                            NSDate.date.timeIntervalSince1970);
    if (summary && ![self.lastDiagnostic isEqual:summary]) {
        self.lastDiagnostic = summary;
        [IKPrefs log:summary];
    }
}

- (void)syncRecording {
    double now = NSProcessInfo.processInfo.systemUptime;
    NSString *bid = self.mediaApplicationID;
    NSDictionary *s = self.playerPacket ? self.playerPacket[@"recording"] : IKSnapshot(IKAdjacentFile(self.playerPath,@"recording.plist"));
    NSDictionary *paired = IKLiveRecording(s,bid,self.rawTrack,self.queueIndex,self.pairedBase[@"playSession"],now,NSDate.date.timeIntervalSince1970);
    if (paired) self.pairedBase = paired;
    else if (IKConflictingRecordingIDs(self.pairedBase,self.rawTrack)) self.pairedBase = nil;
    NSDictionary *base = self.pairedBase;
    if (base) {
        // Either observer may learn the stable ID after the first lyric.
        NSMutableDictionary *enriched = nil;
        for (NSString *key in @[@"externalID",@"persistentID"]) {
            if (![base[key] length] && [self.tracker.recording[key] length]) {
                if (!enriched) enriched = [base mutableCopy];
                enriched[key] = self.tracker.recording[key];
            }
        }
        if ([self.tracker.recording[@"unstablePersistentID"] isEqual:@YES] && ![base[@"unstablePersistentID"] isEqual:@YES]) {
            if (!enriched) enriched = [base mutableCopy];
            enriched[@"unstablePersistentID"] = @YES;
        }
        if ([self.tracker.recording[@"correctedTitle"] isEqual:@YES] && ![base[@"correctedTitle"] isEqual:@YES]) {
            if (!enriched) enriched = [base mutableCopy];
            enriched[@"title"] = self.tracker.recording[@"title"];
            enriched[@"correctedTitle"] = @YES;
        }
        if ([base[@"duration"] doubleValue] <= 0 && [self.tracker.recording[@"duration"] doubleValue] > 0) {
            if (!enriched) enriched = [base mutableCopy];
            enriched[@"duration"] = self.tracker.recording[@"duration"];
            if (![self.tracker.recording[@"live"] isEqual:@YES]) [enriched removeObjectForKey:@"live"];
        }
        if (enriched) self.pairedBase = enriched;
    }
    self.recording = self.pairedBase ?: self.tracker.recording;
    self.playerLine = paired ? IKFreshPlayerLyric(s,self.tracker,self.rawTrack) : nil;
    self.playerLineExpiry = paired ? [s[@"uptime"] doubleValue]+10 : 0;
    self.playerLineChangedAt = self.playerLine && [s[@"lyricUptime"] isKindOfClass:NSNumber.class]
        ? [s[@"lyricUptime"] doubleValue] : 0;
    NSString *session = self.tracker.recording[@"playSession"];
    if (bid.length && session && ![session isEqual:self.loggedSession]) {
        self.loggedSession = session;
        self.loggedField = 0;
        [IKPrefs log:[NSString stringWithFormat:@"recording app=%@ externalID=%d persistentID=%d queueIndex=%d",
                      bid, [self.rawTrack[@"externalID"] length]>0, [self.rawTrack[@"persistentID"] length]>0, self.queueIndex!=nil]];
        [self logPlayerDiagnostic];
    }
    NSInteger field = self.playerLine && [s[@"lyricField"] isKindOfClass:NSNumber.class] ? [s[@"lyricField"] integerValue] : self.tracker.lyricField;
    if (field >= 0 && field <= 3 && field != self.loggedField) {
        [IKPrefs log:[NSString stringWithFormat:@"lyric field=%ld",(long)field]];
        self.loggedField = field;
    }
}

- (NSString *)lyricTextFromReport:(NSString *)text {
    if (IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease &&
        IKNeteaseResolveCredit(nil,text,self.recording,NULL)) return nil;
    // A metadata echo is neither a current cue nor a line to show in history.
    if (text.length && [self.mediaApplicationID.lowercaseString isEqual:@"com.tencent.qqmusic"] &&
        ([text isEqual:self.recording[@"title"]] || [text isEqual:self.recording[@"artist"]] ||
         [text isEqual:[NSString stringWithFormat:@"%@ — %@", self.recording[@"title"], self.recording[@"artist"]]])) return nil;
    return text;
}

- (NSString *)reportedLyric {
    NSString *local = self.playerLine.length && NSProcessInfo.processInfo.systemUptime <= self.playerLineExpiry
        ? self.playerLine : (self.qqSystemLine ?: self.tracker.carLyric);
    return [self lyricTextFromReport:self.qqPublishedLine ?: local];
}

- (NSString *)recentReportedLyric {
    double now = NSProcessInfo.processInfo.systemUptime;
    double hostAge = now - self.playerLineChangedAt;
    double systemAge = now - self.tracker.lyricUpdatedAt;
    BOOL freshHost = self.playerLine.length && now <= self.playerLineExpiry && self.playerLineChangedAt > 0 &&
        hostAge >= 0 && hostAge <= 8;
    BOOL freshSystem = self.tracker.lyricUpdatedAt > 0 && systemAge >= 0 && systemAge <= 8;
    NSString *text = self.qqPublishedLine ?:
        (freshHost ? self.playerLine : self.qqSystemLine ?: (freshSystem ? self.tracker.carLyric : nil));
    if (text.length && self.lyricsBridgeActive && !self.bridgeLyric.length &&
        self.lyricReading.source != IKPlaybackClockEstimated) {
        NSUInteger next = IKNextLyricIndex(self.bridgeLines, self.lyricSelectionPosition);
        NSString *line = IKLyricFold(text);
        if (next && [line isEqual:IKLyricFold(self.bridgeLines[next - 1][@"text"])]) return nil;
        if (next < self.bridgeLines.count && [line isEqual:IKLyricFold(self.bridgeLines[next][@"text"])]) return nil;
    }
    return [self lyricTextFromReport:text];
}

- (void)resetReportedCue {
    self.reportedLyricCue = nil;
    self.lastReportedText = nil;
    self.missingReportAt = -1;
}

- (NSArray<NSDictionary *> *)networkLinesForCurrentRecording {
    if (!self.netTimeline || !IKNetLyricsEnabled() ||
        self.lyricReading.source == IKPlaybackClockEstimated ||
        ![self.netSession isEqual:self.tracker.recording[@"playSession"]] || !IKSameRecording(self.netTimeline, self.recording))
        return nil;
    return self.netTimeline[@"lines"];
}

static NSUInteger IKMatchingLine(NSArray *lines, double position, BOOL includeNeighbors, NSString *text) {
    if (!text.length || !lines.count) return NSNotFound;
    NSString *folded = IKLyricFold(text);
    if (!folded.length) return NSNotFound;
    NSUInteger next = IKNextLyricIndex(lines, position);
    NSUInteger first = next ? next - 1 : 0, limit = next;
    if (includeNeighbors) {
        // Also cover very short intervening cues inside the original boundary tolerance.
        NSUInteger early = IKNextLyricIndex(lines, position - 0.75);
        first = MIN(first ? first - 1 : 0, early ? early - 1 : 0);
        limit = MAX(MIN(next + 1, lines.count), IKNextLyricIndex(lines, position + 0.75));
    }
    for (NSUInteger i = first; i < limit; i++) {
        NSDictionary *line = lines[i];
        if ((includeNeighbors || [line[@"displayEnd"] ?: line[@"end"] doubleValue] > position) &&
            [folded isEqual:IKLyricFold(line[@"text"])]) return i;
    }
    return NSNotFound;
}

// A single-line publication supplies text but no end time. Anchor each new
// line once to song time; a paused clock freezes both the fill and the grace period.
- (void)updateReportedCueAt:(double)position {
    // The admitted score already provides the next line during this rest.
    // A stray publication must not replace the preview for one HUD refresh.
    if ([self.bridgeSource isEqual:@"net"] && !self.bridgeLyric.length && self.nextLyricLineNumber) {
        [self resetReportedCue];
        return;
    }
    NSString *text = self.lyricsBridgeActive ? self.recentReportedLyric : self.reportedLyric;
    if (self.bridgeLyric.length && ![text isEqual:self.bridgeLyric]) {
        [self resetReportedCue];
        return;
    }
    if ([text isEqual:self.lineBeforeSeek]) text = nil;
    if (!text.length) {
        if (self.missingReportAt < 0) self.missingReportAt = position;
        if (self.lyricsBridgeActive || fabs(position - self.missingReportAt) >= IKLyricMetadataDelay)
            [self resetReportedCue];
        return;
    }

    self.missingReportAt = -1;
    BOOL sameLine = [text isEqual:self.lastReportedText];
    if (!sameLine) {
        double interval = position - self.reportedStart;
        self.reportedEstimateDuration = self.lastReportedText && interval >= 1.25 && interval <= 8 ? interval : 4;
        self.reportedStart = position;
        self.lastReportedText = text;
    }
    double start = self.reportedStart, duration = self.reportedEstimateDuration;
    BOOL networkTimed = NO;
    NSDictionary *previous = self.reportedLyricCue;
    // A previously fetched score may supply this local line's bounds. Keep its text,
    // require the same recording and match at the playhead, including the user's offset.
    NSArray *lines = [self.bridgeSource isEqual:@"net"] ? self.bridgeLines :
        (self.lyricsBridgeActive ? nil : [self networkLinesForCurrentRecording]);
    if (lines.count) {
        NSUInteger i = IKMatchingLine(lines, self.lyricSelectionPosition, NO, text);
        if (i != NSNotFound) {
            double begin = [lines[i][@"start"] doubleValue];
            duration = [lines[i][@"end"] doubleValue] - begin;
            start = begin - [self lyricShift];
            networkTimed = YES;
        } else if (sameLine && [previous[@"networkTimed"] boolValue] &&
                   position >= [previous[@"start"] doubleValue] + [previous[@"duration"] doubleValue]) {
            // The player is still publishing the completed local line. Hold the final frame.
            return;
        }
    }
    if (sameLine && networkTimed == [previous[@"networkTimed"] boolValue] &&
        start == [previous[@"start"] doubleValue] && duration == [previous[@"duration"] doubleValue]) return;
    self.reportedLyricCue = @{@"text":text, @"start":@(start), @"duration":@(duration), @"networkTimed":@(networkTimed)};
}

- (void)loadPlayerClock {
    NSString *path = [self.playerPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"clock.plist"];
    self.nativeClock = self.playerPacket ? self.playerPacket[@"clock"] : IKSnapshot(path);
}

// Only fixed category names go into the log. Actual stamps may contain song
// metadata, filesystem paths, or the entire lyric document.
static NSString *IKTimelineReloadReason(NSDictionary *old, NSDictionary *current) {
    if (!old) return @"initial";
    NSMutableArray *reasons = [NSMutableArray array];
    for (NSString *name in @[@"app", @"recording", @"imports", @"qq", @"player", @"legacy", @"network"]) {
        if ([old[name] isEqual:current[name]]) continue;
        if ([name isEqual:@"qq"]) {
            NSString *prefix = IKLinkPlayerFor(current[@"app"]) == IKLinkNetease ? @"ne" : @"qq";
            NSString *change = old[name] == NSNull.null ? @"On" : current[name] == NSNull.null ? @"Off" : @"Revision";
            [reasons addObject:[prefix stringByAppendingString:change]];
        } else {
            [reasons addObject:name];
        }
    }
    return [reasons componentsJoinedByString:@","];
}

- (void)setNetTimeline:(NSDictionary *)timeline {
    _netTimeline = [timeline copy];
    self.networkScoreAccepted = NO;
    self.unmatchedLocalText = nil;
    self.matchedNetworkLine = 0;
    self.matchedNetworkText = nil;
}

- (NSString *)networkBlockForReport:(NSString *)reported reading:(IKPlaybackReading)reading {
    if (!IKNetLyricsEnabled()) return @"disabled";
    if (![self.netSession isEqual:self.tracker.recording[@"playSession"]]) return @"session";
    if (!IKSameRecording(self.netTimeline, self.recording)) return @"identity";
    if (!self.localLineSession) {
        self.networkScoreAccepted = YES;
        return nil;
    }
    if (reading.source == IKPlaybackClockEstimated) return @"noClock";
    if (!reported.length || [reported isEqual:self.lineBeforeSeek])
        return self.networkScoreAccepted ? nil : @"unconfirmed";

    NSArray *lines = self.netTimeline[@"lines"];
    double position = reading.position + [self lyricShift];
    NSUInteger i = IKMatchingLine(lines, position, NO, reported);
    if (i != NSNotFound) {
        self.networkScoreAccepted = YES;
        self.unmatchedLocalText = nil;
        self.matchedNetworkLine = i + 1;
        self.matchedNetworkText = reported;
        return nil;
    }
    if (!self.networkScoreAccepted) return self.unmatchedLocalText ? @"localConflict" : @"unconfirmed";
    if ([reported isEqual:self.matchedNetworkText] || IKMatchingLine(lines, position, YES, reported) != NSNotFound) {
        self.unmatchedLocalText = nil;
        return nil;
    }
    // Polls, pauses, and punctuation edits of one publication are a single
    // observation. Require independent conflicts at two different cue positions.
    NSString *folded = IKLyricFold(reported);
    if (!folded.length) return nil;
    NSUInteger slot = IKNextLyricIndex(lines, position);
    if (!self.unmatchedLocalText) {
        self.unmatchedLocalText = folded;
        self.unmatchedNetworkSlot = slot;
    }
    if (slot == self.unmatchedNetworkSlot || [self.unmatchedLocalText isEqual:folded]) return nil;
    self.networkScoreAccepted = NO;
    self.matchedNetworkLine = 0;
    self.matchedNetworkText = nil;
    return @"localConflict";
}

- (BOOL)refreshLyricsBridge {
    NSString *bid = self.mediaApplicationID;
    NSDictionary *track = self.recording;
    NSArray<NSURL *> *imports = IKImportURLs(bid,track);
    NSString *session = self.tracker.recording[@"playSession"];
    if (![self.localLineSession isEqual:session]) {
        self.localLineSession = nil;
        self.lineBeforeSeek = nil;
        self.reportedLines = nil;
    }
    NSString *reported = self.reportedLyric;
    if (session.length && reported.length) {
        self.localLineSession = session;
        if (!self.reportedLines) self.reportedLines = [NSMutableArray array];
        if (![self.lineBeforeSeek isEqual:reported] && ![self.reportedLines.lastObject isEqual:reported]) {
            self.lineBeforeSeek = nil;
            if (self.reportedLines.count == 9) [self.reportedLines removeObjectAtIndex:0];
            [self.reportedLines addObject:reported];
        }
    }
    NSDictionary *qq = [self usableQQTimeline];
    BOOL netease = IKLinkPlayerFor(bid) == IKLinkNetease;
    NSString *netBlock = qq ? (netease ? @"ne" : @"qq") : @"noScore";
    if (!qq && self.netTimeline) netBlock = [self networkBlockForReport:reported reading:[self playbackReading]];
    NSDictionary *net = netBlock ? nil : self.netTimeline;
    NSString *legacy = [IKDataDir stringByAppendingPathComponent:@"lyrics.plist"];
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in imports) [files addObject:url.path];
    NSUInteger qqIndex = files.count;
    [files addObject:@""];
    NSUInteger playerIndex = files.count;
    [files addObject:self.playerPath ?: @""];
    [files addObject:legacy];
    NSUInteger netIndex = files.count;
    if (net) [files addObject:@""];
    NSMutableArray *stamps = [NSMutableArray arrayWithCapacity:files.count];
    for (NSUInteger i = 0; i < files.count; i++) {
        if (i == qqIndex) [stamps addObject:qq[@"revision"] ?: NSNull.null];
        else if (i == playerIndex && self.playerPacket) {
            NSDictionary *timeline = self.playerPacket[@"timeline"];
            id revision = timeline[@"revision"], session = timeline[@"playSession"];
            id stamp = [revision isKindOfClass:NSNumber.class] && [session isKindOfClass:NSString.class]
                ? @[session, revision] : timeline;
            [stamps addObject:stamp ?: NSNull.null];
        }
        else if (i == netIndex) [stamps addObject:net];
        else [stamps addObject:IKFileStamp(files[i])];
    }
    NSDictionary *key = @{@"app":bid ?: @"", @"recording":track ?: NSNull.null,
                          @"imports":[stamps subarrayWithRange:NSMakeRange(0, qqIndex)], @"qq":stamps[qqIndex],
                          @"player":stamps[playerIndex], @"legacy":stamps[playerIndex + 1], @"network":net ?: NSNull.null};
    BOOL changed = ![key isEqual:self.loadedKey];
    if (changed) {
        [self loadPlayerClock];
        NSString *reason = IKTimelineReloadReason(self.loadedKey, key);
        BOOL withdrewNetwork = [self.loadedKey[@"network"] isKindOfClass:NSDictionary.class] && !net;
        self.loadedKey = key;
        self.bridgeLines = nil;
        self.bridgeTitle = nil;
        self.bridgeSource = nil;
        NSString *previousImportFailure = self.importFailure;
        self.importFailure = nil;
        self.singleCue = NO;
        NSDictionary *chosen = nil;
        for (NSUInteger i=0; bid.length && track && ![track[@"live"] isEqual:@YES] && i<files.count; i++) {
            if (stamps[i] == NSNull.null) continue;
            BOOL fromNet = i == netIndex;
            BOOL fromLivePlayer = i == playerIndex && self.playerPacket != nil;
            NSDictionary *d = i == qqIndex ? qq : fromLivePlayer ? self.playerPacket[@"timeline"] : fromNet ? net : IKSnapshot(files[i]);
            if (!d || [d[@"active"] isEqual:@NO]) continue;
            if (fromLivePlayer && ![d[@"playSession"] isEqual:self.pairedBase[@"playSession"]]) continue;
            NSString *declared = IKLyricString(d[@"bundleID"], 256);
            if (declared && ![bid.lowercaseString isEqual:declared.lowercaseString]) continue;
            BOOL ms = [@[@"ms", @"millisecond", @"milliseconds", @YES] containsObject:d[@"timeUnit"] ?: @""];
            double dur = IKNumber(d[@"durationMs"]) / 1000;
            if (dur <= 0) dur = IKNumber(d[@"duration"]) / (ms ? 1000 : 1);
            id persistent = [d[@"unstablePersistentID"] isEqual:@YES] ? nil : d[@"persistentID"];
            NSDictionary *identity = IKTrackIdentity(d[@"externalID"], persistent, d[@"title"] ?: d[@"trackTitle"], d[@"artist"], dur);
            if (!fromLivePlayer && !IKSameRecording(track, identity)) continue;
            if (i < qqIndex) {
                NSString *failure = nil;
                d = IKImportedTimeline(d, self.duration, &failure);
                if (!d) { self.importFailure = failure; continue; }
            }
            // The local adapter already normalized the original. A second generic pass merges simultaneous credits.
            NSArray *rows = i == qqIndex && netease ? d[@"lines"] :
                IKNormalizeLyricLines(d[@"lines"] ?: d[@"timeline"] ?: d[@"lyricsLines"], ms, self.duration);
            if (!rows.count) rows = IKParseTimedLyrics(d[@"lrc"] ?: d[@"lyrics"], self.duration);
            BOOL single = NO;
            if (!rows.count && !fromNet && [d[@"current"] ?: d[@"lyric"] isKindOfClass:NSString.class]) {
                id start = d[@"currentStartMs"] ?: d[@"currentStart"] ?: d[@"positionMs"] ?: d[@"position"];
                BOOL startMS = d[@"currentStartMs"] || (!d[@"currentStart"] && d[@"positionMs"]) || ms;
                if (start && [start respondsToSelector:@selector(doubleValue)]) {
                    double begin = [start doubleValue] / (startMS ? 1000 : 1);
                    double end = d[@"currentEndMs"] ? IKNumber(d[@"currentEndMs"])/1000 : IKNumber(d[@"currentEnd"])/(ms?1000:1);
                    double length = d[@"lineDurationMs"] ? IKNumber(d[@"lineDurationMs"])/1000 : IKNumber(d[@"lineDuration"])/(ms?1000:1);
                    if (end <= begin) end = begin + (length > 0 ? length : 4);
                    single = YES;
                    rows = IKNormalizeLyricLines(@[@{@"start":@(begin), @"end":@(end), @"text":d[@"current"] ?: d[@"lyric"]}], NO, self.duration);
                }
            }
            if (!rows.count) continue;
            NSString *kind = i < qqIndex ? @"import" : i == qqIndex ? d[@"source"] : i == playerIndex ? @"player" : fromNet ? @"net" : @"legacy";
            NSString *source = kind, *field = @"";
            if (i == playerIndex) {
                source = IKMetadataSymbol(d[@"source"]) ? d[@"source"] : @"player";
                if (IKMetadataSymbol(d[@"sourceKey"])) field = [@" key=" stringByAppendingString:d[@"sourceKey"]];
            }
            NSString *title = [track[@"correctedTitle"] isEqual:@YES] ? track[@"title"] : IKLyricString(identity[@"title"],512);
            NSDictionary *pick = @{@"rows":rows, @"single":@(single), @"kind":kind, @"source":source, @"field":field,
                                   @"title":title ?: NSNull.null};
            chosen = pick;
            break;
        }
        if (chosen) {
            NSArray *rows = chosen[@"rows"];
            self.bridgeLines = rows;
            self.bridgeTitle = chosen[@"title"] == NSNull.null ? nil : chosen[@"title"];
            self.singleCue = [chosen[@"single"] boolValue];
            self.bridgeSource = chosen[@"kind"];
            if ([self.bridgeSource isEqual:@"import"]) self.importFailure = nil;
        }
        self.lyricTimelineID = chosen ? NSUUID.UUID.UUIDString : nil;
        if (chosen || IKSupportedPlayer(bid)) {
            NSString *drop = [[reason componentsSeparatedByString:@","] containsObject:netease ? @"neOff" : @"qqOff"] ? [self qqSystemTimelineBlock] : nil;
            [IKPrefs log:[NSString stringWithFormat:@"lyrics timeline app=%@ source=%@%@ lines=%lu karaoke=%d reload=%@%@%@",
                          bid, chosen[@"source"] ?: @"none", chosen[@"field"] ?: @"", (unsigned long)self.bridgeLines.count,
                          IKKaraokeLineCount(self.bridgeLines) > 0, reason, drop ? [(netease ? @" neDrop=" : @" qqDrop=") stringByAppendingString:drop] : @"",
                          withdrewNetwork ? [@" netDrop=" stringByAppendingString:netBlock] : @""]];
        }
        if (self.importFailure && ![self.importFailure isEqual:previousImportFailure] && IKSupportedPlayer(bid))
            [IKPrefs log:[NSString stringWithFormat:@"lyric import app=%@ stage=%@", bid, self.importFailure]];
    }
    self.lyricsBridgeActive = self.bridgeLines.count > 0;
    [self refreshLyricTiming];
    [self publishActiveRecording];
    [self considerNetLyrics];
    return changed;
}

#pragma mark 联网时间轴

// A single local cue only permits a new query when the user also opted into lookahead.
- (BOOL)localLyricsFulfillNetworkRequest {
    BOOL localScore = self.bridgeSource && ![self.bridgeSource isEqual:@"net"];
    if (localScore && !self.singleCue) return YES;
    return (localScore || self.localLineSession) && ![IKPrefs shared].netUpcomingLyrics;
}

- (void)considerNetLyrics {
    NSString *session = self.tracker.recording[@"playSession"];
    double now = NSProcessInfo.processInfo.systemUptime;
    if (!(session ? [session isEqual:self.netSession] : !self.netSession)) {
        // 换歌：作废上一首的计时和还没回来的查询
        self.netToken++;
        [self.netTimer invalidate];
        self.netTimer = nil;
        self.netSession = session;
        self.netSessionSeen = now;
        self.netQueryKey = nil;
        [self.netLookup cancel];
        self.netLookup = nil;
        self.netTimeline = nil;
    }
    NSString *bid = self.mediaApplicationID;
    NSDictionary *track = self.recording;
    if (!IKNetLyricsEnabled() || [self localLyricsFulfillNetworkRequest]) {
        [self.netTimer invalidate];
        self.netTimer = nil;
        if (self.netLookup) {
            [self.netLookup cancel];
            self.netLookup = nil;
            self.netToken++;
            self.netQueryKey = nil;
        }
        return;
    }
    if (!session || !self.isPlaying || !IKSupportedPlayer(bid) || !track || [track[@"live"] isEqual:@YES]) return;
    NSString *title = IKLyricString(track[@"title"],512);
    double duration = [track[@"duration"] doubleValue];
    if (!title || !(duration > 0) || !IKRecordingFilenames(bid,track).count) return;
    if ([self.bridgeSource isEqual:@"net"]) return;
    double wait = self.netSessionSeen + IKNetSettleSeconds - now;
    if (wait > 0) {
        if (!self.netTimer) {
            __weak IKMusicCenter *weakSelf = self;
            self.netTimer = [NSTimer timerWithTimeInterval:wait repeats:NO block:^(NSTimer *timer) {
                weakSelf.netTimer = nil;
                [weakSelf considerNetLyrics];
            }];
            [NSRunLoop.mainRunLoop addTimer:self.netTimer forMode:NSRunLoopCommonModes];
        }
        return;
    }
    if (self.netLookup) return;
    NSString *artist = IKLyricString(track[@"artist"],512);
    // 歌手字段被车载歌词占用时，基线里的“歌手”可能是一句歌词：只按歌名搜，靠歌名和时长匹配
    BOOL reliable = artist && self.tracker.lyricField != 2;
    NSArray *identity = @[bid.lowercaseString, title, artist ?: @"", @(llround(duration))];
    NSArray *queryKey = [identity arrayByAddingObject:@(reliable)];
    if ([queryKey isEqual:self.netQueryKey]) return;
    self.netQueryKey = queryKey;
    NSUInteger token = self.netToken;
    __weak IKMusicCenter *weakSelf = self;
    self.netLookup = [[IKNetLyricsClient shared] startLookupForBundle:bid title:title artist:artist artistReliable:reliable
        duration:duration evidence:nil completion:^(IKNetLyricsResult *result) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf finishNetLookup:result token:token identity:identity];
            });
        }];
}

- (void)finishNetLookup:(IKNetLyricsResult *)result token:(NSUInteger)token identity:(NSArray *)identity {
    // 换歌、换播放器后回来的结果直接丢掉
    if (token != self.netToken) return;
    self.netLookup = nil;
    NSString *bid = self.mediaApplicationID;
    NSDictionary *track = self.recording;
    NSArray *current = @[bid.lowercaseString ?: @"", IKLyricString(track[@"title"],512) ?: @"",
                         IKLyricString(track[@"artist"],512) ?: @"", @(llround([track[@"duration"] doubleValue]))];
    // 查询期间歌名被纠正或开关被关掉：丢弃，按当前状态重新判断
    if (IKNetLyricsEnabled() && [self localLyricsFulfillNetworkRequest]) return;
    if (![current isEqual:identity] || !IKNetLyricsEnabled() || !IKSupportedPlayer(bid)) {
        [self considerNetLyrics];
        return;
    }
    for (NSDictionary *a in result.attempts) {
        if (IKNetProviderName(a[@"provider"]))
            [IKPrefs log:IKNetLogLine(bid, a[@"provider"], a[@"status"], [a[@"lines"] unsignedIntegerValue], a[@"dt"], a[@"reason"])];
    }
    if (![result.status isEqual:@"hit"]) return;   // 继续显示车载单句
    self.netTimeline = IKNetTimelinePacket(bid, track, result);
    if ([self refreshLyricsBridge] || self.reportedLyricCue || self.singleCue)
        [NSNotificationCenter.defaultCenter postNotificationName:IKMusicDidChangeNotification object:self];
}

// 时间微调只作用于选句和填色。
- (double)lyricShift {
    double shift = [IKPrefs respondsToSelector:@selector(shared)] ? [IKPrefs shared].lyricShift : 0;
    return isfinite(shift) ? MAX(-2, MIN(2, shift)) : 0;
}

- (void)logLyricGapAtUptime:(double)now {
    NSString *session = self.recording[@"playSession"] ?: @"";
    if (![session isEqual:self.lyricGapSession] || !self.isPlaying || !self.bridgeLines.count ||
        self.singleCue || self.lyricLineNumber) {
        self.lyricGapSession = session;
        self.lyricGapSince = 0;
        self.lyricGapLogged = NO;
    }
    if (!self.isPlaying || !self.bridgeLines.count || self.singleCue || self.lyricLineNumber) return;
    if (self.lyricGapSince == 0) self.lyricGapSince = now;
    double gap = now - self.lyricGapSince;
    if (gap < IKLyricGapLogDelay || self.lyricGapLogged) return;
    self.lyricGapLogged = YES;
    double first = [self.bridgeLines.firstObject[@"start"] doubleValue];
    NSDictionary *lastLine = self.bridgeLines.lastObject;
    double last = [lastLine[@"displayEnd"] ?: lastLine[@"end"] doubleValue];
    double position = self.lyricSelectionPosition;
    NSString *phase = position < first ? @"before" : position >= last ? @"after" : @"between";
    [IKPrefs log:[NSString stringWithFormat:@"lyric gap seconds=%.1f clock=%@ position=%.3f lines=%lu phase=%@ first=%.3f last=%.3f",
        gap, IKPlaybackClockName(self.lyricReading.source), position, (unsigned long)self.bridgeLines.count, phase, first, last]];
}

- (NSArray<NSString *> *)contextBeforeLyric:(BOOL)before {
    NSArray *score = self.bridgeLines;
    NSUInteger anchor = self.lyricLineNumber, next = self.nextLyricLineNumber;
    if (!next && (!score.count || self.singleCue)) {
        NSArray *network = [self networkLinesForCurrentRecording];
        NSUInteger i = IKMatchingLine(network, self.lyricSelectionPosition, NO, self.bridgeLyric ?: self.reportedLyricCue[@"text"]);
        if (i != NSNotFound) {
            score = network;
            anchor = i + 1;
            next = anchor + 1;
        }
    }
    if (!before) {
        if (!next || next > score.count) return @[];
        // During an instrumental one of the returned cues occupies the main row.
        NSUInteger limit = !anchor && !self.reportedLyricCue ? 9 : 8;
        NSRange slice = NSMakeRange(next - 1, MIN(limit, score.count - next + 1));
        return [[score subarrayWithRange:slice] valueForKey:@"text"];
    }
    // A preview and its sung cue have the same neighbors on both sides.
    if (!anchor && !self.reportedLyricCue) anchor = next;
    if (anchor && anchor <= score.count) {
        NSUInteger count = MIN(8UL, anchor - 1);
        NSArray *rows = [score subarrayWithRange:NSMakeRange(anchor - 1 - count, count)];
        return [[rows reverseObjectEnumerator].allObjects valueForKey:@"text"];
    }
    if (self.reportedLines.count < 2 || ![self.reportedLines.lastObject isEqual:self.reportedLyricCue[@"text"]]) return @[];
    NSRange prior = NSMakeRange(0, self.reportedLines.count - 1);
    return [self.reportedLines subarrayWithRange:prior].reverseObjectEnumerator.allObjects;
}

- (void)advanceLyricsBridge {
    // Recheck at the playhead as well as on callbacks. An early publication
    // can become the current cue without another metadata event.
    BOOL reconsider = NO;
    IKPlaybackReading reading = [self playbackReading];
    NSDictionary *qq = [self usableQQTimeline];
    if (self.netTimeline && self.loadedKey && !qq) {
        BOOL useNetwork = [self networkBlockForReport:self.reportedLyric reading:reading] == nil;
        reconsider = useNetwork != (self.loadedKey[@"network"] != NSNull.null);
    }
    BOOL local = [self.bridgeSource isEqual:@"qqLocal"] || [self.bridgeSource isEqual:@"neteaseLocal"];
    if (reconsider || (local && !qq)) {
        [self refreshLyricsBridge];
        return;
    }
    double pos = reading.position + [self lyricShift];
    NSUInteger index = IKCurrentLyricIndex(self.bridgeLines, pos);
    NSUInteger next = IKNextLyricIndex(self.bridgeLines, pos);
    if (index == NSNotFound && local && next && next < self.bridgeLines.count) {
        double end = [self.bridgeLines[next - 1][@"end"] doubleValue];
        double gap = [self.bridgeLines[next][@"start"] doubleValue] - end;
        // A brief breath holds the finished line. The next cue still starts at its own time.
        if (pos >= end && gap > 0 && gap <= 0.65) index = next - 1;
    }
    NSDictionary *line = index == NSNotFound ? nil : self.bridgeLines[index];
    self.lyricReading = reading;
    self.lyricSelectionPosition = pos;
    self.lyricSelectionUptime = NSProcessInfo.processInfo.systemUptime;
    self.lyricLineNumber = line ? index + 1 : 0;
    [self logLyricGapAtUptime:self.lyricSelectionUptime];
    if (self.singleCue) self.lyricsBridgeActive = line != nil;
    self.bridgeLyric = line && [self.bridgeSource isEqual:@"net"] && self.lyricLineNumber == self.matchedNetworkLine
        ? self.matchedNetworkText : line[@"text"];
    double start = [line[@"start"] doubleValue];
    self.bridgeLyricDuration = line ? [line[@"end"] doubleValue]-start : 0;
    self.bridgeLyricElapsed = MIN(self.bridgeLyricDuration, MAX(0,pos-start));
    NSMutableArray *words = line[@"words"] ? [NSMutableArray array] : nil;
    for (NSDictionary *w in line[@"words"]) {
        if (!words) words = [NSMutableArray array];
        [words addObject:@{@"start":@([w[@"start"] doubleValue]-start), @"end":@([w[@"end"] doubleValue]-start),
                           @"location":w[@"location"], @"length":w[@"length"]}];
    }
    self.bridgeLyricWords = words;
    self.nextLyricLineNumber = next < self.bridgeLines.count ? next + 1 : 0;
    self.bridgeNextLyric = self.nextLyricLineNumber ? self.bridgeLines[next][@"text"] : nil;
    [self updateReportedCueAt:reading.position];
    if (self.bridgeLyric.length || (self.reportedLyricCue && self.missingReportAt < 0))
        self.lyricMetadataDeadline = reading.position + IKLyricMetadataDelay;
    else if (![self inBriefLyricGap])
        self.lyricMetadataDeadline = 0;
}

- (BOOL)inBriefLyricGap {
    double remaining = self.lyricMetadataDeadline - self.lyricReading.position;
    return !self.bridgeLyric.length && !self.reportedLyricCue && remaining > 0 && remaining <= IKLyricMetadataDelay;
}

- (void)refreshLyricTiming {
    [self advanceLyricsBridge];
    [self scheduleBoundary];
}

- (void)scheduleBoundary {
    [self.boundary invalidate];
    self.boundary = nil;
    BOOL holdingReport = !self.bridgeLines.count && self.reportedLyricCue && self.missingReportAt >= 0;
    if (!self.bridgeLines.count && !holdingReport) return;
    IKPlaybackReading reading = [self playbackReading];
    NSTimeInterval delay = INFINITY;
    if (reading.rate > 0 && holdingReport) {
        delay = (self.missingReportAt + IKLyricMetadataDelay - reading.position) / reading.rate;
    } else if (reading.rate > 0) {
        double pos = reading.position + [self lyricShift];
        NSUInteger i = IKCurrentLyricIndex(self.bridgeLines, pos), next = IKNextLyricIndex(self.bridgeLines, pos);
        double boundary = INFINITY;
        if (i != NSNotFound) boundary = [self.bridgeLines[i][@"displayEnd"] doubleValue];
        else if (next < self.bridgeLines.count) boundary = [self.bridgeLines[next][@"start"] doubleValue];
        delay = (boundary - pos) / reading.rate;
    }
    if (self.lyricGapSince > 0 && !self.lyricGapLogged) {
        // 末句结束以后也要能记到空档，哪怕岛已收起且不会再换句。
        delay = MIN(delay, self.lyricGapSince + IKLyricGapLogDelay - NSProcessInfo.processInfo.systemUptime);
    }
    if (!isfinite(delay)) return;
    delay = MAX(0.001, delay);
    self.boundary = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        [self advanceLyricsBridge];
        [[NSNotificationCenter defaultCenter] postNotificationName:IKMusicDidChangeNotification object:self];
        [self scheduleBoundary];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.boundary forMode:NSRunLoopCommonModes];
}

- (void)recordHUDPlaybackState:(NSInteger)state hiddenRows:(NSUInteger)hiddenRows visible:(BOOL)visible
                     lyricText:(BOOL)lyricText lyricRow:(NSUInteger)lyricRow geometry:(NSDictionary *)geometry {
    double uptime = NSProcessInfo.processInfo.systemUptime;
    IKPlaybackReading reading = self.lyricReading;
    NSUInteger selected = self.lyricLineNumber;
    BOOL expectsRow = lyricRow == 1 || lyricRow == 2;
    BOOL hidden = self.isPlaying && selected && expectsRow &&
        (!visible || !lyricText || (hiddenRows & (1UL << (lyricRow - 1))));
    NSString *session = self.recording[@"playSession"] ?: @"";
    if (!hidden || ![session isEqual:self.hiddenLyricSession]) {
        self.hiddenLyricSession = session;
        self.hiddenLyricSince = 0;
        self.hiddenLyricLogged = NO;
    }
    if (hidden) {
        if (self.hiddenLyricSince == 0) self.hiddenLyricSince = uptime;
        double elapsed = uptime - self.hiddenLyricSince;
        if (elapsed >= 2 && !self.hiddenLyricLogged) {
            self.hiddenLyricLogged = YES;
            [IKPrefs log:[NSString stringWithFormat:@"lyric hidden seconds=%.1f state=%ld selected=%lu row=%lu hiddenRows=%lu contentVisible=%d lyricText=%d",
                elapsed, (long)state, (unsigned long)selected, (unsigned long)lyricRow, (unsigned long)hiddenRows, visible, lyricText]];
        }
    }

    // 平时只保留内存里的最新布局。设置进程请求诊断时才写快照。
    BOOL reported = !self.bridgeLyric.length && self.reportedLyricCue != nil;
    BOOL networkTimed = reported && [self.reportedLyricCue[@"networkTimed"] boolValue];
    self.hudPlaybackSnapshot = @{@"state":@(state), @"hiddenRows":@(hiddenRows), @"visible":@(visible), @"lyricText":@(lyricText), @"lyricRow":@(lyricRow),
        @"lyricSource":self.currentLyricSource, @"netProvider":[self activeNetProvider] ?: @"",
        @"estimatedLine":@(reported && !networkTimed), @"networkTimedLine":@(networkTimed),
        @"clock":@(reading.source), @"systemPosition":@(self.systemHasPosition), @"playing":@(self.isPlaying),
        @"lines":@(self.bridgeLines.count), @"selected":@(selected), @"uptime":@(uptime), @"wall":@(NSDate.date.timeIntervalSince1970),
        @"position":@(reading.position), @"selection":@(self.lyricSelectionPosition), @"rate":@(reading.rate),
        @"selectionUptime":@(self.lyricSelectionUptime),
        @"geometry":geometry ?: @{},
        @"first":@([self.bridgeLines.firstObject[@"start"] doubleValue]), @"last":@([self.bridgeLines.lastObject[@"end"] doubleValue])};
}

- (void)requestHUDPlaybackSnapshot {
    self.hudSnapshotPending = YES;
    if (!self.playerReadPending) [self requestPlayerPacket];
    // Prefer a fresh player reading, but a stalled reader must not prevent
    // the HUD from acknowledging and returning its own last measured layout.
    if (self.hudSnapshotPending) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        if (self.hudSnapshotPending) [self publishHUDPlaybackSnapshot];
    });
}

- (void)publishHUDPlaybackSnapshot {
    self.hudSnapshotPending = NO;
    NSMutableDictionary *sample = [self.hudPlaybackSnapshot mutableCopy] ?: [NSMutableDictionary dictionary];
    double now = NSProcessInfo.processInfo.systemUptime, wall = NSDate.date.timeIntervalSince1970;
    sample[@"publishedAt"] = @(now);
    sample[@"publishedWall"] = @(wall);
    NSDictionary *link = [self qqLinkStatus];
    if (link) sample[IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease ? @"neteaseLink" : @"qqLink"] = link;
    if (IKSupportedPlayer(self.mediaApplicationID)) {
        NSDictionary *status = self.playerReadStatus ?: (self.playerPath.length ? @{@"stage":@"waiting", @"errno":@0}
                                                                                : @{@"stage":@"no-container", @"errno":@(ENOENT)});
        sample[@"bridge"] = @{@"app":self.mediaApplicationID, @"status":status, @"uptime":@(self.playerReadAt),
            @"playing":@(self.playerReadStatus ? self.playerReadPlaying : self.isPlaying),
            @"retainedTimeline":@(self.playerPacket && [self.bridgeSource isEqual:@"player"] && ![status[@"stage"] isEqual:@"ok"])};
        id source = self.nativeClock[@"clockSource"];
        double position = 0, rate = 0;
        if ([@[@"metadata", @"item"] containsObject:source ?: NSNull.null] &&
            IKPlayerPosition(self.nativeClock, self.mediaApplicationID, self.recording, self.isPlaying, now, wall, &position, &rate))
            sample[@"pluginClock"] = @{@"source":source, @"position":@(position), @"rate":@(rate)};
    }
    if (![sample writeToFile:IKHUDPlaybackPath() atomically:YES]) [IKPrefs log:@"HUD playback snapshot write failed"];
}

- (void)applyInfo:(NSDictionary *)info playing:(BOOL)playing {
    NSString *singleLine = nil;
    if (IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease) {
        self.lastInfo = info;
        if (self.linkCredit) {
            // A new artist list can literally equal the previous "artist/title" pair.
            NSNumber *slot = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoQueueIndex];
            NSDictionary *plain = IKSystemTrack(info,self.mediaApplicationID,NULL,nil);
            double duration = [plain[@"duration"] doubleValue];
            double creditDuration = [self.linkCredit[@"duration"] doubleValue];
            if (creditDuration <= 0) creditDuration = self.duration;
            if ((self.queueIndex && [slot isKindOfClass:NSNumber.class] && ![slot isEqual:self.queueIndex]) ||
                IKConflictingRecordingIDs(self.recording,plain) ||
                (duration > 0 && creditDuration > 0 && fabs(duration-creditDuration) >= 1)) {
                self.previousNeteaseBinding = self.linkCredit[@"binding"];
                self.linkCredit = nil;
            }
        }
    }
    NSDictionary *raw = IKSystemTrack(info, self.mediaApplicationID, &singleLine, self.linkCredit);
    if (![singleLine isEqual:self.qqSystemLine]) self.qqSystemLineAt = NSProcessInfo.processInfo.systemUptime;
    self.qqSystemLine = singleLine;
    if (!raw && info.count && self.tracker.recording) raw = @{};
    self.rawTrack = raw;
    NSNumber *index = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoQueueIndex];
    NSString *album = IKLyricString(info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoAlbum],512);
    BOOL boundary = [self.tracker observe:raw album:album queueIndex:index
                                 position:info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoElapsedTime]
                                   bundle:self.mediaApplicationID];
    if ([self.tracker.recording[@"unstablePersistentID"] isEqual:@YES] && raw) {
        NSMutableDictionary *adjusted = [raw mutableCopy];
        adjusted[@"unstablePersistentID"] = @YES;
        self.rawTrack = adjusted;
    }
    if (boundary || index || !raw) self.queueIndex = index;
    NSDictionary *previousBase = self.pairedBase;
    if (boundary) self.pairedBase = nil;
    [self syncRecording];
    BOOL hostSwitched = previousBase && self.pairedBase &&
        ![previousBase[@"playSession"] isEqual:self.pairedBase[@"playSession"]] && !IKSameRecording(previousBase,self.pairedBase);
    BOOL same = !boundary && !hostSwitched;
    id rate = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoPlaybackRate];
    id stamp = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoTimestamp];
    NSNumber *position = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoElapsedTime];
    BOOL validPosition = [position isKindOfClass:NSNumber.class] && isfinite(position.doubleValue) && position.doubleValue >= 0;
    self.systemHasPosition = validPosition || (same && self.systemHasPosition);
    double now = NSProcessInfo.processInfo.systemUptime;
    double previous = [self.clock positionAt:now];
    [self.clock updatePosition:position
                         stamp:[stamp isKindOfClass:NSDate.class] ? stamp : nil playing:playing
                          rate:rate ? [rate doubleValue] : 1 sameTrack:same wall:NSDate.date uptime:now];
    if (!same || (validPosition && fabs([self.clock positionAt:now] - previous) > 2)) {
        // A seek can arrive before the updated lyric field. Do not insert the
        // old on-screen line into the history at the new playback position.
        self.lineBeforeSeek = same ? (self.lastReportedText ?: self.reportedLines.lastObject) : nil;
        self.unmatchedLocalText = nil;
        self.lyricMetadataDeadline = 0;
        [self resetReportedCue];
        if (!same) {
            [self resetQQCharacters];
            self.qqDocumentKey = nil;
            self.qqSnapshot = nil;
            self.qqTimeline = nil;
            self.qqWasReady = NO;
            if (self.qqLastResponseAt && now - self.qqLastResponseAt < 4) self.qqPollState = IKLinkPlayerFor(self.mediaApplicationID) == IKLinkNetease ? @"waiting_for_document" : @"waiting_for_song_identity";
            self.qqConfirmedScore = nil;
            self.qqConfirmedTimeline = nil;
            self.qqConfirmedSession = nil;
            self.qqContinuityBlock = nil;
            self.qqConfirmedFile = NO;
        }
        self.reportedLines = nil;
    }
    if (self.isPlaying != playing || (same && validPosition && fabs([self.clock positionAt:now]-previous) > 0.35))
        self.systemDiscontinuity = now;
    self.isPlaying = playing;
    self.title = IKLyricString(raw[@"title"],512) ?: self.recording[@"title"];
    self.artist = IKLyricString(raw[@"artist"],512) ?: self.recording[@"artist"];
    self.duration = [self.recording[@"duration"] doubleValue];
    self.album = album ?: (same ? self.album : nil);
    NSData *art = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoArtworkData];
    if ([art isKindOfClass:NSData.class] && art.length) {
        if (![art isEqual:self.artworkData]) { self.artworkData = art; self.artwork = [UIImage imageWithData:art]; }
    } else if (!same) { self.artworkData = nil; self.artwork = nil; }
    [self updateQQLink];
    [self refreshLyricsBridge];
    [NSNotificationCenter.defaultCenter postNotificationName:IKMusicDidChangeNotification object:self];
}

- (void)clearPlayerScope {
    self.lastInfo = nil;
    self.linkCredit = nil;
    self.previousNeteaseBinding = nil;
    [self resetQQCharacters];
    self.qqDocumentKey = nil;
    self.qqWasReady = NO;
    self.qqPollState = nil;
    self.qqLastResponseAt = 0;
    self.qqConfirmedTimeline = nil;
    self.qqConfirmedScore = nil;
    self.qqConfirmedSession = nil;
    self.qqContinuityBlock = nil;
    self.qqConfirmedFile = NO;
    self.qqSystemLine = nil;
    self.lyricMetadataDeadline = 0;
    [self resetReportedCue];
    [self.qqClient stop];
    self.qqClient = nil;
    self.qqSnapshot = nil;
    self.qqTimeline = nil;
    [self.tracker observe:nil album:nil queueIndex:nil position:nil bundle:nil];
    self.mediaApplicationID = nil;
    self.playerPath = nil;
    self.pairedBase = nil;
    self.playerLine = nil;
    self.rawTrack = nil;
    self.recording = nil;
    self.nativeClock = nil;
    self.playerPacket = nil;
    self.playerReadStatus = nil;
    self.playerReadAt = 0;
    self.playerScope++;
    self.systemHasPosition = NO;
    self.systemDiscontinuity = 0;
    self.queueIndex = nil;
    self.loadedKey = nil;
    self.lyricTimelineID = nil;
    self.clock = [IKPlaybackClock new];
    self.artwork = nil;
    self.artworkData = nil;
    self.album = nil;
    self.lastDiagnostic = nil;
    // 换播放器：丢弃还没回来的联网查询
    self.netToken++;
    [self.netTimer invalidate];
    self.netTimer = nil;
    self.netSession = nil;
    self.localLineSession = nil;
    self.lineBeforeSeek = nil;
    self.reportedLines = nil;
    self.netQueryKey = nil;
    [self.netLookup cancel];
    self.netLookup = nil;
    self.bridgeSource = nil;
    self.importFailure = nil;
    self.netTimeline = nil;
    self.lyricGapSession = nil;
    self.lyricGapSince = 0;
    self.lyricGapLogged = NO;
}

- (void)applicationChanged {
    [self clearPlayerScope];
    [self refresh];
}

- (void)refresh {
    NSUInteger gen = ++self.generation;
    dispatch_queue_t main = dispatch_get_main_queue();
    __block NSDictionary *info;
    __block NSNumber *playing;
    MRMediaRemoteGetNowPlayingApplicationDisplayID(main, ^(NSString *bid) {
        if (gen != self.generation) return;
        BOOL switched = self.mediaApplicationID && ![self.mediaApplicationID isEqual:bid];
        if (switched) [self clearPlayerScope];
        BOOL newScope = switched || ![(self.mediaApplicationID ?: @"") isEqual:(bid ?: @"")];
        self.mediaApplicationID = [bid isKindOfClass:NSString.class] ? bid : nil;
        if (newScope || !self.playerPath) {
            self.playerPath = IKPlayerLyricsPath(self.mediaApplicationID);
            IKSyncPlayerOptions(self.playerPath);
            [self requestPlayerPacket];
        }
        if (info && newScope) [self applyInfo:info playing:playing ? playing.boolValue : self.isPlaying];
    });
    MRMediaRemoteGetNowPlayingApplicationIsPlaying(main, ^(Boolean value) {
        if (gen != self.generation) return;
        playing = @(value);
        if (info) [self applyInfo:info playing:value];
    });
    MRMediaRemoteGetNowPlayingInfo(main, ^(CFDictionaryRef result) {
        if (gen != self.generation) return;
        info = [(__bridge NSDictionary *)result copy] ?: @{};
        id rate = info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoPlaybackRate];
        [self applyInfo:info playing:playing ? playing.boolValue : (rate ? [rate doubleValue]>0 : self.isPlaying)];
    });
}

static NSDictionary *IKImportTarget(NSString *bid, NSDictionary *info) {
    NSDictionary *hud = IKReadLiveLyrics(IKActiveRecordingDirectory());
    NSDictionary *raw = IKSystemTrack(info, bid, NULL, hud[@"neteaseCredit"]);
    NSString *playerPath = IKPlayerLyricsPath(bid);
    NSDictionary *memory = IKReadPlayerPacket(playerPath, NULL);
    NSDictionary *live = memory ? memory[@"recording"] : IKSnapshot(IKAdjacentFile(playerPath,@"recording.plist"));
    NSDictionary *hudRecording = hud ? hud[@"recording"] : IKSnapshot([IKDataDir stringByAppendingPathComponent:@"active-recording.plist"]);
    NSDictionary *base = nil;
    for (NSDictionary *candidate in @[hudRecording ?: @{}, live ?: @{}]) {
        base = IKLiveRecording(candidate,bid,raw,info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoQueueIndex],
                               nil,NSProcessInfo.processInfo.systemUptime,NSDate.date.timeIntervalSince1970);
        if (base) break;
    }
    if (!base && ([raw[@"externalID"] length] || [raw[@"persistentID"] length])) base = raw;
    NSMutableDictionary *target = [base mutableCopy];
    if ([target[@"live"] isEqual:@YES]) {
        target[@"bundleID"] = bid;
        target[@"mode"] = @"电台 / 直播节目";
        return target;
    }
    if (!IKRecordingFile(bid,target)) return nil;
    target[@"bundleID"] = bid;
    NSDictionary *packet = memory ? memory[@"timeline"] : IKSnapshot(playerPath);
    BOOL paired = [packet[@"bundleID"] isEqual:bid] && IKSameRecording(packet,target);
    BOOL hasLines = paired && [packet[@"lines"] isKindOfClass:NSArray.class] && [packet[@"lines"] count];
    BOOL sameLive = IKLiveRecording(live,bid,raw,info[(__bridge NSString *)kMRMediaRemoteNowPlayingInfoQueueIndex],
                                    nil,NSProcessInfo.processInfo.systemUptime,NSDate.date.timeIntervalSince1970) != nil;
    if (hasLines) target[@"mode"] = @"播放器时间轴";
    else if (sameLive && IKLyricString(live[@"carLyric"],512)) target[@"mode"] = @"播放器单句（无时间标签）";
    else target[@"mode"] = sameLive ? @"播放器已连接，当前曲目未提供时间轴" : @"系统播放信息";
    BOOL sameHUD = [hudRecording[@"playSession"] isEqual:target[@"playSession"]] && IKSameRecording(hudRecording, target);
    if (!hasLines && sameHUD && [hud[@"source"] isEqual:@"systemLine"])
        target[@"mode"] = @"本机联动 · 系统播放信息当前句";
    if (!hasLines && sameHUD && [hud[@"source"] isEqual:@"qqLine"])
        target[@"mode"] = @"QQ 音乐已发布当前句 · 句时长估算";
    if (!hasLines && sameHUD && [hud[@"source"] isEqual:@"neteaseLine"])
        target[@"mode"] = @"网易云音乐已发布当前句 · 句时长估算";
    if (sameHUD && [hud[@"source"] isEqual:@"neteaseLocal"])
        target[@"mode"] = [hud[@"neteaseLink"][@"wordLines"] unsignedIntegerValue] > 0 ? @"网易云音乐本机逐字时间轴" : @"网易云音乐本机逐句时间轴";
    if (!hasLines && sameHUD && [hud[@"source"] isEqual:@"net"]) {
        NSString *provider = IKNetProviderName(hud[@"netProvider"]);
        target[@"mode"] = provider ? [NSString stringWithFormat:@"联网时间轴（%@）", provider] : @"联网时间轴";
    }
    if (sameHUD && [hud[@"source"] isEqual:@"qqLocal"])
        target[@"mode"] = [hud[@"qqLink"][@"wordLines"] unsignedIntegerValue] > 0 ? @"QQ 音乐本机逐字时间轴" : @"QQ 音乐本机逐句时间轴";
    // A manual binding points to the source file; it also accepts legacy imported timelines.
    BOOL hasBinding = NO, readableBinding = NO;
    for (NSURL *url in IKImportURLs(bid,target)) {
        NSDictionary *binding = IKSnapshot(url.path);
        if (!IKSameRecording(target,binding)) continue;
        hasBinding = YES;
        if (IKImportedTimeline(binding, [target[@"duration"] doubleValue], NULL)) { readableBinding = YES; break; }
    }
    if (hasBinding) {
        BOOL unreadableInHUD = IKSameRecording(hudRecording,target) && [@[@"bookmark", @"resolve", @"read", @"parse"] containsObject:hud[@"importFailure"] ?: @""];
        target[@"mode"] = readableBinding && !unreadableInHUD ? @"已绑定本地时间轴" : @"已绑定本地时间轴 · 原文件读不到，请重新选择";
    }
    return target;
}

+ (void)requestImportTarget:(void (^)(NSDictionary *))completion {
    dispatch_queue_t main = dispatch_get_main_queue();
    __block BOOL finished = NO;
    void (^finish)(NSDictionary *) = ^(NSDictionary *target) {
        if (!finished) { finished = YES; completion(target); }
    };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC),main,^{ finish(nil); });
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),CFSTR(IKRequestRecordingDarwin),NULL,NULL,true);
    MRMediaRemoteGetNowPlayingApplicationDisplayID(main, ^(NSString *bid) {
        if (finished || !IKSupportedPlayer(bid)) { finish(nil); return; }
        void (^readTarget)(BOOL) = ^(BOOL last) {
            if (finished) return;
            MRMediaRemoteGetNowPlayingInfo(main, ^(CFDictionaryRef result) {
                if (finished) return;
                NSDictionary *info = [(__bridge NSDictionary *)result copy];
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    NSDictionary *target = IKImportTarget(bid, info);
                    dispatch_async(main, ^{
                        if (finished || (!target && !last)) return;
                        MRMediaRemoteGetNowPlayingApplicationDisplayID(main, ^(NSString *current) {
                            finish([bid isEqual:current] ? target : nil);
                        });
                    });
                });
            });
        };
        readTarget(NO);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,600*NSEC_PER_MSEC),main,^{ readTarget(YES); });
    });
}

// 读不到插件的启动记录时，说明白是哪一步断的：插件的目录在不在、里面有哪些我们自己的文件、
// 播放器的应用包里有没有 YcLDD 的 dylib（TrollFools 注入时会把它拷进去）。只列我们自己起的文件名
static NSString *IKPluginPresence(NSString *bid, NSString *playerPath) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *directory = playerPath.stringByDeletingLastPathComponent;
    NSArray *known = @[@"ls", @"lyrics.plist", @"recording.plist", @"clock.plist", IKPlaybackLaunchName, IKPlaybackDiagnosticsName,
                       IKPlaybackHistoryName, IKNativeSyncName, IKPlayerOptionsName, @"host-model.plist"];
    NSMutableArray *present = [NSMutableArray array];
    BOOL isDirectory = NO, exists = [fm fileExistsAtPath:directory isDirectory:&isDirectory] && isDirectory;
    for (NSString *name in known)
        if (exists && [fm fileExistsAtPath:[directory stringByAppendingPathComponent:name]]) [present addObject:name];
    NSString *injected = @"没查到应用包";
    @try {
        Class proxyClass = NSClassFromString(@"LSApplicationProxy");
        SEL makeProxy = NSSelectorFromString(@"applicationProxyForIdentifier:"), bundleURL = NSSelectorFromString(@"bundleURL");
        id proxy = [proxyClass respondsToSelector:makeProxy] ? ((id (*)(id, SEL, id))objc_msgSend)(proxyClass, makeProxy, bid) : nil;
        NSURL *bundle = [proxy respondsToSelector:bundleURL] ? ((id (*)(id, SEL))objc_msgSend)(proxy, bundleURL) : nil;
        if ([bundle isKindOfClass:NSURL.class] && bundle.isFileURL) {
            NSUInteger found = 0;
            NSString *legacyPrefix = [IKLegacyStorageName() stringByAppendingString:@"-"];
            for (NSString *sub in @[@"", @"Frameworks"]) {
                NSString *folder = [bundle.path stringByAppendingPathComponent:sub];
                for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil] ?: @[])
                    if (([name hasPrefix:@"YcLDD-"] || [name hasPrefix:legacyPrefix]) && [name.pathExtension isEqual:@"dylib"]) found++;
            }
            injected = found ? [NSString stringWithFormat:@"找到 %lu 个联动插件", (unsigned long)found]
                             : @"在已检查的目录中未发现联动插件";
        }
    } @catch (__unused NSException *e) {}
    NSString *location = [directory.lastPathComponent isEqual:@"YcLDD"] ? @"Library/YcLDD" : @"旧版联动目录";
    return [NSString stringWithFormat:@"%@ 插件检查：容器里的 %@ %@%@；应用包里%@", bid, location,
            exists ? @"存在" : @"未找到",
            present.count ? [NSString stringWithFormat:@"，有 %@", [present componentsJoinedByString:@"、"]] : @"", injected];
}

static NSString *IKSelectedShapePath(NSString *bundle) {
    if (!IKSupportedPlayer(bundle)) return nil;
    NSString *name = [NSString stringWithFormat:@"selected-lyric-%@.plist",bundle.lowercaseString];
    return [IKDataDir stringByAppendingPathComponent:name];
}

static NSDictionary *IKHUDPlaybackSample(void) {
    NSDictionary *sample = IKSnapshot(IKHUDPlaybackPath());
    id uptime = sample[@"publishedWall"] ? sample[@"publishedAt"] : sample[@"uptime"];
    id wall = sample[@"publishedWall"] ?: sample[@"wall"];
    if (![uptime isKindOfClass:NSNumber.class] || ![wall isKindOfClass:NSNumber.class]) return nil;
    double age = NSProcessInfo.processInfo.systemUptime - [uptime doubleValue];
    double wallAge = NSDate.date.timeIntervalSince1970 - [wall doubleValue];
    return isfinite(age) && isfinite(wallAge) && age >= 0 && fabs(wallAge - age) <= 2 ? sample : nil;
}

static NSString *IKHUDRectSummary(id frame) {
    if (![frame isKindOfClass:NSArray.class] || [frame count] != 4) return @"-";
    for (id value in frame) if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return @"-";
    return [NSString stringWithFormat:@"[%.1f %.1f %.1f %.1f]",
            [frame[0] doubleValue], [frame[1] doubleValue], [frame[2] doubleValue], [frame[3] doubleValue]];
}

static NSString *IKHUDPlaybackSummary(NSDictionary *sample) {
    for (NSString *key in @[@"uptime", @"wall", @"state", @"hiddenRows", @"visible", @"lyricText", @"clock", @"systemPosition",
            @"playing", @"lines", @"selected", @"position", @"selection", @"selectionUptime", @"rate", @"first", @"last"]) {
        id value = sample[key];
        if (![value isKindOfClass:NSNumber.class] || !isfinite([value doubleValue])) return nil;
    }
    double now = NSProcessInfo.processInfo.systemUptime;
    double age = MAX(0, NSDate.date.timeIntervalSince1970 - [sample[@"wall"] doubleValue]);
    double selectionUptime = [sample[@"selectionUptime"] doubleValue];
    NSString *selectionAge = selectionUptime > 0 && selectionUptime <= now
        ? [NSString stringWithFormat:@"%.1f", now - selectionUptime] : @"-";
    NSString *summary = [NSString stringWithFormat:@"悬浮窗播放快照（布局 %.1f 秒前）\n"
            "  clock=%@ systemPosition=%d position=%.3f selection=%.3f selectionAge=%@ rate=%.3f playing=%d\n"
            "  timeline lines=%lu first=%.3f last=%.3f selected=%lu\n"
            "  island state=%ld contentVisible=%d hiddenRows=%lu lyricText=%d lyricRow=%lu",
            age, IKPlaybackClockName([sample[@"clock"] integerValue]), [sample[@"systemPosition"] boolValue],
            [sample[@"position"] doubleValue], [sample[@"selection"] doubleValue], selectionAge, [sample[@"rate"] doubleValue],
            [sample[@"playing"] boolValue], [sample[@"lines"] unsignedLongValue], [sample[@"first"] doubleValue],
            [sample[@"last"] doubleValue], [sample[@"selected"] unsignedLongValue], [sample[@"state"] longValue],
            [sample[@"visible"] boolValue], [sample[@"hiddenRows"] unsignedLongValue], [sample[@"lyricText"] boolValue],
            [sample[@"lyricRow"] isKindOfClass:NSNumber.class] ? [sample[@"lyricRow"] unsignedLongValue] : 0UL];
    if ([@[@"systemLine", @"playerLine", @"qqLine", @"neteaseLine", @"player", @"qqLocal", @"neteaseLocal", @"import", @"legacy", @"net", @"none"] containsObject:sample[@"lyricSource"] ?: @""])
        summary = [summary stringByAppendingFormat:@"\n  lyricSource=%@", sample[@"lyricSource"]];
    if ([sample[@"lyricSource"] isEqual:@"net"] && IKNetProviderName(sample[@"netProvider"]))
        summary = [summary stringByAppendingFormat:@" provider=%@（%@）", sample[@"netProvider"], IKNetProviderName(sample[@"netProvider"])];
    NSDictionary *geometry = [sample[@"geometry"] isKindOfClass:NSDictionary.class] ? sample[@"geometry"] : nil;
    if (!geometry.count) return summary;
    if ([@[@"word", @"wordUnknown", @"line", @"currentOnly", @"upcoming"] containsObject:geometry[@"lyricTiming"] ?: @""])
        summary = [summary stringByAppendingFormat:@"\n  lyricTiming=%@ wordCount=%.0f fillEnabled=%d",
            geometry[@"lyricTiming"], IKNumber(geometry[@"wordCount"]), IKNumber(geometry[@"fillEnabled"]) != 0];
    if ([sample[@"estimatedLine"] isEqual:@YES] && [geometry[@"lyricTiming"] isEqual:@"line"])
        summary = [summary stringByAppendingString:@"（按当前句首次出现的位置估算）"];
    if ([sample[@"networkTimedLine"] isEqual:@YES] && [geometry[@"lyricTiming"] isEqual:@"line"])
        summary = [summary stringByAppendingString:@"（当前句与联网时间轴相符）"];
    if ([geometry[@"contextRows"] isKindOfClass:NSNumber.class])
        summary = [summary stringByAppendingFormat:@"\n  contextRows=%lu", (unsigned long)MIN(16UL, [geometry[@"contextRows"] unsignedIntegerValue])];
    if (geometry[@"visibleBefore"] && geometry[@"visibleAfter"])
        summary = [summary stringByAppendingFormat:@" visibleBefore=%.0f visibleAfter=%.0f",
            MIN(8, MAX(0, IKNumber(geometry[@"visibleBefore"]))), MIN(8, MAX(0, IKNumber(geometry[@"visibleAfter"])))];
    if ([geometry[@"availableBefore"] isKindOfClass:NSNumber.class] && [geometry[@"availableAfter"] isKindOfClass:NSNumber.class])
        summary = [summary stringByAppendingFormat:@" availableBefore=%lu availableAfter=%lu",
            (unsigned long)MIN(8UL, [geometry[@"availableBefore"] unsignedIntegerValue]),
            (unsigned long)MIN(8UL, [geometry[@"availableAfter"] unsignedIntegerValue])];
    NSDictionary *motion = [geometry[@"motion"] isKindOfClass:NSDictionary.class] ? geometry[@"motion"] : nil;
    if (IKNumber(motion[@"intervals"]) >= 2) {
        summary = [summary stringByAppendingFormat:@"\n  最近一次胶囊过渡 preferred=%.0f Hz callback=%.1f Hz maxGap=%.1f ms intervals=%.0f",
                   IKNumber(motion[@"preferred"]), IKNumber(motion[@"callbackHz"]),
                   IKNumber(motion[@"maxGapMs"]), IKNumber(motion[@"intervals"])];
    }
    return [summary stringByAppendingFormat:@"\n  geometry fitted=%d capsule=%@ row=%@ textWidth=%.1f native=%@ cutoutBottom=%.1f",
        IKNumber(geometry[@"fitted"]) != 0, IKHUDRectSummary(geometry[@"capsule"]), IKHUDRectSummary(geometry[@"row"]),
        IKNumber(geometry[@"textWidth"]), IKHUDRectSummary(geometry[@"native"]), IKNumber(geometry[@"cutoutBottom"])];
}

static void IKWaitForHUDPlaybackSnapshot(double requestedAt, void (^completion)(BOOL)) {
    id stamp = IKHUDPlaybackSample()[@"publishedAt"];
    double publishedAt = [stamp isKindOfClass:NSNumber.class] ? [stamp doubleValue] : 0;
    double now = NSProcessInfo.processInfo.systemUptime;
    BOOL received = publishedAt >= requestedAt && publishedAt <= now;
    if (received || now - requestedAt >= IKPlaybackSnapshotTimeout) {
        completion(received);
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        IKWaitForHUDPlaybackSnapshot(requestedAt, completion);
    });
}

+ (void)requestPlaybackSnapshot:(void (^)(BOOL))completion {
    double requestedAt = NSProcessInfo.processInfo.systemUptime;
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(IKRequestHUDPlaybackDarwin), NULL, NULL, true);
    IKWaitForHUDPlaybackSnapshot(requestedAt, completion);
}

+ (NSString *)playbackDiagnosticReport {
    NSString *release = NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?";
    NSMutableArray *parts = [NSMutableArray arrayWithObject:[@"YcLDD 播放诊断 " stringByAppendingString:release]];
    NSDictionary *hud = IKHUDPlaybackSample();
    NSDictionary *bridge = [hud[@"bridge"] isKindOfClass:NSDictionary.class] ? hud[@"bridge"] : nil;
    for (NSString *key in @[@"qqLink", @"neteaseLink"]) {
        NSDictionary *link = hud[key];
        if (![link isKindOfClass:NSDictionary.class]) continue;
        BOOL netease = [key isEqual:@"neteaseLink"];
        NSDictionary *files = @{@"requesting":@"正在读取逐字文件", @"confirming":@"文件已返回，等待确认绑定",
            @"confirmed":@"逐字文件已确认", @"cached":@"复用本曲已确认的文件", @"cachedLines":@"复用本曲已确认的逐句时间轴",
            @"pending":@"插件正在准备原文",
            @"http503":@"插件暂未提供逐字文件（503）", @"requestError":@"逐字文件请求失败",
            @"format":@"逐字文件格式校验失败", @"identity":@"逐字文件曲目信息不一致", @"count":@"逐字文件行数不一致",
            @"line":@"逐字文件行文本不匹配或超长", @"waiting":@"尚未取得已关联的逐字文件"};
        NSString *fileState = files[link[@"file"] ?: @""];
        NSString *document = netease ? nil : IKQQDocumentStatus(link[@"documentMatch"]);
        if (document && ![link[@"ready"] boolValue]) fileState = [@"插件最近一次文档匹配 · " stringByAppendingString:document];
        [parts addObject:[NSString stringWithFormat:@"%@ %@ matched=%d ready=%d wordLines=%lu%@",
            netease ? @"网易云本机联动" : @"QQ 本机联动", netease ? IKNeteaseStateMessage(link[@"state"]) : QLSStateMessage(link[@"state"]),
            [link[@"matched"] boolValue], [link[@"ready"] boolValue], (unsigned long)[link[@"wordLines"] unsignedIntegerValue],
            fileState ? [@" · " stringByAppendingString:fileState] : @""]];
    }
    for (NSString *bid in @[@"com.tencent.QQMusic",@"com.netease.cloudmusic"]) {
        NSString *path = IKPlayerLyricsPath(bid);
        NSDictionary *launch = IKSnapshot(IKAdjacentFile(path,IKPlaybackLaunchName));
        // The local HTTP plugins do not create legacy adapter records.
        NSDictionary *link = hud[IKLinkPlayerFor(bid) == IKLinkNetease ? @"neteaseLink" : @"qqLink"];
        if (link && !launch && !IKSnapshot(IKAdjacentFile(path,IKNativeSyncName)))
            continue;
        NSDictionary *phases = @{@"loaded":@"已加载，等待播放器前台及首次采样", @"idle":@"采样成功，暂未播放",
            @"sampling":@"收到播放信息", @"read-error":@"读取播放信息异常", @"sample-error":@"处理播放样本异常",
            @"invalid-metadata":@"播放器返回了不支持的元数据类型",
            @"safe-mode":@"插件连续两次加载或开始工作后很快退出，已暂停工作（6 小时后或更换插件后重试）"};
        BOOL sameApp = [launch[@"bundleID"] isKindOfClass:NSString.class] && [launch[@"bundleID"] caseInsensitiveCompare:bid] == NSOrderedSame;
        NSString *phase = sameApp && [launch[@"phase"] isKindOfClass:NSString.class] ? phases[launch[@"phase"]] : nil;
        NSString *when = @"";
        double stamp = [launch[@"wall"] isKindOfClass:NSNumber.class] ? [launch[@"wall"] doubleValue] : 0;
        if (phase && isfinite(stamp) && stamp > 0 && stamp < 1e11) {
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:stamp];
            when = [@" " stringByAppendingString:[[NSISO8601DateFormatter new] stringFromDate:date]];
        }
        NSString *version = phase ? [@" 播放器版本=" stringByAppendingString:IKPlayerVersion(launch[@"version"])] : @"";
        NSString *denied = path ? IKReadDenied(IKAdjacentFile(path,IKPlaybackLaunchName)) : nil;
        NSString *missing = denied ? [@"启动记录存在，但" stringByAppendingString:denied] : @"未读到启动记录";
        [parts addObject:[NSString stringWithFormat:@"%@ 适配器最后记录=%@%@%@",
            [bid stringByAppendingString:@" 旧版联动插件"], phase ?: (path ? missing : @"播放器容器不可用"), when, version]];
        if ([bridge[@"app"] isKindOfClass:NSString.class] && [bridge[@"app"] caseInsensitiveCompare:bid] == NSOrderedSame) {
            NSDictionary *status = [bridge[@"status"] isKindOfClass:NSDictionary.class] ? bridge[@"status"] : nil;
            NSString *brief = IKLyricTransportSummary(status);
            if (brief) {
                double readAt = IKNumber(bridge[@"uptime"]), age = NSProcessInfo.processInfo.systemUptime - readAt;
                NSString *ageText = readAt > 0 && age >= 0 ? [NSString stringWithFormat:@"%.1f", age] : @"-";
                [parts addObject:[NSString stringWithFormat:@"%@ 歌词桥接=%@（悬浮窗 %@ playing=%d retainedTimeline=%d readAge=%@）",
                    bid, [status[@"stage"] isEqual:@"ok"] ? @"内存" : @"未收到新包", brief,
                    [bridge[@"playing"] isEqual:@YES], [bridge[@"retainedTimeline"] isEqual:@YES], ageText]];
            }
            NSDictionary *clock = [hud[@"pluginClock"] isKindOfClass:NSDictionary.class] ? hud[@"pluginClock"] : nil;
            if ([@[@"metadata", @"item"] containsObject:clock[@"source"] ?: NSNull.null])
                [parts addObject:[NSString stringWithFormat:@"%@ 插件时钟来源=%@ 进度=%.2fs 速率=%.2f",
                    bid, clock[@"source"], IKNumber(clock[@"position"]), IKNumber(clock[@"rate"])]];
        } else if (phase) {
            [parts addObject:[NSString stringWithFormat:@"%@ 歌词桥接=悬浮窗未采样", bid]];
        }
        NSString *history = path ? IKDiagnosticHistory([NSURL fileURLWithPath:path.stringByDeletingLastPathComponent],bid) : nil;
        if (!history) history = IKDiagnosticSummary(IKSnapshot(IKAdjacentFile(path,IKPlaybackDiagnosticsName)),bid,
                                                   NSProcessInfo.processInfo.systemUptime,NSDate.date.timeIntervalSince1970);
        [parts addObject:history ?: @"未读到可用的播放器采样。"];
        if (path && !phase) [parts addObject:IKPluginPresence(bid, path)];
        NSString *native = IKNativeSyncSummary(IKSnapshot(IKAdjacentFile(path,IKNativeSyncName)),bid);
        if (native) [parts addObject:native];
        NSString *file = IKFileShapeSummary(IKSnapshot(IKSelectedShapePath(bid)));
        if (file) [parts addObject:[NSString stringWithFormat:@"%@ selected/%@",bid,file]];
    }
    [parts addObject:IKHUDPlaybackSummary(hud) ?: (hud ? @"悬浮窗已应答，尚无歌词布局快照。" : @"未读到本次开机的悬浮窗播放快照。")];
    // Older HUDs already recorded these events. Export only known fields, never free-form log lines.
    NSURL *url = [NSURL fileURLWithPath:[IKDataDir stringByAppendingPathComponent:@"island.log"]];
    NSString *log = [[NSString alloc] initWithData:IKReadLyricFile(url) ?: [NSData data] encoding:NSUTF8StringEncoding];
    NSString *pattern = @"(?m)^\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2} (?:recording app=(?:com\\.tencent\\.QQMusic|com\\.netease\\.cloudmusic) externalID=[01] persistentID=[01] queueIndex=[01]"
        "|lyric field=[0-3]|HUD playback snapshot write failed"
        "|lyric gap seconds=\\d{1,8}\\.\\d clock=(?:system|item|metadata|estimated) position=-?\\d{1,8}\\.\\d{3} lines=\\d{1,4}(?: phase=(?:before|between|after) first=\\d{1,8}\\.\\d{3} last=\\d{1,8}\\.\\d{3})?"
        "|lyric hidden seconds=\\d{1,8}\\.\\d state=(?:2|4) selected=\\d{1,4} row=[12] hiddenRows=[0-3] contentVisible=[01] lyricText=[01]"
        "|lyric bridge app=(?i:com\\.tencent\\.qqmusic|com\\.netease\\.cloudmusic) stage=[a-z-]{1,24} errno=\\d{1,3} playing=[01]"
        "|lyric import app=(?i:com\\.tencent\\.qqmusic|com\\.netease\\.cloudmusic) stage=(?:bookmark|resolve|read|parse)"
        "|interaction tap state=[0-5] notif=[01]|interaction longPress state=(?:compact|lyric|hang)|record yield reason=(?:tap|longPress|dot)|notif fly orientation=[0-4] lane=(?:[0-2](?: from=queue)?|queued dropped=[0-9]{1,3})|notif fly skipped reason=emptyStage"
        "|touch passthrough=[01] supported=[01]|touch displayOnly=[01]|player files unreadable errno=\\d{1,3}|windowLevel applied=\\d{1,12} context=\\d{1,12}"
        "|glass material=((?:classic|mesh|meshConfigured|sampledMesh|displacementConfigured|rimResample|surfaceResample|thermalSurface|nativeClear|reduced|thermal|thermalRim|unavailable)(?: reason=(?:mapFilter|mapKeysMissing|mapInputs|mapSetup|mapAllocation|mapApply|mapReadback|rimParameters|maskSubtract|thermalSerious|thermalCritical))?(?: parameters=readback visual=unverified)?)"
        "|system island monitor: (?:started|class unavailable, using worst-case widths)"
        "|system island frames:(?: \\{\\{-?[0-9.]{1,8}, -?[0-9.]{1,8}\\}, \\{[0-9.]{1,8}, [0-9.]{1,8}\\}\\}){0,4}"
        "|lyrics timeline app=(?i:com\\.tencent\\.qqmusic|com\\.netease\\.cloudmusic) source=[A-Za-z]{1,24}(?: key=[A-Za-z0-9_.-]{1,96})? lines=\\d{1,4}(?: karaoke=[01])?"
        "(?: reload=(?:initial|(?:app|recording|imports|qqOn|qqOff|qqRevision|neOn|neOff|neRevision|player|legacy|network)"
        "(?:,(?:app|recording|imports|qqOn|qqOff|qqRevision|neOn|neOff|neRevision|player|legacy|network)){0,6}))?"
        "(?: (?:qq|ne)Drop=(?:preview|unavailable|capture|identity|session|noScore|noClock))?"
        "(?: netDrop=(?:disabled|session|identity|noClock|unconfirmed|localConflict|qq|ne|noScore))?"
        "|net lyrics app=(?i:com\\.tencent\\.qqmusic|com\\.netease\\.cloudmusic) provider=(?:qq|netease) result=(?:hit|miss|error|cached) lines=\\d{1,4} dt=(?:-|\\d{1,3}\\.\\d)(?: reason=(?:no-match|no-lyrics|no-timeline|lyric-mismatch|instrumental|api|http|network|bad-response|bad-request))?)$";
    NSRegularExpression *events = [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil];
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    NSString *lastMaterial = nil;
    NSString *lastMaterialLine = nil;
    for (NSTextCheckingResult *match in log ? [events matchesInString:log options:0 range:NSMakeRange(0,log.length)] : nil) {
        NSRange mode = [match rangeAtIndex:1];
        if (mode.location != NSNotFound) {
            NSString *material = [log substringWithRange:mode];
            // Keep the newest timestamp for a repeated configuration without
            // spending more history slots on it.
            if ([material isEqual:lastMaterial]) [entries removeObject:lastMaterialLine];
            lastMaterial = material;
            lastMaterialLine = [log substringWithRange:match.range];
        }
        if (entries.count == 40) [entries removeObjectAtIndex:0];
        [entries addObject:[log substringWithRange:match.range]];
    }
    if (lastMaterialLine && ![entries containsObject:lastMaterialLine])
        [parts addObject:[@"玻璃材质上次记录 " stringByAppendingString:lastMaterialLine]];
    [parts addObject:entries.count ? @"悬浮窗最近的播放与切换记录" : @"悬浮窗尚无可导出的播放或切换记录。"];
    [parts addObjectsFromArray:entries];
    return [parts componentsJoinedByString:@"\n"];
}

// 设置页“歌词来源”里显示的插件状态：每个播放器一行
+ (NSArray<NSString *> *)playerPluginStatus {
    NSMutableArray *lines = [NSMutableArray array];
    NSDictionary *hud = IKReadLiveLyrics(IKActiveRecordingDirectory());
    NSDictionary *names = @{@"com.tencent.QQMusic":@"QQ 音乐", @"com.netease.cloudmusic":@"网易云音乐"};
    double wall = NSDate.date.timeIntervalSince1970;
    for (NSString *bid in @[@"com.tencent.QQMusic", @"com.netease.cloudmusic"]) {
        BOOL netease = IKLinkPlayerFor(bid) == IKLinkNetease;
        NSDictionary *link = hud[netease ? @"neteaseLink" : @"qqLink"];
        if ([link isKindOfClass:NSDictionary.class]) {
            NSString *state = netease ? IKNeteaseStateMessage(link[@"state"]) : QLSStateMessage(link[@"state"]);
            NSString *timing = [link[@"ready"] boolValue]
                ? ([link[@"wordLines"] unsignedIntegerValue] ? @" · 逐字时间轴" : @" · 逐句时间轴") : @"";
            // A failed loopback connection says nothing about an installed legacy adapter.
            if (netease && ![link[@"ready"] boolValue] &&
                [@[@"connecting", @"connection_error", @"reconnecting", @"invalid_response",
                   @"plugin_upgrade_required"] containsObject:link[@"state"] ?: @""]) {
                NSString *path = IKPlayerLyricsPath(bid);
                NSDictionary *legacy = path ? IKSnapshot(IKAdjacentFile(path,IKNativeSyncName)) : nil;
                NSString *brief = IKNativeSyncBrief(legacy,bid,wall);
                if (brief) state = [NSString stringWithFormat:@"旧版联动%@。NE-YcLDD：%@",brief,state];
            }
            [lines addObject:[NSString stringWithFormat:@"%@：%@%@", names[bid], state, timing]];
            continue;
        }
        NSString *path = IKPlayerLyricsPath(bid);
        if (!path) continue; // 没装这个播放器
        NSDictionary *native = IKSnapshot(IKAdjacentFile(path,IKNativeSyncName));
        NSString *brief = IKNativeSyncBrief(native, bid, wall);
        // 0.6.8 的“内部歌词”会包住播放器里每句、每帧都调用的方法，真机上（#191）播放器之后在后台被结束，0.7.0 改了
        NSString *build = IKPlayerVersion(native[@"build"]);
        if (brief && ![build isEqual:@"?"]) {
            if ([build compare:@"0.7.0" options:NSNumericSearch] == NSOrderedAscending)
                brief = [brief stringByAppendingString:@"。这是旧版插件，请换成与主 App 同版本的插件（旧版可能让播放器在后台被结束）"];
            else if ([build compare:@"0.7.1" options:NSNumericSearch] == NSOrderedAscending)
                brief = [brief stringByAppendingString:@"。请换成与主 App 同版本的插件，以支持逐字填色"];
            else if ([build compare:@"0.7.2" options:NSNumericSearch] == NSOrderedAscending)
                brief = [brief stringByAppendingString:@"。请换成与主 App 同版本的插件，以修正切歌时串词"];
            else if ([build compare:@"0.7.3" options:NSNumericSearch] == NSOrderedAscending)
                brief = [brief stringByAppendingString:@"。请换成与主 App 同版本的插件，以同步流媒体播放进度"];
        }
        if (!brief) {
            NSDictionary *launch = IKSnapshot(IKAdjacentFile(path,IKPlaybackLaunchName));
            NSString *denied = IKReadDenied(IKAdjacentFile(path,IKNativeSyncName)) ?: IKReadDenied(IKAdjacentFile(path,IKPlaybackLaunchName));
            if (denied)
                brief = [NSString stringWithFormat:@"插件记录无法读取：%@。当前加载状态未知", denied];
            else brief = [launch[@"phase"] isKindOfClass:NSString.class]
                ? @"有启动记录，尚未读到即时上报记录"
                : @"暂无本机联动状态，播放时可查看连接情况";
        }
        [lines addObject:[NSString stringWithFormat:@"%@：%@", names[bid], brief]];
    }
    return lines;
}

// The settings file picker supplies the root. Only shapes leave this method.
+ (NSString *)sampleReportAtURL:(NSURL *)folder {
    NSNumber *isDirectory = nil, *symlink = nil;
    if (!folder.isFileURL || ![folder getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:nil] || !isDirectory.boolValue ||
        ![folder getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:nil] || symlink.boolValue) return nil;
    NSArray *keys = @[NSURLIsDirectoryKey, NSURLIsSymbolicLinkKey, NSURLIsRegularFileKey];
    __block NSUInteger unreadable = 0;
    NSDirectoryEnumerator<NSURL *> *walk = [NSFileManager.defaultManager enumeratorAtURL:folder includingPropertiesForKeys:keys
        options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
        errorHandler:^BOOL(NSURL *url, NSError *error) { unreadable++; return YES; }];
    if (!walk) return nil;
    NSUInteger checked = 0;
    BOOL limited = NO;
    NSMutableArray<NSString *> *rows = [NSMutableArray array];
    for (NSURL *url in walk) {
        if (checked == 256 || rows.count == 32) { limited = YES; break; }
        checked++;
        NSDictionary *attrs = [url resourceValuesForKeys:keys error:nil];
        if (!attrs) { unreadable++; continue; }
        if ([attrs[NSURLIsSymbolicLinkKey] boolValue]) continue;
        if ([attrs[NSURLIsDirectoryKey] boolValue]) {
            if (walk.level >= 3) { [walk skipDescendants]; limited = YES; }
            continue;
        }
        if (![attrs[NSURLIsRegularFileKey] boolValue]) continue;
        NSMutableArray *path = [NSMutableArray arrayWithObject:@"<sample>"];
        BOOL matches = IKLyricSymbol(folder.lastPathComponent) || IKLyricSymbol(url.lastPathComponent);
        NSArray *components = url.pathComponents;
        for (NSUInteger i = components.count - walk.level; i+1 < components.count; i++) {
            BOOL lyric = IKLyricSymbol(components[i]);
            matches |= lyric;
            [path addObject:lyric ? @"<lyric-dir>" : @"<dir>"];
        }
        if (!matches) continue;
        NSString *shape = IKFileShapeSummary(IKLyricFileShape(url));
        if (!shape) { unreadable++; continue; }
        [path addObject:shape];
        [rows addObject:[path componentsJoinedByString:@"/"]];
    }
    [rows sortUsingSelector:@selector(compare:)];
    NSString *summary = [NSString stringWithFormat:@"sample folder checked=%lu matched=%lu unreadable=%lu limited=%d",
                         (unsigned long)checked,(unsigned long)rows.count,(unsigned long)unreadable,limited];
    [rows insertObject:summary atIndex:0];
    return [rows componentsJoinedByString:@"\n"];
}

+ (NSString *)importLyricsAtURL:(NSURL *)url target:(NSDictionary *)target {
    NSArray<NSURL *> *candidates = IKImportURLs(target[@"bundleID"],target);
    NSURL *dest = candidates.firstObject;
    // Keep a no-external-ID binding discoverable on replay if the player later generates a different ID.
    if (![target[@"externalID"] length] && candidates.count > 1 && ![target[@"unstablePersistentID"] isEqual:@YES]) {
        NSURL *metadataURL = candidates.lastObject;
        NSDictionary *old = IKSnapshot(metadataURL.path);
        if (!IKSnapshot(dest.path) && (!old || IKSameRecording(target,old))) dest = metadataURL;
    }
    if (!dest || !IKSupportedPlayer(target[@"bundleID"])) return @"未识别当前歌曲";
    NSDictionary *shape = IKLyricFileShape(url);
    if (shape && [NSFileManager.defaultManager createDirectoryAtPath:IKDataDir withIntermediateDirectories:YES attributes:nil error:nil])
        [shape writeToFile:IKSelectedShapePath(target[@"bundleID"]) atomically:YES];
    NSData *bytes = IKReadLyricFile(url);
    if (!bytes) return @"文件读不到或超过 512 KB";
    NSString *text = IKDecodeLyricText(bytes);
    if (!text) return @"无法读取歌词编码，请选择 UTF-8、UTF-16 或 GBK 系列的文本文件";
    NSArray *lines = IKParseTimedLyrics(text, [target[@"duration"] doubleValue]);
    if (!lines.count) return @"文件里没有可用的时间标签，请选明文 LRC、QRC 或 YRC";
    NSData *bookmark = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                      relativeToURL:nil error:nil];
    if (!bookmark.length || bookmark.length > IKMaxLyricBytes) return @"无法引用原文件，请在“文件”里选可长期读取的歌词文件";
    NSMutableDictionary *d = [target mutableCopy];
    [d removeObjectForKey:@"mode"];
    d[@"bookmark"] = bookmark;
    NSData *plist = [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (!plist || plist.length > IKMaxLyricBytes ||
        ![NSFileManager.defaultManager createDirectoryAtURL:dest.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil] ||
        ![plist writeToURL:dest options:NSDataWritingAtomic error:nil]) return @"歌词文件引用未能保存";
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(IKLyricsChangedDarwin), NULL, NULL, true);
    return nil;
}
+ (NSString *)removeImport:(NSDictionary *)target {
    NSArray *urls = IKImportURLs(target[@"bundleID"],target);
    if (!urls.count || !IKSupportedPlayer(target[@"bundleID"])) return @"未识别当前歌曲";
    for (NSURL *url in urls) {
        if (!IKSameRecording(target,IKSnapshot(url.path))) continue;
        NSError *error = nil;
        if (![NSFileManager.defaultManager removeItemAtURL:url error:&error] && error.code != NSFileNoSuchFileError)
            return @"歌词未能移除";
    }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFSTR(IKLyricsChangedDarwin), NULL, NULL, true);
    return nil;
}
@end
