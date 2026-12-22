#import "QLSClient.h"
#import "QLSProtocol.h"
#import "NLSProtocol.h"
#import "IKNeteaseLink.h"
#import "netease-link-fixture.h"

static void check(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", message); exit(1); }
}

static void adapter(void) {
    check([NLSDirectConnection()[@"port"] isEqual:@57414] && [QLSDirectConnection()[@"port"] isEqual:@57413], "independent ports");
    for (NSString *state in @[@"active",@"gap",@"static",@"waiting_for_document",@"waiting_for_track",@"recording_paused"])
        check([NESnapshot(state)[@"state"] isEqual:state], "expected snapshot state");
    NSMutableDictionary *bad = NEPacket(@"active");
    bad[@"schema"] = @"qqmusic_live_v1";
    check(!NLSReadSnapshot(NEJSON(bad),nil), "wrong schema");
    bad = NEPacket(@"static");
    bad[@"playback"] = NEPacket(@"active")[@"playback"];
    check(!NLSReadSnapshot(NEJSON(bad),nil), "static clock");
    bad = NEPacket(@"static");
    bad[@"observed_playback"] = NSNull.null;
    check(!NLSReadSnapshot(NEJSON(bad),nil), "static cannot carry an unchecked observation");
    bad = NEPacket(@"waiting_for_track");
    bad[@"duration_ms"] = NSNull.null;
    check(!NLSReadSnapshot(NEJSON(bad),nil), "invalid optional duration rejected");
    bad = NEPacket(@"active");
    bad[@"lyrics"][0][@"document"][@"lines"][1][@"index"] = @4;
    check(!NLSReadSnapshot(NEJSON(bad),nil), "discontinuous index");
    bad = NEPacket(@"active");
    bad[@"current_spans"] = @[@[@1,@1,@1000,@2000]];
    check(!NLSReadSnapshot(NEJSON(bad),nil), "partial glyph");
    bad = NEPacket(@"active");
    bad[@"song"][@"artist"] = @"";
    NSDictionary *empty = NLSReadSnapshot(NEJSON(bad),nil);
    check(empty && !IKNeteaseMatchesTrack(empty,@{@"title":@"星图测试",@"artist":@"",@"duration":@30},@"com.netease.cloudmusic"),
          "artist may be empty on wire but is mandatory for a match");
    bad = NEPacket(@"static");
    bad[@"lyrics"][0][@"document"] = @{@"kind":@"instrumental",@"document_id":@"ne-doc",@"lines":@[],@"line_count":@0,@"timed_lines":@0};
    NSDictionary *instrumental = NLSReadSnapshot(NEJSON(bad),nil);
    check(instrumental && !IKNeteaseTimeline(instrumental), "instrumental");
    NSDictionary *snapshot = NESnapshot(@"active");
    NSArray *lines = IKNeteaseTimeline(snapshot)[@"lines"];
    check(lines.count == 5 && [lines[0][@"start"] isEqual:@0] && [lines[1][@"start"] isEqual:@0] && !lines[2][@"words"],
          "simultaneous credits survive, snapshot spans do not bypass binding confirmation");
    NSDictionary *score = IKNeteaseReadCharacters(snapshot,NECharacters(),NULL);
    NSArray *words = score[@"lines"][2][@"words"];
    check(words.count == 2 && [words[0][@"length"] isEqual:@2] && [words[1][@"location"] isEqual:@2] &&
          [words[1][@"length"] isEqual:@2] && !score[@"lines"][3][@"words"], "UTF-16, group and sentence fallback");
    for (NSString *field in @[@"title",@"artist",@"count",@"line"]) {
        NSMutableDictionary *file = [NSJSONSerialization JSONObjectWithData:NECharacters() options:NSJSONReadingMutableContainers error:nil];
        if ([field isEqual:@"count"]) { [file[@"lyrics"] removeLastObject]; [file[@"timing"] removeLastObject]; }
        else if ([field isEqual:@"line"]) file[@"lyrics"][3] = @"不同句子";
        else file[field] = @"不符";
        NSString *why = nil;
        check(!IKNeteaseReadCharacters(snapshot,NEJSON(file),&why) &&
              [why isEqual:([field isEqual:@"title"] || [field isEqual:@"artist"]) ? @"identity" : field], "wrong file");
    }
    NSString *line = nil;
    NSDictionary *credit = @{@"title":@"T",@"artist":@"A"};
    for (NSString *field in @[@"A/T",@" a / T "])
        check(IKNeteaseResolveCredit(@"原文",field,credit,&line) && [line isEqual:@"原文"], "full credit");
    check(IKNeteaseResolveCredit(@"T",@"A/B/T",@{@"title":@"T",@"artist":@"A/B"},&line) && !line, "multiple singers");
    check(!IKNeteaseResolveCredit(@"新曲",@"A/B",credit,&line), "do not split artist lists");
    puts("NetEase adapter: six states, malformed input, identity, original rows, UTF-16 groups, credits and instrumental passed");
}

int main(int argc, const char **argv) { @autoreleasepool {
    if (argc == 1) { adapter(); return 0; }
    QLSClient *client = [QLSClient new];
    __weak QLSClient *weak = client;
    client.reader = ^NSDictionary *(NSData *data,NSError **error) { return NLSReadSnapshot(data,error); };
    __block int replies = 0;
    __block NSArray *key = nil;
    __block NSData *file = nil;
    __block BOOL done = NO;
    client.onSnapshot = ^(NSDictionary *snapshot) {
        if (++replies <= 2) {
            check([snapshot[@"transport_error"][@"http_status"] isEqual:@503], "expected 503");
        } else if (!key) {
            key = IKNeteaseDocumentKey(snapshot);
            check(key != nil, "recovered");
            [weak fetchCurrentLyrics:^(NSData *data, NSError *error) {
                check(!error && QLSValidateCharacterFile(data,nil), "file");
                file = data;
            }];
        } else {
            check([key isEqual:IKNeteaseDocumentKey(snapshot)] &&
                  [IKNeteaseReadCharacters(snapshot,file,NULL)[@"lines"][2][@"words"] count] == 2, "confirmed score");
            done = YES;
        }
    };
    NSMutableDictionary *profile = [NLSDirectConnection() mutableCopy];
    profile[@"port"] = @(atoi(argv[1]));
    [client start:profile];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:9];
    while (!done && deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    [client stop];
    check(done && !client.running, "client cleanup");
    return 0;
} }
