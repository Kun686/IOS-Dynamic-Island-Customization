#import "IKPlaybackDiagnostic.h"

BOOL IKMetadataSymbol(id key) {
    if (![key isKindOfClass:NSString.class] || ![key length] || [key length] > 96) return NO;
    for (NSUInteger i=0; i<[key length]; i++) {
        unichar c = [key characterAtIndex:i];
        BOOL letter = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
        if (!letter && (!i || ((c < '0' || c > '9') && c != '.' && c != '-'))) return NO;
    }
    return YES;
}

NSString *IKLyricTransportSummary(id status) {
    if (![status isKindOfClass:NSDictionary.class]) return nil;
    id stage = status[@"stage"], error = status[@"errno"];
    NSArray *stages = @[@"ready", @"ok", @"waiting", @"no-container", @"address", @"create-directory", @"open-directory",
        @"stat-directory", @"directory-owner", @"directory-mode", @"open-lock", @"stat-lock", @"verify-lock", @"lock",
        @"create-socket", @"socket-options", @"bind", @"stat-node", @"verify-node", @"node-owner", @"node-mode",
        @"listen", @"listen-source", @"publish", @"connect", @"peer", @"read", @"read-limit", @"empty", @"decode"];
    if (![stages containsObject:stage ?: NSNull.null] || ![error isKindOfClass:NSNumber.class]) return nil;
    NSInteger code = [error integerValue];
    if (code < 0 || code > 999) return nil;
    return [NSString stringWithFormat:@"stage=%@ errno=%ld", stage, (long)code];
}

BOOL IKLyricSymbol(NSString *key) {
    NSString *lower = key.lowercaseString;
    return [lower containsString:@"lyric"] || [lower containsString:@"lrc"] ||
           [lower containsString:@"qrc"] || [lower containsString:@"yrc"];
}

static NSString *IKHeaderKind(NSData *sample) {
    if (!sample) return @"unreadable";
    if (!sample.length) return @"empty";
    const uint8_t *bytes = sample.bytes;
    NSString *text = nil;
    if (sample.length >= 2 && ((bytes[0]==0xfe && bytes[1]==0xff) || (bytes[0]==0xff && bytes[1]==0xfe))) {
        text = [[NSString alloc] initWithData:sample encoding:NSUnicodeStringEncoding];
    } else if (sample.length >= 4 && bytes[1]==0 && (bytes[0]=='[' || bytes[0]=='<')) {
        text = [[NSString alloc] initWithData:sample encoding:NSUTF16LittleEndianStringEncoding];
    } else if (sample.length >= 4 && bytes[0]==0 && (bytes[1]=='[' || bytes[1]=='<')) {
        text = [[NSString alloc] initWithData:sample encoding:NSUTF16BigEndianStringEncoding];
    } else {
        for (NSUInteger i=0; i<sample.length; i++)
            if (bytes[i]<32 && bytes[i]!=9 && bytes[i]!=10 && bytes[i]!=13) return @"binary";
        // The prefix may stop in the middle of a UTF-8 or GB18030 character.
        NSStringEncoding gb = CFStringConvertEncodingToNSStringEncoding(kCFStringEncodingGB_18030_2000);
        for (NSUInteger trim=0; !text && trim<4 && trim<sample.length; trim++) {
            NSData *prefix = trim ? [sample subdataWithRange:NSMakeRange(0,sample.length-trim)] : sample;
            text = [[NSString alloc] initWithData:prefix encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:prefix encoding:gb];
        }
    }
    if (!text.length) return @"unknown";
    NSRange timing = [text rangeOfString:@"\\[(?:[0-9]{1,3}:[0-5][0-9]|[0-9]+,[0-9]+\\])" options:NSRegularExpressionSearch];
    return timing.location != NSNotFound ? @"timed-text" : @"text";
}

static NSArray<NSString *> *IKFileExtensions(void) {
    return @[@"lrc",@"qrc",@"yrc",@"txt",@"json",@"xml",@"dat",@"bin",@"plist",@"cache",@"other"];
}

NSDictionary *IKLyricFileShape(NSURL *url) {
    if (!url.isFileURL) return nil;
    NSNumber *regular=nil, *size=nil, *symlink=nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![url getResourceValue:&symlink forKey:NSURLIsSymbolicLinkKey error:nil] || symlink.boolValue ||
        ![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil]) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    NSData *sample = [handle readDataUpToLength:512 error:nil];
    [handle closeAndReturnError:nil];
    NSString *ext = url.pathExtension.lowercaseString;
    if (![IKFileExtensions() containsObject:ext ?: @""]) ext = @"other";
    return @{@"ext":ext, @"bytes":size, @"header":size.unsignedLongLongValue ? IKHeaderKind(sample) : @"empty"};
}

NSString *IKFileShapeSummary(NSDictionary *shape) {
    if (![shape isKindOfClass:NSDictionary.class] || ![IKFileExtensions() containsObject:shape[@"ext"] ?: @""] ||
        ![@[@"unreadable",@"empty",@"binary",@"unknown",@"text",@"timed-text"] containsObject:shape[@"header"] ?: @""] ||
        ![shape[@"bytes"] isKindOfClass:NSNumber.class] || [shape[@"bytes"] longLongValue] < 0) return nil;
    return [NSString stringWithFormat:@"*.%@ bytes=%llu header=%@",shape[@"ext"],[shape[@"bytes"] unsignedLongLongValue],shape[@"header"]];
}

static NSString *IKReportLine(NSDictionary *s, NSString *bundle) {
    if (![s isKindOfClass:NSDictionary.class] || ![s[@"schema"] isEqual:@1] ||
        ![s[@"bundleID"] isKindOfClass:NSString.class] || [s[@"bundleID"] caseInsensitiveCompare:bundle]!=NSOrderedSame) return nil;
    NSDictionary *fields = s[@"fields"], *extra = s[@"customFields"], *sidecars = s[@"sidecarShapes"];
    if (![fields isKindOfClass:NSDictionary.class]) return nil;
    if (extra && (![extra isKindOfClass:NSDictionary.class] || extra.count > 40)) return nil;
    if (sidecars && ![sidecars isKindOfClass:NSDictionary.class]) return nil;
    NSArray *types = @[@"text",@"number",@"url",@"artwork",@"dictionary",@"array",@"data",@"other"];
    NSMutableArray *keys = [NSMutableArray array], *custom = [NSMutableArray array], *files = [NSMutableArray array];
    for (NSString *key in IKPlaybackFieldNames())
        if ([types containsObject:fields[key] ?: @""]) [keys addObject:[NSString stringWithFormat:@"%@/%@",key,fields[key]]];
    for (id key in extra)
        if (IKMetadataSymbol(key) && [types containsObject:extra[key]]) [custom addObject:[NSString stringWithFormat:@"%@/%@",key,extra[key]]];
    NSDictionary *nested = s[@"nestedFields"];
    if (nested && (![nested isKindOfClass:NSDictionary.class] || nested.count>8)) return nil;
    NSMutableArray *children = [NSMutableArray array];
    for (id key in nested) {
        if (IKMetadataSymbol(key) && [types containsObject:nested[key]]) [children addObject:[NSString stringWithFormat:@"%@/%@",key,nested[key]]];
    }
    [children sortUsingSelector:@selector(compare:)];
    [custom sortUsingSelector:@selector(compare:)];
    NSDictionary *objects = s[@"lyricObjects"];
    if (objects && (![objects isKindOfClass:NSDictionary.class] || objects.count > 8)) return nil;
    NSMutableArray *typesUsed = [NSMutableArray array];
    for (id key in objects) {
        NSDictionary *shape = objects[key];
        if (!IKMetadataSymbol(key) || ![shape isKindOfClass:NSDictionary.class] || !IKMetadataSymbol(shape[@"type"])) continue;
        [typesUsed addObject:[NSString stringWithFormat:@"%@%@/%@",key,[shape[@"array"] isEqual:@YES] ? @"[]" : @"",shape[@"type"]]];
    }
    [typesUsed sortUsingSelector:@selector(compare:)];
    for (NSString *ext in @[@"lrc",@"qrc",@"yrc"]) {
        NSString *file = IKFileShapeSummary(sidecars[ext]);
        if (file) [files addObject:[@"<media>/" stringByAppendingString:file]];
        else if ([s[ext] isEqual:@YES]) [files addObject:ext]; // 0.6.3 snapshot
    }
    if (![@[@"absent",@"file",@"remote",@"other"] containsObject:s[@"asset"] ?: @""]) return nil;
    for (NSString *key in @[@"unknown",@"accessEvents",@"jumpEvents"])
        if (![s[key] isKindOfClass:NSNumber.class] || [s[key] integerValue]<0 || [s[key] integerValue]>999) return nil;
    NSDictionary *result = s[@"result"];
    NSString *evidence = @"observedOnly";
    if ([result isKindOfClass:NSDictionary.class]) {
        if (![@[@"metadata",@"publishedField",@"sidecar",@"audio",@"timedAudio",@"hostModel",@"idle",@"clock",@"unwritten"] containsObject:result[@"source"] ?: @""] ||
            ![result[@"lines"] isKindOfClass:NSNumber.class] || [result[@"lines"] integerValue]<0 || [result[@"lines"] integerValue]>4000) return nil;
        NSString *name = IKMetadataSymbol(result[@"key"]) ? result[@"key"] : @"-";
        evidence = [NSString stringWithFormat:@"%@ key=%@ lines=%ld",result[@"source"],name,(long)[result[@"lines"] integerValue]];
    }
    NSUInteger undisclosed = MAX([s[@"unknown"] integerValue]-(NSInteger)custom.count,0);
    return [NSString stringWithFormat:@"player diagnostic app=%@ version=%@ fields=[%@] custom=[%@] nested=[%@] objects=[%@] otherKeys=%ld omitted=%lu asset=%@ sidecars=[%@] avAccess=%ld avJump=%ld timeline=%@",
            bundle,IKPlayerVersion(s[@"version"]),[keys componentsJoinedByString:@","],[custom componentsJoinedByString:@","],[children componentsJoinedByString:@","],
            [typesUsed componentsJoinedByString:@","],(long)[s[@"unknown"] integerValue],(unsigned long)undisclosed,s[@"asset"],[files componentsJoinedByString:@","],
            (long)[s[@"accessEvents"] integerValue],(long)[s[@"jumpEvents"] integerValue],evidence];
}

NSString *IKDiagnosticSummary(NSDictionary *s, NSString *bundle, double now, double wall) {
    if (![s[@"uptime"] isKindOfClass:NSNumber.class] || ![s[@"wall"] isKindOfClass:NSNumber.class]) return nil;
    double age = now-[s[@"uptime"] doubleValue], wallAge=wall-[s[@"wall"] doubleValue];
    if (!isfinite(age) || !isfinite(wallAge) || age<0 || age>90 || fabs(wallAge-age)>2) return nil;
    return IKReportLine(s,bundle);
}

static NSArray *IKHistoryEntries(NSURL *directory) {
    if (!directory.isFileURL) return nil;
    NSURL *url = [directory URLByAppendingPathComponent:IKPlaybackHistoryName];
    NSNumber *regular=nil, *size=nil;
    if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
        ![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] || size.unsignedIntegerValue>256*1024) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
    NSData *bytes = [handle readDataUpToLength:256*1024+1 error:nil];
    [handle closeAndReturnError:nil];
    if (!bytes.length || bytes.length>256*1024) return nil;
    id entries = [NSPropertyListSerialization propertyListWithData:bytes options:0 format:NULL error:nil];
    return [entries isKindOfClass:NSArray.class] && [entries count]<=24 ? entries : nil;
}

// Each playback adapter is the sole writer in its own directory. Identical metadata shapes share one record.
void IKRememberDiagnostic(NSURL *directory, NSDictionary *packet) {
    NSMutableArray *entries = [IKHistoryEntries(directory) mutableCopy] ?: [NSMutableArray array];
    NSArray *identity = @[@"version",@"bundleID",@"fields",@"customFields",@"nestedFields",@"lyricObjects",@"unknown",@"asset",@"sidecarShapes",@"result"];
    NSUInteger match = [entries indexOfObjectPassingTest:^BOOL(id item, NSUInteger idx, BOOL *stop) {
        if (![item isKindOfClass:NSDictionary.class]) return NO;
        for (NSString *key in identity)
            if (packet[key] != item[key] && ![packet[key] isEqual:item[key]]) return NO;
        return YES;
    }];
    if (match != NSNotFound) [entries removeObjectAtIndex:match];
    if (entries.count >= 24) [entries removeObjectAtIndex:0];
    [entries addObject:packet];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:entries format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    if (data.length && data.length<=256*1024) [data writeToURL:[directory URLByAppendingPathComponent:IKPlaybackHistoryName] atomically:YES];
}

NSString *IKDiagnosticHistory(NSURL *directory, NSString *bundle) {
    NSMutableArray *lines = [NSMutableArray array];
    NSISO8601DateFormatter *date = [NSISO8601DateFormatter new];
    for (NSDictionary *packet in IKHistoryEntries(directory)) {
        NSString *summary = IKReportLine(packet,bundle);
        if (!summary || ![packet[@"wall"] isKindOfClass:NSNumber.class]) continue;
        double stamp = [packet[@"wall"] doubleValue];
        if (!isfinite(stamp) || stamp<=0 || stamp>1e11) continue;
        NSString *when = [date stringFromDate:[NSDate dateWithTimeIntervalSince1970:stamp]];
        [lines addObject:[NSString stringWithFormat:@"%@ %@",when,summary]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}

#pragma mark 原生同步状态（0.6.8）

static NSDictionary *IKHostStateNames(void) {
    return @{@"off":@"未开启", @"probing":@"刚装好，观察中", @"armed":@"已启用", @"paused":@"已暂停",
             @"disabled":@"已自动停用（上次探测时播放器没有正常结束）",
             @"disabled-kills":@"已自动停用（装着钩子时连续两次在播放中被结束）", @"unwritable":@"保护记录写不进去，未启用"};
}

// 类名.方法名：字母、数字、下划线、点、冒号、美元符号
static BOOL IKHookName(id name) {
    if (![name isKindOfClass:NSString.class] || ![name length] || [name length] > 160) return NO;
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:$"];
    return [name rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static NSInteger IKCount(id value) {
    return [value isKindOfClass:NSNumber.class] ? MAX(0, MIN([value integerValue], 999999)) : 0;
}

// 之前一次运行：什么时候开始、活了多久、最后在前台还是后台、在不在播放、内存、钩子开没开、怎么结束的
static NSString *IKSessionLine(NSDictionary *s) {
    if (![s isKindOfClass:NSDictionary.class]) return nil;
    double started = [s[@"started"] isKindOfClass:NSNumber.class] ? [s[@"started"] doubleValue] : 0;
    double lived = [s[@"lived"] isKindOfClass:NSNumber.class] ? [s[@"lived"] doubleValue] : -1;
    double rate = [s[@"rate"] isKindOfClass:NSNumber.class] ? [s[@"rate"] doubleValue] : 0;
    NSInteger mb = [s[@"mb"] isKindOfClass:NSNumber.class] ? [s[@"mb"] integerValue] : -1;
    if (!isfinite(started) || started <= 0 || started > 1e11 || !isfinite(lived) || lived < 0 || lived > 1e8 || !isfinite(rate)) return nil;
    NSDictionary *states = @{@"launch":@"启动中", @"foreground":@"前台", @"background":@"后台", @"terminated":@"已退出"};
    NSString *state = states[s[@"state"] ?: @""] ?: @"未知";
    NSString *when = [[NSISO8601DateFormatter new] stringFromDate:[NSDate dateWithTimeIntervalSince1970:started]];
    NSString *end = [s[@"clean"] isEqual:@YES] ? @"收到退出通知（用户划掉或正常退出）"
        : rate > 0 ? @"没收到退出通知，最后还在播放（播放中被系统结束或崩溃）"
                   : @"没收到退出通知，最后已暂停（多半是暂停后被系统回收，正常）";
    return [NSString stringWithFormat:@"  之前的运行：%@ 起 %.1f 分钟，最后在%@、%@，内存 %@，内部歌词钩子=%@，结束=%@",
            when, lived / 60, state, rate > 0 ? @"播放中" : @"未播放",
            mb >= 0 && mb < 100000 ? [NSString stringWithFormat:@"%ld MB", (long)mb] : @"未知",
            [s[@"hooks"] isEqual:@YES] ? @"开" : @"关", end];
}

static BOOL IKNativePacket(NSDictionary *packet, NSString *bundle) {
    return [packet isKindOfClass:NSDictionary.class] && [packet[@"schema"] isEqual:@1] &&
        [packet[@"bundleID"] isKindOfClass:NSString.class] && [packet[@"bundleID"] caseInsensitiveCompare:bundle] == NSOrderedSame &&
        [packet[@"host"] isKindOfClass:NSDictionary.class];
}

NSString *IKNativeSyncSummary(NSDictionary *packet, NSString *bundle) {
    if (!IKNativePacket(packet, bundle)) return nil;
    NSDictionary *host = packet[@"host"];
    NSString *state = IKHostStateNames()[host[@"state"] ?: @""] ?: @"未知";
    NSString *type = IKMetadataSymbol(host[@"type"]) ? host[@"type"] : @"-";
    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"%@ 原生同步 插件=%@ 即时上报=%@ 次数=%ld 内部歌词=%@ 类=%ld 方法=%ld 送检=%ld 候选=%ld 采用=%ld 已核对=%d 来源=%@",
        bundle, IKPlayerVersion(packet[@"build"]), [packet[@"infoHook"] isEqual:@YES] ? @"已接入" : @"未接入", (long)IKCount(packet[@"infoCalls"]),
        state, (long)IKCount(host[@"classes"]), (long)IKCount(host[@"hooks"]), (long)IKCount(host[@"offers"]),
        (long)IKCount(host[@"candidates"]), (long)IKCount(host[@"adopted"]), [host[@"confirmed"] isEqual:@YES], type]];
    NSString *transport = IKLyricTransportSummary(packet[@"transport"]);
    if (transport) [lines addObject:[@"  插件歌词监听 " stringByAppendingString:transport]];
    NSMutableArray *names = [NSMutableArray array];
    NSArray *rawNames = [host[@"names"] isKindOfClass:NSArray.class] ? host[@"names"] : @[];
    for (id name in rawNames) if (names.count < 16 && IKHookName(name)) [names addObject:name];
    if (names.count) [lines addObject:[@"  包住的方法: " stringByAppendingString:[names componentsJoinedByString:@", "]]];
    NSInteger mb = [packet[@"mb"] isKindOfClass:NSNumber.class] ? MIN(MAX([packet[@"mb"] integerValue], -1), 99999) : -1;
    if (mb >= 0) [lines addObject:[NSString stringWithFormat:@"  播放器此刻内存 %ld MB", (long)mb]];
    NSArray *sessions = [packet[@"sessions"] isKindOfClass:NSArray.class] ? packet[@"sessions"] : @[];
    for (NSUInteger i = sessions.count > 5 ? sessions.count - 5 : 0; i < sessions.count; i++) {
        NSString *line = IKSessionLine(sessions[i]);
        if (line) [lines addObject:line];
    }
    NSArray *trace = [packet[@"trace"] isKindOfClass:NSArray.class] ? packet[@"trace"] : @[];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSUInteger i = trace.count > 24 ? trace.count - 24 : 0; i < trace.count; i++) {
        NSDictionary *entry = trace[i];
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSArray *labels = entry[@"f"];
        if (![labels isKindOfClass:NSArray.class] || labels.count != 3 || ![entry[@"t"] isKindOfClass:NSNumber.class] ||
            ![entry[@"pos"] isKindOfClass:NSNumber.class]) continue;
        double t = [entry[@"t"] doubleValue], pos = [entry[@"pos"] doubleValue];
        double rate = [entry[@"rate"] isKindOfClass:NSNumber.class] ? [entry[@"rate"] doubleValue] : -1;
        if (!isfinite(t) || !isfinite(pos) || !isfinite(rate) || t < 0 || t > 1e7 || pos < -1 || pos > 1e6) continue;
        [rows addObject:[NSString stringWithFormat:@"  %.2f %.2f x%.1f %ld,%ld,%ld", t, pos, rate,
            (long)IKCount(labels[0]), (long)IKCount(labels[1]), (long)IKCount(labels[2])]];
    }
    if (rows.count) {
        [lines addObject:@"  显示字段变化（秒 进度 速率 标题#,歌手#,专辑#；同一个编号是同一段文字，0 是空）:"];
        [lines addObjectsFromArray:rows];
    }
    return [lines componentsJoinedByString:@"\n"];
}

NSString *IKNativeSyncBrief(NSDictionary *packet, NSString *bundle, double wall) {
    if (!IKNativePacket(packet, bundle) || ![packet[@"infoHook"] isEqual:@YES]) return nil;
    NSDictionary *host = packet[@"host"];
    double age = [packet[@"wall"] isKindOfClass:NSNumber.class] ? wall - [packet[@"wall"] doubleValue] : -1;
    NSString *when = age >= 0 && age < 90 ? @"刚刚" : age >= 0 && age < 86400 ? [NSString stringWithFormat:@"%ld 分钟前", (long)(age / 60) + 1] : @"较早";
    NSString *state = IKHostStateNames()[host[@"state"] ?: @""] ?: @"未知";
    NSString *found = IKCount(host[@"adopted"]) > 0 ? @"，已读到整首歌词" : @"";
    NSArray *sessions = [packet[@"sessions"] isKindOfClass:NSArray.class] ? packet[@"sessions"] : @[];
    NSDictionary *last = sessions.lastObject;
    BOOL killed = [last isKindOfClass:NSDictionary.class] && ![last[@"clean"] isEqual:@YES] &&
        [last[@"rate"] isKindOfClass:NSNumber.class] && [last[@"rate"] doubleValue] > 0;
    return [NSString stringWithFormat:@"插件 %@ 已接入即时上报（最后上报：%@）；内部歌词：%@%@%@",
            IKPlayerVersion(packet[@"build"]), when, state, found,
            killed ? @"。上一次播放器是在播放中被结束的，详情见导出的诊断" : @""];
}
