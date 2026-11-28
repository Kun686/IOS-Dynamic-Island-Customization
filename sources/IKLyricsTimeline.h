#import <Foundation/Foundation.h>

#define IKLyricsChangedDarwin "com.islandkit.lyrics/changed"
#define IKClockChangedDarwin "com.islandkit.lyrics/clock"
#define IKRecordingChangedDarwin "com.islandkit.lyrics/recording"
#define IKRequestRecordingDarwin "com.islandkit.lyrics/request-recording"
#define IKMaxLyricBytes (512 * 1024)

NSString *IKLyricString(id value, NSUInteger limit);
NSDictionary *IKTrackIdentity(id externalID, id persistentID, id title, id artist, double duration);
NSDictionary *IKReportedTrack(id externalID, id persistentID, id title, id artist, id duration, BOOL live);
BOOL IKConflictingRecordingIDs(NSDictionary *a, NSDictionary *b);
BOOL IKSameRecording(NSDictionary *a, NSDictionary *b);
NSString *IKRecordingFile(NSString *bundleID, NSDictionary *track);
NSArray<NSDictionary *> *IKParseTimedLyrics(NSString *text, double duration);
NSArray<NSDictionary *> *IKNormalizeLyricLines(NSArray *lines, BOOL milliseconds, double duration);
NSUInteger IKNextLyricIndex(NSArray<NSDictionary *> *lines, double position);
NSUInteger IKCurrentLyricIndex(NSArray<NSDictionary *> *lines, double position);
NSData *IKReadLyricFile(NSURL *url);

NSString *IKDecodeLyricText(NSData *data);
NSArray<NSString *> *IKRecordingFilenames(NSString *bundle, NSDictionary *track);

// 比较两句歌词是否相同用的归一化：全半角（NFKC）、大小写，去掉空白和标点
NSString *IKLyricFold(NSString *text);

// The baseline stays fixed while car lyrics change the raw display fields.
@interface IKRecordingTracker : NSObject
@property(nonatomic, readonly, copy) NSDictionary *recording;
@property(nonatomic, readonly, copy) NSString *carLyric;
@property(nonatomic, readonly) double lyricUpdatedAt;
@property(nonatomic, readonly) NSInteger lyricField;
// 选中 lyricField 的依据，只写进诊断：
//   only-changed 这次只有它变了；established 两个字段同时变，沿用已认定的；both-changed 两个字段第一次同时变，先取歌手；
//   first-seen 两字段错位滚动，取新句子最先出现的字段；timeline 用整首时间轴按播放位置判断；
//   timeline-earlier 沿用前面曲目里时间轴判断出的字段；player 采用播放器插件的判断
@property(nonatomic, readonly, copy) NSString *lyricBasis;
// 两字段错位滚动（一个字段的新值等于另一个字段的旧值）时，新句子最先出现的字段：1 标题 2 歌手 3 专辑；0 = 没见过
@property(nonatomic, readonly) NSInteger staggerLead;
// 标题、歌手、专辑当前的值；和基线相同、或只是“歌名 - 歌手”这类曲目标签的位置是空串
@property(nonatomic, readonly, copy) NSArray<NSString *> *dynamicFields;
- (BOOL)observe:(NSDictionary *)raw album:(NSString *)album queueIndex:(NSNumber *)index
       position:(NSNumber *)position bundle:(NSString *)bundle;
// 用整首时间轴按播放位置给各字段记一票：这个字段现在显示的是时间轴上的上一句、当前句还是下一句。
// 只在显示字段刚变化、position 来自同一次发布时调用。票数够了以后 lyricField 以它为准
- (void)voteWithTimeline:(NSArray<NSDictionary *> *)lines position:(double)position;
// 采用另一侧（播放器插件）用时间轴判断出的字段；0 = 取消
- (void)adoptTimelineField:(NSInteger)field;
// 字段判断的依据：只有编号和计数，没有歌词文本
- (NSDictionary *)fieldEvidence;
- (NSDictionary *)snapshotAtUptime:(double)uptime wall:(double)wall;
- (BOOL)writeSnapshotTo:(NSURL *)file canonical:(NSDictionary *)canonical force:(BOOL)force;
@end

NSString *IKFreshPlayerLyric(NSDictionary *snapshot, IKRecordingTracker *local, NSDictionary *raw);
NSDictionary *IKLiveRecording(NSDictionary *snapshot, NSString *bundle, NSDictionary *raw,
                              NSNumber *index, NSString *pairedSession, double uptime, double wall);

// Read a public AVPlayerItem timebase sample from the same active recording and boot.
BOOL IKPlayerPosition(NSDictionary *sample, NSString *bundle, NSDictionary *track, BOOL playing,
                      double uptime, double wall, double *position, double *rate);

// A player's last elapsed-time sample may be repeated verbatim on pause and resume.
@interface IKPlaybackClock : NSObject
- (void)updatePosition:(NSNumber *)sample stamp:(NSDate *)stamp playing:(BOOL)playing
                  rate:(double)rate sameTrack:(BOOL)same wall:(NSDate *)wall uptime:(double)uptime;
- (double)positionAt:(double)uptime;
@property (nonatomic, readonly) double speed;
@end
