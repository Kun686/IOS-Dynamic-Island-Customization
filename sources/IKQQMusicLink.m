#import "IKQQMusicLink.h"
#import "IKLyricsTimeline.h"
#import "QLSProtocol.h"

BOOL IKQQMusicMatchesTrack(NSDictionary *snapshot, NSDictionary *track, NSString *bundleID) {
    if (![bundleID.lowercaseString isEqual:@"com.tencent.qqmusic"] || [track[@"live"] isEqual:@YES]) return NO;
    NSDictionary *song = snapshot[@"song"];
    NSDictionary *identity = IKTrackIdentity(nil, nil, song[@"title"], song[@"artist"], [snapshot[@"duration_ms"] doubleValue] / 1000);
    // MediaRemote and the plugin can use different ID namespaces. Always require the
    // complete title, artist and recording duration, even when an ID is available.
    if (!IKSameRecording(track, identity)) return NO;
    for (NSString *key in @[@"externalID", @"persistentID"]) {
        NSString *other = IKLyricString(song[[key isEqual:@"externalID"] ? @"external_id" : @"persistent_id"], 512);
        NSString *local = IKLyricString(track[key], 512);
        if (other && local && ![other isEqual:local]) return NO;
    }
    return YES;
}

static NSDictionary *IKQQOriginal(NSDictionary *snapshot) {
    if (![snapshot[@"available"] isEqual:@YES]) return nil;
    for (NSDictionary *entry in snapshot[@"lyrics"])
        if ([entry[@"role"] isEqual:@"original"] && [entry[@"document"][@"document_id"] isEqual:snapshot[@"primary_document_id"]])
            return entry[@"document"];
    return nil;
}

NSArray *IKQQMusicDocumentKey(NSDictionary *snapshot) {
    NSDictionary *document = IKQQOriginal(snapshot);
    if (!document) return nil;
    NSDictionary *score = @{@"capture_session":snapshot[@"capture_session"], @"song":snapshot[@"song"],
                            @"duration_ms":snapshot[@"duration_ms"], @"document":document};
    return @[score, snapshot[@"binding_id"]];
}

NSDictionary *IKLinkTimelineFromDocument(NSDictionary *snapshot, NSDictionary *document, NSDictionary *file,
                                         NSString *bundleID, NSString *source, NSArray *documentKey, NSString **reason) {
    if (!document) return nil;
    NSArray *lines = document[@"lines"];
    NSDictionary *song = snapshot[@"song"];
    if (file && (![file[@"title"] isEqual:song[@"title"]] || ![file[@"artist"] isEqual:song[@"artist"] ?: @""])) {
        if (reason) *reason = @"identity";
        return nil;
    }
    if (file && ![file[@"lyrics"] isKindOfClass:NSArray.class]) {
        if (reason) *reason = @"pending";
        return nil;
    }
    if (file && [file[@"lyrics"] count] != lines.count) {
        if (reason) *reason = @"count";
        return nil;
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < lines.count; index++) {
        NSDictionary *line = lines[index];
        NSString *text = line[@"text"];
        if (text.length > 2048 || (file && ![file[@"lyrics"][index] isEqual:text])) {
            if (reason) *reason = @"line";
            return nil;
        }
        NSMutableDictionary *row = [@{@"text":text, @"startMs":line[@"start_ms"], @"clearAfter":@YES} mutableCopy];
        if (line[@"end_ms"] != NSNull.null) row[@"endMs"] = line[@"end_ms"];
        id timing = file ? file[@"timing"][index] : NSNull.null;
        NSMutableArray *words = [NSMutableArray array];
        if (timing != NSNull.null) {
            NSArray *pieces = timing[@"characters"];
            NSMutableArray *offsets = [NSMutableArray array];
            NSUInteger offset = 0;
            for (NSArray *piece in pieces) {
                [offsets addObject:@(offset)];
                if (piece[1] != NSNull.null && [piece[2] doubleValue] > [piece[1] doubleValue])
                    [words addObject:@{@"location":@(offset), @"length":@([piece[0] length]),
                                       @"startMs":piece[1], @"endMs":piece[2]}];
                offset += [piece[0] length];
            }
            for (NSDictionary *group in timing[@"groups"]) {
                if ([group[@"end_ms"] doubleValue] <= [group[@"start_ms"] doubleValue]) continue;
                // first_character counts composed glyphs; the HUD uses UTF-16 offsets.
                [words addObject:@{@"location":offsets[[group[@"first_character"] unsignedIntegerValue]],
                                   @"length":@([group[@"text"] length]),
                                   @"startMs":group[@"start_ms"], @"endMs":group[@"end_ms"]}];
            }
            [words sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [a[@"location"] compare:b[@"location"]];
            }];
            double previousStart = -1;
            BOOL ordered = YES;
            for (NSDictionary *word in words) {
                if ([word[@"startMs"] doubleValue] < previousStart) { ordered = NO; break; }
                previousStart = [word[@"startMs"] doubleValue];
            }
            if (!ordered) [words removeAllObjects];
        }
        // Missing or wholly untimed rows must take the existing sentence-fill path.
        if (words.count) row[@"words"] = words;
        [rows addObject:row];
    }
    double duration = [snapshot[@"duration_ms"] doubleValue] / 1000;
    NSArray *normalized = [source isEqual:@"neteaseLocal"] ? IKNormalizeOriginalLines(rows, duration)
                                                           : IKNormalizeLyricLines(rows, NO, duration);
    return @{@"bundleID":bundleID, @"source":source, @"active":@YES,
             @"title":song[@"title"], @"artist":song[@"artist"] ?: @"", @"duration":@(duration),
             @"lines":normalized, @"revision":@[documentKey, file ?: NSNull.null]};
}

static NSDictionary *IKQQTimeline(NSDictionary *snapshot, NSDictionary *file, NSString **reason) {
    return IKLinkTimelineFromDocument(snapshot, IKQQOriginal(snapshot), file, @"com.tencent.QQMusic",
                                      @"qqLocal", IKQQMusicDocumentKey(snapshot), reason);
}

NSDictionary *IKQQMusicTimeline(NSDictionary *snapshot) {
    return IKQQTimeline(snapshot, nil, NULL);
}

NSDictionary *IKQQMusicTimelineWithCharacters(NSDictionary *snapshot, NSData *data) {
    return IKQQMusicReadCharacters(snapshot, data, NULL);
}

NSDictionary *IKQQMusicReadCharacters(NSDictionary *snapshot, NSData *data, NSString **reason) {
    if (!QLSValidateCharacterFile(data, nil)) {
        if (reason) *reason = @"format";
        return nil;
    }
    NSDictionary *file = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return IKQQTimeline(snapshot, file, reason);
}
