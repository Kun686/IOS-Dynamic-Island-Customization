#import <Foundation/Foundation.h>
#import "QLSClient.h"
#import "QLSProtocol.h"
#import "IKQQMusicLink.h"
#import "qqmusic-link-fixture.h"

static void check(BOOL ok, NSString *message) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", message.UTF8String); exit(1); }
}

int main(int argc, const char **argv) { @autoreleasepool {
    NSDictionary *fixture = QQFixture(NSProcessInfo.processInfo.systemUptime, 1500, 1);
    NSData *data = [NSJSONSerialization dataWithJSONObject:fixture options:0 error:nil];
    if (argc == 2 && strcmp(argv[1], "--fixture") == 0) {
        fwrite(data.bytes, 1, data.length, stdout);
        return 0;
    }
    check(QLSReadSnapshot(data, nil) != nil, @"atomic wire snapshot");
    check(IKQQMusicTimeline(fixture)[@"lines"][0][@"words"] == nil, @"real snapshot without word_spans must allow sentence fill");
    NSData *characters = QQCharacterFixture();
    check(QLSValidateCharacterFile(characters, nil), @"real reference character file is valid");
    NSDictionary *timeline = IKQQMusicTimelineWithCharacters(fixture, characters);
    check([timeline[@"lines"][0][@"words"] count] == 3, @"characters and shared groups become source intervals");
    check([timeline[@"lines"][0][@"words"][2][@"location"] isEqual:@2] &&
          [timeline[@"lines"][0][@"words"][2][@"length"] isEqual:@2] &&
          fabs([timeline[@"lines"][0][@"words"][2][@"end"] doubleValue] - 2.4) < 0.00001,
          @"the shared group keeps its original timing");
    check(timeline[@"lines"][1][@"words"] == nil, @"untimed row uses sentence fill");
    check(![timeline[@"revision"] isEqual:IKQQMusicTimeline(fixture)[@"revision"]], @"character arrival reloads the HUD timeline");

    __block NSMutableDictionary *file = [[NSJSONSerialization JSONObjectWithData:characters options:NSJSONReadingMutableContainers error:nil] mutableCopy];
    NSData *(^encode)(void) = ^NSData *{ return [NSJSONSerialization dataWithJSONObject:file options:0 error:nil]; };
    file[@"title"] = @"different song";
    check(!IKQQMusicTimelineWithCharacters(fixture, encode()), @"mismatched title rejected");
    file[@"title"] = @"手机联动测试"; file[@"artist"] = @"different singer";
    check(!IKQQMusicTimelineWithCharacters(fixture, encode()), @"mismatched artist rejected");
    file[@"artist"] = @"自编测试";
    file[@"lyrics"][1] = @"different line";
    check(!IKQQMusicTimelineWithCharacters(fixture, encode()), @"every line must match the snapshot");
    file[@"lyrics"][1] = @"第二句随进度出现";
    [file[@"lyrics"] removeLastObject]; [file[@"timing"] removeLastObject];
    check(!IKQQMusicTimelineWithCharacters(fixture, encode()), @"line count must match");
    file[@"lyrics"] = NSNull.null; file[@"timing"] = NSNull.null;
    check(!IKQQMusicTimelineWithCharacters(fixture, encode()), @"pending file is retried, not accepted as complete");

    file = [[NSJSONSerialization JSONObjectWithData:characters options:NSJSONReadingMutableContainers error:nil] mutableCopy];
    NSMutableArray *backward = [NSMutableArray array];
    NSString *second = file[@"lyrics"][1];
    [second enumerateSubstringsInRange:NSMakeRange(0,second.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *piece, NSRange range, NSRange enclosing, BOOL *stop) {
            NSUInteger ms = range.location == 0 ? 7000 : 6000 + range.location * 10;
            [backward addObject:@[piece, @(ms), @(ms + 10)]];
        }];
    file[@"timing"][1] = @{@"characters":backward};
    NSDictionary *partial = IKQQMusicTimelineWithCharacters(fixture, encode());
    check([partial[@"lines"][0][@"words"] count] == 3 && !partial[@"lines"][1][@"words"],
          @"backwards timings fall back on just that line");
    NSMutableDictionary *packet = [fixture mutableCopy];
    NSMutableDictionary *document = [fixture[@"lyrics"][0][@"document"] mutableCopy];
    NSMutableArray *lines = [document[@"lines"] mutableCopy];
    NSMutableDictionary *line = [lines[0] mutableCopy];
    line[@"text"] = @" 👩🏽‍🚀你好 "; lines[0] = line; document[@"lines"] = lines;
    packet[@"lyrics"] = @[@{@"role":@"original", @"document":document}];
    file = [[NSJSONSerialization JSONObjectWithData:characters options:NSJSONReadingMutableContainers error:nil] mutableCopy];
    file[@"lyrics"][0] = line[@"text"];
    file[@"timing"][0] = @{@"characters":@[@[@" ",NSNull.null,NSNull.null],@[@"👩🏽‍🚀",@0,@1000],
        @[@"你",NSNull.null,NSNull.null],@[@"好",NSNull.null,NSNull.null],@[@" ",NSNull.null,NSNull.null]],
        @"groups":@[@{@"text":@"你好",@"first_character":@2,@"start_ms":@1000,@"end_ms":@2000}]};
    timeline = IKQQMusicTimelineWithCharacters(packet, encode());
    check([timeline[@"lines"][0][@"text"] isEqual:line[@"text"]] &&
          [timeline[@"lines"][0][@"words"][1][@"location"] isEqual:@8], @"composed glyph indices convert to UTF-16, preserving spaces");
    file[@"timing"][0] = @{@"characters":@[@[@" ",NSNull.null,NSNull.null],@[@"👩",@0,@1000]]};
    check(!IKQQMusicTimelineWithCharacters(packet, encode()), @"partial composed glyph rejected");
    if (argc != 2) {
        puts("QQ adapter: real character file, sentence fallback, identity, text, count, groups and Unicode passed");
        return 0;
    }
    __block NSUInteger replies = 0;
    __block BOOL complete = NO, fetching = NO;
    __block NSData *fetched = nil;
    __block NSArray *requestedKey = nil;
    QLSClient *client = [QLSClient new];
    __weak QLSClient *weakClient = client;
    client.onSnapshot = ^(NSDictionary *snapshot) {
        replies++;
        if (replies <= 2) {
            check(![snapshot[@"available"] boolValue] && snapshot[@"transport_error"], @"HTTP failure is explicit");
        } else if (!fetching) {
            check([snapshot[@"available"] boolValue], @"HTTP client recovers");
            check(!snapshot[@"lyrics"][0][@"document"][@"word_spans"], @"wire snapshot has no word_spans");
            requestedKey = IKQQMusicDocumentKey(snapshot); fetching = YES;
            [weakClient fetchCurrentLyrics:^(NSData *body, NSError *error) {
                check(!error && QLSValidateCharacterFile(body, nil), @"real lyrics endpoint validated");
                fetched = body;
            }];
        } else if (fetched) {
            check([requestedKey isEqual:IKQQMusicDocumentKey(snapshot)], @"post-request snapshot confirms the binding");
            check([IKQQMusicTimelineWithCharacters(snapshot, fetched)[@"lines"][0][@"words"] count] == 3,
                  @"two endpoints reach the real adapter");
            complete = YES;
        }
    };
    [client start:@{@"port":@(atoi(argv[1])), @"path":@"/v1/local/snapshot"}];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:8];
    while (!complete && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [client stop];
    check(complete && !client.running, @"bounded completion and client cleanup");
    puts("QQ HTTP client: backoff, recovery, snapshot -> lyrics -> snapshot and stop passed");
    return 0;
} }
