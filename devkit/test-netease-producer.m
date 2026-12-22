// Optional interoperability test with the unmodified NCLyricProbe producer sources.
// Use the build command in 验收-0.7.90.md. No player process or device is required.
#import "NCLExternal.h"
#import "NLSProtocol.h"
#import "IKNeteaseLink.h"

static NSData *wire(id value) {
    return [NSJSONSerialization dataWithJSONObject:value options:0 error:nil];
}

static NSDictionary *readState(NCLPlayback *player, double at, NSString *state) {
    NSDictionary *snapshot = NLSReadSnapshot(wire([player snapshotAt:at]), nil);
    NSCAssert([snapshot[@"state"] isEqual:state], @"Unexpected state, expected %@",state);
    return snapshot;
}

int main(void) { @autoreleasepool {
    NCLPlayback *player = [NCLPlayback new];
    readState(player,1,@"waiting_for_track");
    NSDictionary *song = @{@"title":@"星图测试", @"artist":@"测试", @"song_id":@"31",
                           @"duration":@30, @"elapsed":@1, @"published":@YES, @"rate":@1};
    [player publish:song at:2];
    readState(player,2,@"waiting_for_document");
    NSString *yrc = @"[1000,3000](1000,1000,0)🌠(2000,2000,0)星光\n[4500,1200]下一行";
    [player offer:@{@"song_id":@"31",@"yrc":yrc,@"translation":@"[00:01]translation"} source:@"test" at:2.1];
    NSDictionary *snapshot = readState(player,2.2,@"active");
    NSDictionary *file = player.currentCharacterLyrics;
    NSDictionary *timeline = IKNeteaseReadCharacters(snapshot,wire(file),NULL);
    NSCAssert(([[timeline[@"lines"] valueForKey:@"text"] isEqual:@[@"🌠星光",@"下一行"]]), @"Only original YRC text");
    NSArray *words = timeline[@"lines"][0][@"words"];
    NSCAssert(words.count == 2 && [words[0][@"length"] intValue] == 2 &&
              [words[1][@"location"] intValue] == 2 && [words[1][@"length"] intValue] == 2 &&
              !timeline[@"lines"][1][@"words"], @"YRC composed character, word group and untimed line");
    NSDictionary *confirmation = readState(player,2.4,@"active");
    NSCAssert([IKNeteaseDocumentKey(snapshot) isEqual:IKNeteaseDocumentKey(confirmation)], @"Binding stable");
    readState(player,5.1,@"gap");
    NSDictionary *paused = readState(player,6.2,@"static");
    NSCAssert([IKNeteaseDocumentKey(confirmation) isEqual:IKNeteaseDocumentKey(paused)], @"Clock loss retains document");
    NSMutableDictionary *next = [song mutableCopy];
    next[@"song_id"] = @"32";
    next[@"title"] = @"逐句测试";
    [player publish:next at:7];
    readState(player,7,@"waiting_for_document");
    [player offer:@{@"song_id":@"32",@"lrc":@"[00:01]第一行\n[00:05]最后一行"} source:@"test" at:7.1];
    NSDictionary *lrc = readState(player,7.2,@"active");
    NSCAssert(!IKNeteaseReadCharacters(lrc,wire(file),NULL), @"Do not apply the previous character file");
    NSArray *rows = IKNeteaseReadCharacters(lrc,wire(player.currentCharacterLyrics),NULL)[@"lines"];
    NSCAssert(([[rows valueForKey:@"text"] isEqual:@[@"第一行",@"最后一行"]]) &&
              !rows[0][@"words"] && !rows[1][@"words"], @"Sentence-only LRC");
    // Return to the first song with its lyric already in the title field.
    NSMutableDictionary *replay = [song mutableCopy];
    replay[@"title"] = @"🌠星光";
    replay[@"artist"] = @"测试 / 星图测试";
    [player publish:replay at:7.3];
    NSDictionary *first = readState(player,7.4,@"active");
    NSDictionary *second = readState(player,7.7,@"active");
    NSCAssert([first[@"song"][@"title"] isEqual:@"星图测试"] && [first[@"song"][@"artist"] isEqual:@"测试"] &&
              ![first[@"binding_id"] isEqual:lrc[@"binding_id"]] && [first[@"binding_id"] isEqual:second[@"binding_id"]],
              @"Replaying a known track returns its credit with one stable binding");
    puts("NetEase producer replay A -> B -> A: composite title recovered, stable binding passed");
    [player setCaptureEnabled:NO];
    readState(player,8,@"recording_paused");
    puts("NCLPlayback -> JSON -> YcLDD: six states, YRC groups, LRC, original only, binding and switch passed");
    return 0;
} }
