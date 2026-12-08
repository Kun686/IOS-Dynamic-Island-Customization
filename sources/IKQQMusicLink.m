#import "IKQQMusicLink.h"
#import "IKLyricsTimeline.h"
#import "QLSProtocol.h"

static BOOL IKQQInteger(id value, NSUInteger limit) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value) != CFBooleanGetTypeID() &&
        isfinite([value doubleValue]) && [value doubleValue] >= 0 && [value doubleValue] <= limit &&
        [value doubleValue] == floor([value doubleValue]);
}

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

NSDictionary *IKQQMusicTimeline(NSDictionary *snapshot) {
    if (![snapshot[@"available"] isEqual:@YES]) return nil;
    NSDictionary *document = nil;
    for (NSDictionary *entry in snapshot[@"lyrics"])
        if ([entry[@"role"] isEqual:@"original"] && [entry[@"document"][@"document_id"] isEqual:snapshot[@"primary_document_id"]])
            document = entry[@"document"];
    if (!document) return nil;
    NSArray *spans = document[@"word_spans"];
    NSArray *lines = document[@"lines"];
    if (spans && (![spans isKindOfClass:NSArray.class] || spans.count != lines.count)) return nil;
    BOOL wordTimed = [document[@"format"] isEqual:@"qrc"] || spans != nil;
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger index = 0; index < lines.count; index++) {
        NSDictionary *line = lines[index];
        NSString *text = line[@"text"];
        if (text.length > 2048) return nil;
        NSMutableDictionary *row = [@{@"text":text, @"startMs":line[@"start_ms"], @"clearAfter":@YES} mutableCopy];
        if (line[@"end_ms"] != NSNull.null) row[@"endMs"] = line[@"end_ms"];
        id timing = spans ? spans[index] : NSNull.null;
        NSMutableArray *words = [NSMutableArray array];
        if (timing != NSNull.null) {
            if (![timing isKindOfClass:NSArray.class] || [timing count] > 400) return nil;
            NSUInteger previousEnd = 0;
            double previousStart = -1;
            for (NSArray *span in timing) {
                if (![span isKindOfClass:NSArray.class] || span.count != 4 ||
                    !IKQQInteger(span[0], text.length) || !IKQQInteger(span[1], text.length) ||
                    !IKQQInteger(span[2], 86400000) || !IKQQInteger(span[3], 86400000)) return nil;
                NSUInteger location = [span[0] unsignedIntegerValue], length = [span[1] unsignedIntegerValue];
                double start = [span[2] doubleValue], end = [span[3] doubleValue];
                if (!length || location < previousEnd || length > text.length - location || end < start || start < previousStart) return nil;
                NSRange range = NSMakeRange(location, length);
                if (!NSEqualRanges(range, [text rangeOfComposedCharacterSequencesForRange:range])) return nil;
                previousEnd = NSMaxRange(range);
                previousStart = start;
                if (end == start) continue;
                [words addObject:@{@"location":@(location), @"length":@(length), @"startMs":@(start), @"endMs":@(end)}];
            }
        }
        if (wordTimed) row[@"words"] = words;
        [rows addObject:row];
    }
    NSDictionary *song = snapshot[@"song"];
    double duration = [snapshot[@"duration_ms"] doubleValue] / 1000;
    NSArray *normalized = IKNormalizeLyricLines(rows, NO, duration);
    return @{@"bundleID":@"com.tencent.QQMusic", @"source":@"qqLocal", @"active":@YES,
             @"title":song[@"title"], @"artist":song[@"artist"] ?: @"", @"duration":@(duration),
             @"lines":normalized, @"revision":@[snapshot[@"capture_session"], snapshot[@"binding_id"], document]};
}
