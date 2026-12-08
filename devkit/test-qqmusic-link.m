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
    NSMutableDictionary *document = [fixture[@"lyrics"][0][@"document"] mutableCopy];
    NSMutableDictionary *packet = [fixture mutableCopy];
    packet[@"lyrics"] = @[@{@"role":@"original", @"document":document}];
    NSArray *bad = @[
        @[@[@0, @80, @0, @300]],
        @[@[@YES, @1, @0, @300]],
        @[@[@0, @1, @400, @300]],
        @[@[@0, @2, @0, @300], @[@1, @1, @300, @600]]
    ];
    for (NSArray *spans in bad) {
        document[@"word_spans"] = @[spans, NSNull.null];
        check(IKQQMusicTimeline(packet) == nil, @"invalid span is rejected as a complete document");
    }
    document[@"word_spans"] = @[NSNull.null, NSNull.null];
    check([IKQQMusicTimeline(packet)[@"lines"][0][@"words"] isEqual:@[]], @"QRC without word times stays explicitly untimed");
    NSMutableArray *lines = [document[@"lines"] mutableCopy];
    NSMutableDictionary *line = [lines[0] mutableCopy];
    line[@"text"] = @" 👩🏽‍🚀你 ";
    lines[0] = line;
    document[@"lines"] = lines;
    document[@"word_spans"] = @[@[@[@1,@7,@0,@1000], @[@8,@1,@1000,@2000]], NSNull.null];
    NSDictionary *timeline = IKQQMusicTimeline(packet);
    check([timeline[@"lines"][0][@"text"] isEqual:line[@"text"]] &&
          [timeline[@"lines"][0][@"words"][1][@"location"] isEqual:@8], @"Unicode and surrounding spaces keep source offsets");
    document[@"word_spans"] = @[@[@[@1,@1,@0,@1000]], NSNull.null];
    check(!IKQQMusicTimeline(packet), @"a span cannot split a composed glyph");
    if (argc != 2) {
        puts("QQ adapter: interval validation, missing timing and composed Unicode passed");
        return 0;
    }
    __block NSUInteger replies = 0;
    __block BOOL complete = NO;
    QLSClient *client = [QLSClient new];
    client.onSnapshot = ^(NSDictionary *snapshot) {
        replies++;
        if (replies == 1) {
            check(![snapshot[@"available"] boolValue], @"HTTP failure clears availability");
        } else {
            check([snapshot[@"available"] boolValue], @"HTTP client recovers on the next snapshot");
            NSDictionary *result = IKQQMusicTimeline(snapshot);
            check([result[@"lines"][0][@"words"] count] == 3, @"HTTP body reaches the timeline adapter");
            complete = YES;
        }
    };
    [client start:@{@"port":@(atoi(argv[1])), @"path":@"/v1/local/snapshot"}];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!complete && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [client stop];
    check(complete && !client.running, @"bounded completion and client cleanup");
    puts("QQ HTTP client: failure, recovery, full source intervals and stop passed");
    return 0;
} }
