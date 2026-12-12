#import "QLSProtocol.h"
#import "QMLPublishedLine.h"
#import <math.h>

NSError *QLSError(NSString *message) {
    return [NSError errorWithDomain:@"QQLyricSync" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
static BOOL text(id value, NSUInteger limit) { return [value isKindOfClass:NSString.class] && [value length]>0 && [value length]<=limit; }
static BOOL number(id value,double minimum,double maximum) {
    return [value isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)value)!=CFBooleanGetTypeID() &&
        isfinite([value doubleValue]) && [value doubleValue]>=minimum && [value doubleValue]<=maximum;
}
static NSDictionary *decode(NSData *data, NSUInteger limit, NSError **error) {
    if (error) *error=nil;
    if (!data.length || data.length>limit) { if (error) *error=QLSError(@"文件或响应为空，或超过大小限制");return nil; }
    id value=[NSJSONSerialization JSONObjectWithData:data options:0 error:error];
    if (![value isKindOfClass:NSDictionary.class]) { if (error) *error=QLSError(@"需要 JSON 对象");return nil; }
    return value;
}
NSDictionary *QLSDirectConnection(void) {
    return @{@"host":@"127.0.0.1",@"port":@57413,@"path":@"/v1/local/snapshot"};
}
static BOOL timePair(id start,id end) {
    return number(start,0,86400000) && number(end,[start doubleValue],86400000) &&
        floor([start doubleValue])==[start doubleValue] && floor([end doubleValue])==[end doubleValue];
}
static BOOL validCharacterRow(id row, NSString *line) {
    if (row==NSNull.null) return YES;
    if (![row isKindOfClass:NSDictionary.class]) return NO;
    NSArray *pieces=row[@"characters"],*groups=row[@"groups"];
    if (![pieces isKindOfClass:NSArray.class] || pieces.count>line.length ||
        (groups && ![groups isKindOfClass:NSArray.class]) || [row count]!=(groups ? 2U : 1U)) return NO;
    __block NSUInteger index=0;
    __block BOOL valid=YES;
    [line enumerateSubstringsInRange:NSMakeRange(0,line.length) options:NSStringEnumerationByComposedCharacterSequences
        usingBlock:^(NSString *character,__unused NSRange range,__unused NSRange enclosing,BOOL *stop) {
            NSArray *p=index<pieces.count ? pieces[index++] : nil;
            if (![p isKindOfClass:NSArray.class] || p.count!=3 || ![p[0] isEqual:character] ||
                !((p[1]==NSNull.null && p[2]==NSNull.null) || timePair(p[1],p[2]))) {valid=NO;*stop=YES;}
        }];
    if (!valid || index!=pieces.count) return NO;
    NSUInteger past=0;
    for (NSDictionary *group in groups) {
        if (![group isKindOfClass:NSDictionary.class] || group.count!=4 ||
            !text(group[@"text"],131072) || !timePair(group[@"start_ms"],group[@"end_ms"]) ||
            !number(group[@"first_character"],past,pieces.count) ||
            [group[@"first_character"] doubleValue]!=[group[@"first_character"] unsignedIntegerValue]) return NO;
        NSUInteger first=[group[@"first_character"] unsignedIntegerValue];
        NSString *whole=group[@"text"];
        NSUInteger consumed=0;past=first;
        while (consumed<whole.length && past<pieces.count) {
            NSArray *p=pieces[past++];
            NSString *glyph=p[0];
            if (p[1]!=NSNull.null || glyph.length>whole.length-consumed ||
                [whole compare:glyph options:NSLiteralSearch range:NSMakeRange(consumed,glyph.length)]!=NSOrderedSame) return NO;
            consumed+=glyph.length;
        }
        if (consumed!=whole.length || past-first<2) return NO;
    }
    return YES;
}
BOOL QLSValidateCharacterFile(NSData *data, NSError **error) {
    NSDictionary *file=decode(data,QLSBodyLimit,error);
    if (!file) return NO;
    id lyrics=file[@"lyrics"],timing=file[@"timing"];
    BOOL valid=file.count==4 && text(file[@"title"],4096) && [file[@"artist"] isKindOfClass:NSString.class] &&
        [file[@"artist"] length]<=4096;
    if (valid && lyrics==NSNull.null && timing==NSNull.null) return YES;
    valid=valid && [lyrics isKindOfClass:NSArray.class] && [timing isKindOfClass:NSArray.class] &&
        [lyrics count]<=4000 && [lyrics count]==[timing count];
    for (NSUInteger i=0;valid && i<[lyrics count];i++) {
        NSString *line=lyrics[i];
        valid=[line isKindOfClass:NSString.class] && line.length<=131072 && validCharacterRow(timing[i],line);
    }
    if (!valid && error) *error=QLSError(@"逐字歌词文件格式无效");
    return valid;
}
NSDictionary *QLSCueAtPosition(NSArray *lines,double position,BOOL next) {
    NSDictionary *current=nil;
    for (NSDictionary *line in lines) {
        if (next && [line[@"start_ms"] doubleValue]>position) return line;
        if (!next && [line[@"start_ms"] doubleValue]<=position && line[@"end_ms"]!=NSNull.null && position<[line[@"end_ms"] doubleValue]) current=line;
    }
    return current;
}
static NSDictionary *QLSPublishedLine(NSDictionary *snapshot, NSDictionary *clock) {
    if (![snapshot[@"state"] hasPrefix:@"waiting_"]) return nil;
    NSDictionary *diagnostics=snapshot[@"diagnostics"];
    if (![diagnostics isKindOfClass:NSDictionary.class]) diagnostics=nil;
    if ([diagnostics[@"preview"] isEqual:@YES]) return nil;
    NSDictionary *fields=diagnostics[@"observed_metadata"];
    NSDictionary *legacy=QMLPublishedLine(fields,snapshot[@"observed_song"]);
    NSDictionary *line=snapshot[@"observed_lyric"] ?: legacy;
    if (![line isKindOfClass:NSDictionary.class] || !text(line[@"text"],4096) ||
        ![line[@"source"] isEqual:@"now_playing"] || !number(line[@"reported_position_ms"],0,86400000) ||
        line[@"start_ms"] || line[@"end_ms"] || (fields && ![line isEqual:legacy])) return nil;
    double projected=[line[@"reported_position_ms"] doubleValue]+[clock[@"sample_age_ms"] doubleValue]*[clock[@"rate"] doubleValue];
    double duration=[clock[@"duration_ms"] doubleValue];
    if (duration>0) projected=MIN(projected,duration);
    // The wire clocks are rounded independently to milliseconds.
    return fabs(projected-[clock[@"position_ms"] doubleValue])<=6 ? line : nil;
}
NSDictionary *QLSReadSnapshot(NSData *data,NSError **error) {
    NSDictionary *s=decode(data,QLSBodyLimit,error); if (!s) return nil;
    BOOL valid=[s[@"schema"] isEqual:@"qqmusic_live_v1"] && text(s[@"state"],128) &&
        [s[@"available"] isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)s[@"available"])==CFBooleanGetTypeID();
    if (valid && ![s[@"available"] boolValue]) {
        valid=!s[@"playback"] && !s[@"current_sentence"] && !s[@"next_sentence"];
        NSDictionary *song=s[@"observed_song"],*p=s[@"observed_playback"];
        if (song) valid=valid && [s[@"state"] hasPrefix:@"waiting_"] && [song isKindOfClass:NSDictionary.class] &&
            text(song[@"title"],4096) && text(song[@"artist"],4096);
        if (p) valid=valid && song && [p isKindOfClass:NSDictionary.class] &&
            number(s[@"server_uptime_seconds"],0,1e12) && number(p[@"position_ms"],0,86400000) &&
            number(p[@"duration_ms"],0,86400000) && number(p[@"sample_age_ms"],0,4000) && number(p[@"rate"],0,8) &&
            [p[@"playing"] isKindOfClass:NSNumber.class] && [p[@"playing"] boolValue]==([p[@"rate"] doubleValue]!=0) &&
            [p[@"clock_source"] isEqual:@"published_metadata_estimate"];
        if (valid) return s;
    } else if (valid) {
        NSDictionary *p=s[@"playback"],*song=s[@"song"];
        NSArray *lyrics=s[@"lyrics"];
        valid=[p isKindOfClass:NSDictionary.class] && [song isKindOfClass:NSDictionary.class] && text(song[@"title"],4096) &&
            (!song[@"artist"] || [song[@"artist"] isKindOfClass:NSString.class]) &&
            text(s[@"capture_session"],128) && text(s[@"binding_id"],128) && text(s[@"primary_document_id"],128) &&
            number(s[@"server_uptime_seconds"],0,1e12) && number(s[@"duration_ms"],0,86400000) &&
            number(p[@"position_ms"],0,86400000) && number(p[@"rate"],0,8) && number(p[@"sample_age_ms"],0,4000) &&
            [p[@"playing"] isKindOfClass:NSNumber.class] && [p[@"playing"] boolValue]==([p[@"rate"] doubleValue]!=0) &&
            [@[@"visible_lyric_view",@"host_view_callback",@"host_coordinator",@"published_metadata_estimate"] containsObject:p[@"clock_source"] ?: @""] &&
            [lyrics isKindOfClass:NSArray.class] && lyrics.count>0 && lyrics.count<=8;
        NSDictionary *primary=nil;
        if (valid) for (id entry in lyrics) {
            if (![entry isKindOfClass:NSDictionary.class] || ![@[@"original",@"translation"] containsObject:entry[@"role"] ?: @""] ||
                ![entry[@"document"] isKindOfClass:NSDictionary.class]) {valid=NO;break;}
            NSDictionary *doc=entry[@"document"];NSArray *lines=doc[@"lines"];
            if (!text(doc[@"document_id"],128) || ![lines isKindOfClass:NSArray.class] || lines.count>4000 ||
                !number(doc[@"line_count"],0,4000) || [doc[@"line_count"] unsignedIntegerValue]!=lines.count) {valid=NO;break;}
            double previous=-1; NSUInteger index=0;
            for (id line in lines) {
                if (![line isKindOfClass:NSDictionary.class] || ![line[@"text"] isKindOfClass:NSString.class] || [line[@"text"] length]>131072 ||
                    !number(line[@"start_ms"],0,86400000) || [line[@"start_ms"] doubleValue]<previous ||
                    !number(line[@"index"],0,3999) || [line[@"index"] doubleValue]!=index ||
                    (line[@"end_ms"]!=NSNull.null && !number(line[@"end_ms"],[line[@"start_ms"] doubleValue],86400000))) {valid=NO;break;}
                previous=[line[@"start_ms"] doubleValue];index++;
            }
            if ([entry[@"role"] isEqual:@"original"] && [doc[@"document_id"] isEqual:s[@"primary_document_id"]]) {
                if (primary) valid=NO;
                primary=doc;
            }
        }
        valid=valid && primary!=nil;
        if (valid) {
            NSDictionary *active=QLSCueAtPosition(primary[@"lines"],[p[@"position_ms"] doubleValue],NO);
            NSDictionary *next=QLSCueAtPosition(primary[@"lines"],[p[@"position_ms"] doubleValue],YES);
            valid=(active ? [active isEqual:s[@"current_sentence"]] : !s[@"current_sentence"]) &&
                (next ? [next isEqual:s[@"next_sentence"]] : !s[@"next_sentence"]) &&
                [s[@"state"] isEqual:active ? @"active" : @"gap"];
        }
        if (valid) return s;
    }
    if (error) *error=QLSError(@"收到的数据不符合歌词接口约定，已清空显示");return nil;
}
NSDictionary *QLSPresentation(NSDictionary *snapshot,double uptime) {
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
            NSDictionary *line=QLSPublishedLine(snapshot,clock);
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
    NSDictionary *active=QLSCueAtPosition(primary[@"lines"],position,NO),*next=QLSCueAtPosition(primary[@"lines"],position,YES);
    NSMutableDictionary *result=[@{@"available":@YES,@"state":active ? @"active" : @"gap",@"position_ms":@(position),
        @"duration_ms":@(duration),@"playing":p[@"playing"],@"song":snapshot[@"song"],@"document":primary,
        @"translations":translations,@"clock_source":p[@"clock_source"],@"clock_age_ms":@(round(age)),
        @"binding_id":snapshot[@"binding_id"],@"capture_session":snapshot[@"capture_session"]} mutableCopy];
    if (active) result[@"current_sentence"]=active;if (next) result[@"next_sentence"]=next;
    return result;
}
NSString *QLSTime(double milliseconds) {
    long long ms=isfinite(milliseconds) ? llround(MAX(0,MIN(86400000,milliseconds))) : 0;
    return [NSString stringWithFormat:@"%02lld:%02lld.%03lld",ms/60000,(ms/1000)%60,ms%1000];
}
NSString *QLSStateMessage(NSString *state) {
    return @{@"reconnecting":@"刚收到插件响应 · 正在重连", @"active":@"已连接 · 正在同步歌词", @"gap":@"已连接 · 句间空档", @"connecting":@"正在连接 QQ 音乐",@"client_stopped":@"接收已暂停",
        @"connection_error":@"未连接 · 请确认 QQ 音乐和外部联动已开启",@"authorization_error":@"接口验证失败",
        @"plugin_upgrade_required":@"请更新 QQ 音乐采集插件到 0.6.7 或更高版本",
        @"waiting_for_song_identity":@"已连接 · 等待新歌歌词关联",
        @"waiting_for_lyrics_or_clock":@"已连接 · 等待新歌词或播放回调",
        @"waiting_for_document":@"已连接 · 等待歌词解析完成",
        @"stale":@"已连接 · 等待新的播放进度",@"preview":@"已连接 · 拖动后等待播放位置确认",
        @"recording_paused":@"QQ 音乐插件已暂停采集",@"invalid_response":@"响应校验失败 · 已清空歌词",
        @"background":@"测试 App 已退到后台",@"external_disabled":@"QQ 音乐外部联动已关闭"}[state] ?: @"等待歌曲身份、歌词或播放时钟";
}
