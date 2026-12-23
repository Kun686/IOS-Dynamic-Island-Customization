#import <UIKit/UIKit.h>

extern NSString *const IKMusicDidChangeNotification;
#import "IKLyricsTimeline.h"

// 封装系统“正在播放”信息
@interface IKMusicCenter : NSObject
+ (instancetype)shared;
- (void)start;
- (void)refresh;

@property (nonatomic, readonly, copy) NSString *title;
@property (nonatomic, readonly, copy) NSString *artist;
@property (nonatomic, readonly, copy) NSString *album;
@property (nonatomic, readonly, strong) UIImage *artwork;
@property (nonatomic, readonly) BOOL isPlaying;
@property (nonatomic, readonly) BOOL hasTrack;
@property (nonatomic, readonly) double duration;

// 可选的 TrollFools 歌词桥接。播放器插件用本地套接字交接当前曲目的内存时间轴。
// 仍能读取旧插件快照及用户提供的本地时间轴。
// 没有有效桥接数据时，控制器继续使用 MediaRemote。
@property (nonatomic, readonly) BOOL lyricsBridgeActive;
@property (nonatomic, readonly, copy) NSString *bridgeLyric;
@property (nonatomic, readonly, copy) NSString *bridgeNextLyric;
@property (nonatomic, readonly) NSUInteger nextLyricLineNumber; // One-based, zero after the final cue.
@property (nonatomic, readonly, copy) NSString *bridgeTitle;
@property (nonatomic, readonly) double bridgeLyricElapsed;
@property (nonatomic, readonly) double bridgeLyricDuration;
// 当前这一句里每个字的时间（相对这一句开始，秒）：start、end、location、length。只有整句时间时为 nil
@property (nonatomic, readonly, copy) NSArray<NSDictionary *> *bridgeLyricWords;
// Nearest first. A local single line can borrow neighbors from a score matched at the playhead.
- (NSArray<NSString *> *)contextBeforeLyric:(BOOL)before;
@property (nonatomic, readonly) NSUInteger lyricLineNumber; // One-based in the selected score, zero between cues.
@property (nonatomic, readonly, copy) NSString *lyricTimelineID; // Line numbers are comparable only within this loaded score.
- (BOOL)refreshLyricsBridge;
// 用已缓存的时间轴推进当前句，不读文件；由悬浮窗的 0.25 秒计时器调用。
- (void)advanceLyricsBridge;
// 微调改动时立即重选当前句，并重排下一次换句。
- (void)refreshLyricTiming;

@property (nonatomic, readonly) double playbackSpeed;
@property (nonatomic, readonly, copy) NSDictionary *recording;
@property (nonatomic, readonly, copy) NSString *reportedLyric;
// 最近一次上报的单句，供时间轴在当前播放位置没有歌词时使用。
@property (nonatomic, readonly, copy) NSString *recentReportedLyric;
// Fallback when the timeline has no current row. Start and duration are in song seconds.
@property (nonatomic, readonly, copy) NSDictionary *reportedLyricCue;
// A lyric was visible recently in this stretch of uninterrupted playback.
@property (nonatomic, readonly) BOOL inBriefLyricGap;
// 记录实际排版状态。lyricRow 为 0 时当前样式不显示歌词。
- (void)recordHUDPlaybackState:(NSInteger)state hiddenRows:(NSUInteger)hiddenRows visible:(BOOL)visible
                     lyricText:(BOOL)lyricText lyricRow:(NSUInteger)lyricRow geometry:(NSDictionary *)geometry;
+ (void)requestPlaybackSnapshot:(void (^)(BOOL received))completion NS_SWIFT_NAME(requestPlaybackSnapshot(completion:));
+ (NSString *)playbackDiagnosticReport NS_SWIFT_NAME(playbackDiagnosticReport());
+ (NSString *)sampleReportAtURL:(NSURL *)folder NS_SWIFT_NAME(sampleReport(at:));
// 已安装的播放器各一行：插件有没有接入、内部歌词功能的状态。读播放器容器里插件写的状态文件
+ (NSArray<NSString *> *)playerPluginStatus NS_SWIFT_NAME(playerPluginStatus());
+ (void)requestImportTarget:(void (^)(NSDictionary *target))completion NS_SWIFT_NAME(importTarget(completion:));
+ (NSString *)importLyricsAtURL:(NSURL *)url target:(NSDictionary *)target NS_SWIFT_NAME(importLyrics(at:target:));

+ (NSString *)removeImport:(NSDictionary *)target NS_SWIFT_NAME(removeImport(for:));

// 按上报的进度、时间戳和速率推算当前播放位置（秒）
- (double)currentElapsed;
@end
