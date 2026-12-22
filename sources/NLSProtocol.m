// Snapshot and presentation logic from NCLyricProbe 0.1.1 PhoneReceiver. See players/NetEase-LICENSE.md.
#import "NLSProtocol.h"
#import <math.h>

static NSError *NLSError(NSString *message) {
    return [NSError errorWithDomain:@"NCLyricSync" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
static BOOL text(id value, NSUInteger limit) { return [value isKindOfClass:NSString.class] && [value length]>0 && [value length]<=limit; }
static BOOL number(id value,double minimum,double maximum) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() &&
        isfinite([value doubleValue]) && [value doubleValue]>=minimum && [value doubleValue]<=maximum;
}
static NSDictionary *decode(NSData *data, NSUInteger limit, NSError **error) {
    if (error) *error=nil;
    if (!data.length || data.length>limit) { if (error) *error=NLSError(@"文件或响应为空，或超过大小限制");return nil; }
    id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![value isKindOfClass:NSDictionary.class]) { if (error) *error=NLSError(@"需要 JSON 对象");return nil; }
    return value;
}
NSDictionary *NLSDirectConnection(void) {
    return @{@"schema":NCLLiveSchema,@"host":@"127.0.0.1",@"port":@(NCLExternalPort),@"path":@"/v1/local/snapshot"};
}
static BOOL timePair(id start,id end) {
    return number(start,0,86400000) && number(end,[start doubleValue],86400000) &&
        floor([start doubleValue])==[start doubleValue] && floor([end doubleValue])==[end doubleValue];
}
NSDictionary *NLSCueAtPosition(NSArray *lines,double position,BOOL next) {
    NSDictionary *current=nil;
    for (NSDictionary *line in lines) {
        if (next && [line[@"start_ms"] doubleValue]>position) return line;
        if (!next && [line[@"start_ms"] doubleValue]<=position && line[@"end_ms"]!=NSNull.null && position<[line[@"end_ms"] doubleValue]) current=line;
    }
    return current;
}
static BOOL validClock(NSDictionary *clock) {
    return [clock isKindOfClass:NSDictionary.class] && number(clock[@"position_ms"],0,86400000) &&
        number(clock[@"duration_ms"],0,86400000) && number(clock[@"rate"],0,8) &&
        number(clock[@"sample_age_ms"],0,4000) && [clock[@"playing"] isKindOfClass:NSNumber.class] &&
        [clock[@"playing"] boolValue] == ([clock[@"rate"] doubleValue] != 0) &&
        [clock[@"clock_source"] isEqual:@"published_metadata_estimate"];
}

static BOOL validSong(NSDictionary *song) {
    return [song isKindOfClass:NSDictionary.class] && text(song[@"title"],512) &&
        [song[@"artist"] isKindOfClass:NSString.class] && [song[@"artist"] length] <= 512;
}

static BOOL validDocument(NSDictionary *doc) {
    if (![doc isKindOfClass:NSDictionary.class] || !text(doc[@"document_id"],128)) return NO;
    NSArray *lines = doc[@"lines"];
    if (![lines isKindOfClass:NSArray.class] || lines.count > 4000 ||
        !number(doc[@"line_count"],0,4000) || [doc[@"line_count"] doubleValue] != lines.count ||
        !number(doc[@"timed_lines"],0,lines.count) ||
        ![@[@"original", @"instrumental"] containsObject:doc[@"kind"] ?: @""]) return NO;
    double previous = 0;
    NSUInteger index = 0;
    for (NSDictionary *line in lines) {
        if (![line isKindOfClass:NSDictionary.class] || !text(line[@"text"],16384) ||
            !number(line[@"index"],index,index) || !number(line[@"start_ms"],previous,86400000)) return NO;
        previous = [line[@"start_ms"] doubleValue];
        if (line[@"end_ms"] != NSNull.null && !number(line[@"end_ms"],previous,86400000)) return NO;
        index++;
    }
    return YES;
}

static BOOL validSpans(NSArray *spans, NSString *line) {
    if (!spans) return YES;
    if (![spans isKindOfClass:NSArray.class] || spans.count > 1000 || !line.length) return NO;
    NSUInteger next = 0;
    for (NSArray *span in spans) {
        if (![span isKindOfClass:NSArray.class] || span.count != 4 ||
            !number(span[0],next,line.length) || !number(span[1],1,line.length) ||
            [span[0] doubleValue] != [span[0] unsignedIntegerValue] ||
            [span[1] doubleValue] != [span[1] unsignedIntegerValue] || !timePair(span[2],span[3])) return NO;
        NSRange range = NSMakeRange([span[0] unsignedIntegerValue], [span[1] unsignedIntegerValue]);
        next = NSMaxRange(range);
        if (next > line.length || !NSEqualRanges(range, [line rangeOfComposedCharacterSequencesForRange:range])) return NO;
    }
    return YES;
}

static BOOL validSnapshot(NSDictionary *s) {
    if (![s[@"schema"] isEqual:NCLLiveSchema] || !text(s[@"capture_session"],128) ||
        !number(s[@"server_uptime_seconds"],0,1e12) || !text(s[@"state"],128) ||
        ![s[@"available"] isKindOfClass:NSNumber.class] ||
        CFGetTypeID((__bridge CFTypeRef)s[@"available"]) != CFBooleanGetTypeID()) return NO;
    BOOL live = [s[@"available"] boolValue];
    // Optional identity fields may also arrive while waiting. Never pass unchecked values to the player.
    if ((s[@"duration_ms"] && !number(s[@"duration_ms"],0,86400000)) ||
        (s[@"binding_id"] && !text(s[@"binding_id"],128))) return NO;
    if (![s[@"state"] isEqual:@"waiting_for_document"] &&
        (s[@"observed_song"] || s[@"observed_playback"] || s[@"observed_lyric"])) return NO;
    if (!live && (s[@"playback"] || s[@"current_sentence"] || s[@"next_sentence"] || s[@"current_spans"] || s[@"next_spans"])) return NO;
    if (!live && ![s[@"state"] isEqual:@"static"]) {
        if (s[@"song"] || s[@"lyrics"]) return NO;
        if ([s[@"state"] isEqual:@"waiting_for_document"]) {
            if (!validSong(s[@"observed_song"])) return NO;
            if (s[@"observed_playback"] && !validClock(s[@"observed_playback"])) return NO;
            NSDictionary *line=s[@"observed_lyric"];
            return !line || ([line isKindOfClass:NSDictionary.class] && text(line[@"text"],1024) &&
                number(line[@"reported_position_ms"],0,86400000) && [line[@"source"] isEqual:@"now_playing"]);
        }
        return !s[@"observed_song"] && !s[@"observed_playback"] && !s[@"observed_lyric"] &&
            [@[@"waiting_for_track", @"recording_paused"] containsObject:s[@"state"]];
    }
    NSArray *lyrics = s[@"lyrics"];
    if (!validSong(s[@"song"]) || !text(s[@"binding_id"],128) || !number(s[@"duration_ms"],0,86400000) ||
        ![lyrics isKindOfClass:NSArray.class] || !lyrics.count || lyrics.count > 2) return NO;
    for (NSUInteger i = 0; i < lyrics.count; ++i) {
        NSDictionary *entry = lyrics[i];
        if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"role"] isEqual:i ? @"translation" : @"original"] ||
            !validDocument(entry[@"document"])) return NO;
    }
    NSDictionary *doc = lyrics[0][@"document"];
    if (![doc[@"document_id"] isEqual:s[@"primary_document_id"]]) return NO;
    if (!live) return YES;
    NSDictionary *p = s[@"playback"];
    if (!validClock(p) || ![p[@"duration_ms"] isEqual:s[@"duration_ms"]]) return NO;
    double position = [p[@"position_ms"] doubleValue];
    NSDictionary *active = NLSCueAtPosition(doc[@"lines"],position,NO);
    NSDictionary *next = NLSCueAtPosition(doc[@"lines"],position,YES);
    return (active ? [active isEqual:s[@"current_sentence"]] : !s[@"current_sentence"]) &&
           (next ? [next isEqual:s[@"next_sentence"]] : !s[@"next_sentence"]) &&
           [s[@"state"] isEqual:active ? @"active" : @"gap"] &&
           validSpans(s[@"current_spans"],active[@"text"]) && validSpans(s[@"next_spans"],next[@"text"]);
}

NSDictionary *NLSReadSnapshot(NSData *data,NSError **error) {
    NSDictionary *s = decode(data,NLSBodyLimit,error);
    if (!s || (!s[@"transport_error"] && validSnapshot(s))) return s;
    if (error) *error = NLSError(@"收到的数据不符合云音乐歌词接口约定");
    return nil;
}
NSDictionary *NLSPresentation(NSDictionary *snapshot,double uptime) {
    if (![snapshot[@"available"] boolValue]) {
        NSMutableDictionary *unavailable=[@{@"available":@NO,@"state":snapshot[@"state"] ?: @"connecting"} mutableCopy];
        NSDictionary *details=snapshot[@"diagnostics"];
        if ([details isKindOfClass:NSDictionary.class]) {
            if (number(details[@"parsed_document_count"],0,24)) unavailable[@"parsed_document_count"]=details[@"parsed_document_count"];
            if (text(details[@"reason"],128)) unavailable[@"link_reason"]=details[@"reason"];
        }
        if (snapshot[@"observed_song"]) unavailable[@"song"]=snapshot[@"observed_song"];
        NSDictionary *clock=snapshot[@"observed_playback"];
        double transit=uptime-[snapshot[@"server_uptime_seconds"] doubleValue];
        double age=[clock[@"sample_age_ms"] doubleValue]+MAX(0,transit)*1000;
        if (clock && isfinite(uptime) && transit>=-0.25 && transit<4 && age<4000) {
            double position=[clock[@"position_ms"] doubleValue]+MAX(0,transit)*[clock[@"rate"] doubleValue]*1000;
            double duration=[clock[@"duration_ms"] doubleValue];if (duration>0) position=MIN(position,duration);
            unavailable[@"clock_available"]=@YES;unavailable[@"position_ms"]=@(round(position));
            unavailable[@"duration_ms"]=@(duration);unavailable[@"playing"]=clock[@"playing"];
            unavailable[@"clock_source"]=clock[@"clock_source"];unavailable[@"clock_age_ms"]=@(round(age));
            NSDictionary *line=snapshot[@"observed_lyric"];
            if (line) unavailable[@"published_lyric"]=line;
        }
        return unavailable;
    }
    NSDictionary *p=snapshot[@"playback"];
    // Both apps run on this phone and share the same monotonic uptime origin.
    double transit=uptime-[snapshot[@"server_uptime_seconds"] doubleValue];
    double age=[p[@"sample_age_ms"] doubleValue]+MAX(0,transit)*1000;
    if (!isfinite(uptime) || transit< -0.25 || transit>=4 || age>=4000)
        return @{@"available":@NO,@"state":@"stale"};
    double position=[p[@"position_ms"] doubleValue]+MAX(0,transit)*[p[@"rate"] doubleValue]*1000;
    double duration=[snapshot[@"duration_ms"] doubleValue];if (duration>0) position=MIN(position,duration);
    position=round(position);
    NSDictionary *primary=nil;NSMutableArray *translations=[NSMutableArray array];
    for (NSDictionary *entry in snapshot[@"lyrics"]) {
        if ([entry[@"role"] isEqual:@"original"] && [entry[@"document"][@"document_id"] isEqual:snapshot[@"primary_document_id"]]) primary=entry[@"document"];
        if ([entry[@"role"] isEqual:@"translation"]) [translations addObject:entry[@"document"]];
    }
    NSDictionary *active=NLSCueAtPosition(primary[@"lines"],position,NO),*next=NLSCueAtPosition(primary[@"lines"],position,YES);
    NSMutableDictionary *result=[@{@"available":@YES,@"state":active ? @"active" : @"gap",@"position_ms":@(position),
        @"duration_ms":@(duration),@"playing":p[@"playing"],@"song":snapshot[@"song"],@"document":primary,
        @"translations":translations,@"clock_source":p[@"clock_source"],@"clock_age_ms":@(round(age)),
        @"binding_id":snapshot[@"binding_id"],@"capture_session":snapshot[@"capture_session"]} mutableCopy];
    if (active) result[@"current_sentence"]=active;if (next) result[@"next_sentence"]=next;
    return result;
}
