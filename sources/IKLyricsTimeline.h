#import <Foundation/Foundation.h>
#import <sys/types.h>

#define IKLyricsChangedDarwin "com.ycldd.lyrics/changed"
#define IKClockChangedDarwin "com.ycldd.lyrics/clock"
#define IKRecordingChangedDarwin "com.ycldd.lyrics/recording"
#define IKRequestRecordingDarwin "com.ycldd.lyrics/request-recording"
#define IKMaxLyricBytes (512 * 1024)

NSString *IKLyricString(id value, NSUInteger limit);
NSDictionary *IKTrackIdentity(id externalID, id persistentID, id title, id artist, double duration);
NSDictionary *IKReportedTrack(id externalID, id persistentID, id title, id artist, id duration, BOOL live);
BOOL IKConflictingRecordingIDs(NSDictionary *a, NSDictionary *b);
BOOL IKSameRecording(NSDictionary *a, NSDictionary *b);
NSString *IKRecordingFile(NSString *bundleID, NSDictionary *track);
// 每一行：text、start、end、displayEnd、clearAfter；QRC / YRC 这类卡拉 OK 歌词还有 words：
// 每个字的 start、end（秒，整首歌里的绝对时间）和它在 text 里的 location、length（UTF-16）。岛按它逐字填色
NSArray<NSDictionary *> *IKParseTimedLyrics(NSString *text, double duration);
// A single-language original can contain several credits at the same timestamp.
NSArray<NSDictionary *> *IKNormalizeOriginalLines(NSArray *lines, double duration);
NSArray<NSDictionary *> *IKNormalizeLyricLines(NSArray *lines, BOOL milliseconds, double duration);
// 带每个字时间的行数
NSUInteger IKKaraokeLineCount(NSArray<NSDictionary *> *lines);
NSUInteger IKNextLyricIndex(NSArray<NSDictionary *> *lines, double position);
NSUInteger IKCurrentLyricIndex(NSArray<NSDictionary *> *lines, double position);
NSData *IKReadLyricFile(NSURL *url);

// A private Unix socket in the player's data container carries the current snapshot.
@interface IKLiveLyricsPublisher : NSObject
- (instancetype)initWithDirectory:(NSURL *)directory;
- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)readerUID;
- (instancetype)initWithDirectory:(NSURL *)directory readerUID:(uid_t)readerUID status:(NSDictionary **)status;
- (BOOL)publishSnapshot:(NSDictionary *)snapshot;
@end
NSDictionary *IKReadLiveLyrics(NSURL *directory);
NSDictionary *IKReadLiveLyricsWithStatus(NSURL *directory, NSDictionary **status);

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
// 车载歌词所在的字段：1 标题 2 歌手 3 专辑；0 = 还没认出来。
// 两个字段同时变化时：还没认定字段的话，先排除“歌名 - 歌手”这类曲目标签；
// 一个字段的新值正好是另一个字段上一次的值（两个字段错开一句滚动）时，取走在前面的那个字段
- (BOOL)observe:(NSDictionary *)raw album:(NSString *)album queueIndex:(NSNumber *)index
       position:(NSNumber *)position bundle:(NSString *)bundle;
- (NSDictionary *)snapshotAtUptime:(double)uptime wall:(double)wall;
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
