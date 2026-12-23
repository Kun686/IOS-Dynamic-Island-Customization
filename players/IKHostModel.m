#import "IKHostModel.h"
#import "IKLyricsTimeline.h"
#import <objc/runtime.h>
#import <objc/message.h>

static BOOL IKHas(NSString *lower, NSArray<NSString *> *needles) {
    for (NSString *n in needles) if ([lower containsString:n]) return YES;
    return NO;
}

// 一个对象上可以读的字段：字典取键，其余取声明过的属性（最多向上看 4 层父类、48 个）。
// 返回 名字 → 类型：s 字符串 / n 数值 / o 其他对象
static NSDictionary<NSString *, NSString *> *IKReadableFields(id object) {
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    if ([object isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = object;
        if (d.count > 64) return fields;
        for (id key in d) {
            if (![key isKindOfClass:NSString.class] || [key length] > 64) continue;
            id v = d[key];
            fields[key] = [v isKindOfClass:NSString.class] ? @"s" : [v isKindOfClass:NSNumber.class] ? @"n" : @"o";
        }
        return fields;
    }
    Class cls = object_getClass(object);
    for (int depth = 0; cls && cls != NSObject.class && depth < 4 && fields.count < 48; depth++, cls = class_getSuperclass(cls)) {
        unsigned count = 0;
        objc_property_t *list = class_copyPropertyList(cls, &count);
        for (unsigned i = 0; i < count && fields.count < 48; i++) {
            const char *raw = property_getName(list[i]);
            const char *attrs = property_getAttributes(list[i]);
            if (!raw || !attrs || attrs[0] != 'T' || strlen(raw) > 64) continue;
            NSString *name = @(raw);
            if (fields[name] || ![object respondsToSelector:NSSelectorFromString(name)]) continue;
            char t = attrs[1];
            if (t == '@') {
                if (attrs[2] == '?') continue; // block
                fields[name] = strncmp(attrs+2, "\"NSString\"", 10) == 0 || strncmp(attrs+2, "\"NSMutableString\"", 17) == 0 ? @"s" : @"o";
            } else if (strchr("qQiIlLsSdf", t)) {
                fields[name] = @"n";
            }
        }
        free(list);
    }
    return fields;
}

static id IKReadField(id object, NSString *name) {
    @try {
        return [object isKindOfClass:NSDictionary.class] ? [(NSDictionary *)object objectForKey:name] : [object valueForKey:name];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

// 在候选名字里按优先级挑一个：先找完全相同的，再找包含的
static NSString *IKPickField(NSDictionary<NSString *, NSString *> *fields, NSString *kind, NSArray<NSString *> *exact,
                             NSArray<NSString *> *contains, NSArray<NSString *> *excluded) {
    NSArray *names = [fields.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *want in exact) {
        for (NSString *name in names)
            if ([fields[name] isEqual:kind] && [name.lowercaseString isEqual:want]) return name;
    }
    for (NSString *want in contains) {
        for (NSString *name in names) {
            NSString *lower = name.lowercaseString;
            if ([fields[name] isEqual:kind] && [lower containsString:want] && !IKHas(lower, excluded)) return name;
        }
    }
    return nil;
}

// 一组同类对象（或字典）→ 行。至少 5 行、八成以上的元素读得出文本和时间、时间基本递增才算
static NSArray *IKRowsFromItems(NSArray *items) {
    if (items.count < 5 || items.count > 4000) return nil;
    id first = items.firstObject;
    BOOL dictionaries = [first isKindOfClass:NSDictionary.class];
    Class cls = dictionaries ? NSDictionary.class : object_getClass(first);
    NSDictionary *fields = IKReadableFields(first);
    NSArray *noise = @[@"trans", @"roma", @"font", @"color", @"name", @"url", @"path", @"id", @"type"];
    NSString *textKey = IKPickField(fields, @"s", @[@"text", @"lyric", @"content", @"sentence", @"line", @"lyrictext", @"linetext", @"str"],
                                    @[@"text", @"lyric", @"content", @"sentence"], noise);
    NSArray *notStart = @[@"end", @"duration", @"count", @"index", @"width", @"height", @"size", @"type", @"font", @"color", @"length"];
    NSString *startKey = IKPickField(fields, @"n", @[@"start", @"starttime", @"startms", @"begin", @"begintime", @"time", @"timestamp", @"timems", @"offset"],
                                     @[@"start", @"begin", @"time", @"offset"], notStart);
    if (!textKey || !startKey) return nil;
    NSString *lengthKey = IKPickField(fields, @"n", @[@"duration", @"durationms"], @[@"duration"], @[@"total", @"song", @"track"]);
    NSMutableArray *rows = [NSMutableArray array];
    double previous = -1;
    NSUInteger inversions = 0;
    for (id item in items) {
        if (dictionaries ? ![item isKindOfClass:NSDictionary.class] : object_getClass(item) != cls) continue;
        id text = IKReadField(item, textKey), start = IKReadField(item, startKey);
        if (![text isKindOfClass:NSString.class] || ![start isKindOfClass:NSNumber.class]) continue;
        double at = [start doubleValue];
        if (!isfinite(at) || at < 0 || [text length] > 2048) continue;
        NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trimmed.length) continue;
        if (at < previous) inversions++;
        previous = at;
        NSMutableDictionary *row = [@{@"start":@(at), @"text":trimmed} mutableCopy];
        id length = lengthKey ? IKReadField(item, lengthKey) : nil;
        if ([length isKindOfClass:NSNumber.class] && isfinite([length doubleValue]) && [length doubleValue] > 0) row[@"duration"] = length;
        [rows addObject:row];
    }
    if (rows.count < 5 || rows.count * 5 < items.count * 4 || inversions * 10 > rows.count) return nil;
    return rows;
}

static BOOL IKLooksLikeTimedText(NSString *text) {
    if (text.length < 24 || [text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > IKMaxLyricBytes) return NO;
    return IKParseTimedLyrics(text, 0).count >= 5;
}

static NSDictionary *IKCandidateIn(id object, int depth, int *budget) {
    if (!object || *budget <= 0) return nil;
    (*budget)--;
    NSString *type = NSStringFromClass([object class]) ?: @"";
    if ([object isKindOfClass:NSString.class]) {
        return IKLooksLikeTimedText(object) ? @{@"kind":@"text", @"payload":[object copy], @"type":@"NSString"} : nil;
    }
    if ([object isKindOfClass:NSData.class]) {
        if ([object length] < 24 || [object length] > IKMaxLyricBytes) return nil;
        NSString *text = IKDecodeLyricText(object);
        return text && IKLooksLikeTimedText(text) ? @{@"kind":@"text", @"payload":text, @"type":@"NSData"} : nil;
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSArray *items = object;
        if (items.count < 5 || items.count > 4000) return nil;
        if ([items.firstObject isKindOfClass:NSString.class]) {
            NSMutableString *joined = [NSMutableString string];
            for (id line in items) {
                if (![line isKindOfClass:NSString.class] || joined.length > IKMaxLyricBytes) return nil;
                [joined appendFormat:@"%@\n", line];
            }
            return IKLooksLikeTimedText(joined) ? @{@"kind":@"text", @"payload":joined, @"type":@"NSArray"} : nil;
        }
        NSArray *rows = IKRowsFromItems(items);
        if (!rows) return nil;
        id first = items.firstObject;
        NSString *element = [first isKindOfClass:NSDictionary.class] ? @"NSDictionary" : NSStringFromClass([first class]);
        return @{@"kind":@"rows", @"payload":rows, @"type":element ?: @""};
    }
    if (depth >= 2) return nil;
    // 系统自己的类不往里看：界面元素、数值、日期这些不会装着一整首歌词
    BOOL dictionary = [object isKindOfClass:NSDictionary.class];
    if (!dictionary) {
        for (NSString *prefix in @[@"UI", @"CA", @"NS", @"_", @"OS_", @"AV", @"MP", @"CK", @"WK"])
            if ([type hasPrefix:prefix]) return nil;
    }
    NSDictionary *fields = IKReadableFields(object);
    NSArray *wanted = @[@"lyric", @"line", @"sentence", @"qrc", @"lrc", @"content", @"text"];
    NSArray *noise = @[@"font", @"color", @"view", @"label", @"layer", @"delegate", @"image", @"height", @"width", @"trans", @"roma"];
    for (NSString *name in [fields.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *lower = name.lowercaseString;
        if ([fields[name] isEqual:@"n"] || !IKHas(lower, wanted) || IKHas(lower, noise)) continue;
        NSDictionary *found = IKCandidateIn(IKReadField(object, name), depth + 1, budget);
        if (found) {
            if (dictionary) return found;
            NSMutableDictionary *named = [found mutableCopy];
            named[@"type"] = [NSString stringWithFormat:@"%@.%@", type, name];
            return named;
        }
    }
    return nil;
}

NSDictionary *IKHostLyricCandidate(id object) {
    @try {
        int budget = 24;
        return IKCandidateIn(object, 0, &budget);
    } @catch (__unused NSException *e) {
        return nil;
    }
}

NSArray<NSDictionary *> *IKResolveHostCandidate(NSDictionary *candidate, double duration) {
    id payload = candidate[@"payload"];
    if ([candidate[@"kind"] isEqual:@"text"]) {
        NSArray *lines = [payload isKindOfClass:NSString.class] ? IKParseTimedLyrics(payload, duration) : nil;
        double last = [lines.lastObject[@"start"] doubleValue];
        if (lines.count < 5 || (duration > 0 && last > duration + 30)) return nil;
        // 和整首行数组同一条规则：最后一句不到这首歌时长的两成，多半是别的歌（播放器会预先加载下一首的歌词）
        if (duration >= 30 && last < duration * 0.2) return nil;
        return lines;
    }
    if (![candidate[@"kind"] isEqual:@"rows"] || ![payload isKindOfClass:NSArray.class]) return nil;
    double largest = 0;
    for (NSDictionary *row in payload) largest = MAX(largest, [row[@"start"] doubleValue]);
    // 秒还是毫秒：哪一种换算后落在这首歌的时长里就用哪一种；没有时长时，超过两小时的数只能是毫秒
    BOOL ms;
    if (duration > 0) {
        // 最后一句的开始时间要落在这首歌里，而且不能离结尾太远（不到时长的两成，多半是别的歌或者单位不对）
        BOOL (^fits)(double) = ^BOOL(double last) { return last <= duration + 30 && (duration < 30 || last >= duration * 0.2); };
        BOOL asSeconds = fits(largest), asMillis = fits(largest / 1000);
        if (!asSeconds && !asMillis) return nil;
        ms = !asSeconds;
    } else {
        ms = largest > 7200;
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSDictionary *row in payload) {
        NSMutableDictionary *copy = [@{@"start":@([row[@"start"] doubleValue] / (ms ? 1000 : 1)), @"text":row[@"text"] ?: @""} mutableCopy];
        if (row[@"duration"]) copy[@"duration"] = @([row[@"duration"] doubleValue] / (ms ? 1000 : 1));
        [rows addObject:copy];
    }
    NSArray *lines = IKNormalizeLyricLines(rows, NO, duration);
    return lines.count >= 5 ? lines : nil;
}

BOOL IKTimelineContainsLyric(NSArray<NSDictionary *> *lines, NSString *lyric) {
    NSString *want = IKLyricFold(lyric);
    if (!want.length) return NO;
    for (NSDictionary *line in lines)
        if ([IKLyricFold(line[@"text"]) isEqual:want]) return YES;
    return NO;
}

// 同一个文件系统位置在 iOS 上可能写成 /var/… 或 /private/var/…，比较前统一去掉 /private
static NSString *IKPlainPath(NSString *path) {
    return [path hasPrefix:@"/private/"] ? [path substringFromIndex:8] : path;
}

// 方法名（小写）是不是“收到整首歌词”的入口。0.6.8 包的是所有名字里带 lyric / sentence 的方法，
// 真机上（#191，QQ 音乐 21.0）包住了 setSentence:、updateSentence: 这类每句、每帧都会调用的方法，播放器之后在后台被结束。
// 那次真正读到歌词的是一整段带时间的文本（诊断里 key=NSString），所以现在只包接收整段文本的那几个
BOOL IKHostLyricSelector(NSString *selector) {
    NSString *name = selector.lowercaseString;
    if (![name hasSuffix:@":"] || [name componentsSeparatedByString:@":"].count != 2) return NO;
    BOOL topic = [name containsString:@"lyric"] || [name containsString:@"lrc"] || [name containsString:@"qrc"];
    BOOL whole = [name containsString:@"content"] || [name isEqual:@"setlyric:"] || [name isEqual:@"setlrc:"] ||
                 [name isEqual:@"setqrc:"] || [name containsString:@"lyricstring"] || [name containsString:@"lyrictext"];
    if (!topic || !whole) return NO;
    for (NSString *noise in @[@"sentence", @"line", @"ground", @"update", @"parser", @"word", @"char", @"index", @"time",
                              @"progress", @"color", @"font", @"view", @"frame", @"delegate", @"hidden", @"alpha", @"image",
                              @"button", @"label", @"cell", @"animat", @"block", @"handler", @"callback", @"completion",
                              @"gesture", @"height", @"width", @"scroll", @"layout", @"trans", @"roma"])
        if ([name containsString:noise]) return NO;
    return YES;
}

// 来源名：类名.方法名，去掉冒号（诊断里只收字母、数字、点、下划线和连字符）
static NSString *IKHookSource(const char *cls, const char *sel) {
    NSString *name = [[NSString stringWithFormat:@"%s.%s", cls, sel] stringByReplacingOccurrencesOfString:@":" withString:@""];
    return name.length > 96 ? [name substringToIndex:96] : name;
}

NSDictionary *IKInstallHostLyricHooks(NSString *imagePrefix, void (^offer)(id text, NSString *source)) {
    NSMutableArray *names = [NSMutableArray array];
    NSUInteger classes = 0, hooks = 0, scanned = 0;
    unsigned imageCount = 0;
    NSString *prefix = IKPlainPath(imagePrefix);
    const char **images = prefix.length > 1 ? objc_copyImageNames(&imageCount) : NULL;
    for (unsigned i = 0; i < imageCount && hooks < 24 && classes < 160; i++) {
        NSString *image = images[i] ? IKPlainPath(@(images[i])) : nil;
        if (!image || ![image hasPrefix:prefix]) continue;
        unsigned classCount = 0;
        const char **classNames = objc_copyClassNamesForImage(images[i], &classCount);
        for (unsigned j = 0; j < classCount && scanned < 300000 && hooks < 24 && classes < 160; j++) {
            scanned++;
            // 本插件自己的类（IK 开头，例如 IKPlayerLyrics）不包
            if (!classNames[j] || strncmp(classNames[j], "IK", 2) == 0 || !strcasestr(classNames[j], "lyric")) continue;
            Class cls = objc_lookUpClass(classNames[j]);
            if (!cls) continue;
            classes++;
            unsigned methodCount = 0, taken = 0;
            Method *methods = class_copyMethodList(cls, &methodCount);
            for (unsigned k = 0; k < methodCount && taken < 4 && hooks < 24; k++) {
                SEL sel = method_getName(methods[k]);
                const char *name = sel_getName(sel);
                if (!name || !IKHostLyricSelector(@(name)) || method_getNumberOfArguments(methods[k]) != 3) continue;
                char returns[8] = {0}, argument[8] = {0};
                method_getReturnType(methods[k], returns, sizeof(returns));
                method_getArgumentType(methods[k], 2, argument, sizeof(argument));
                // 只包 -(void)x:(id) 这一种，调用约定确定；参数是 block（@?）的不碰
                if (strcmp(returns, "v") != 0 || strcmp(argument, "@") != 0) continue;
                IMP original = method_getImplementation(methods[k]);
                if (!original || original == (IMP)_objc_msgForward) continue;
                NSString *source = IKHookSource(classNames[j], name);
                IMP wrapper = imp_implementationWithBlock(^(id receiver, id value) {
                    ((void (*)(id, SEL, id))original)(receiver, sel, value);
                    // 在播放器自己的线程上只看类型和长度，不读它的任何属性；解析在插件自己的队列里做
                    NSUInteger length = [value isKindOfClass:NSString.class] ? [(NSString *)value length]
                                      : [value isKindOfClass:NSData.class] ? [(NSData *)value length] : 0;
                    if (length >= 24 && length <= IKMaxLyricBytes) offer(value, source);
                });
                method_setImplementation(methods[k], wrapper);
                hooks++;
                taken++;
                if (names.count < 16) [names addObject:[NSString stringWithFormat:@"%s.%s", classNames[j], name]];
            }
            free(methods);
        }
        free(classNames);
    }
    free(images);
    return @{@"classes":@(classes), @"hooks":@(hooks), @"names":names};
}

const double IKLaunchGuardRest = 6 * 3600;

NSDictionary *IKLaunchGuardNext(NSDictionary *record, NSString *build, double wall) {
    build = build ?: @"";
    NSInteger streak = 0;
    if ([record isKindOfClass:NSDictionary.class] && [record[@"build"] isEqual:build]) {
        NSString *state = [record[@"state"] isKindOfClass:NSString.class] ? record[@"state"] : @"";
        NSInteger old = [record[@"streak"] isKindOfClass:NSNumber.class] ? MAX(0, [record[@"streak"] integerValue]) : 0;
        if ([state isEqual:@"init"] || [state isEqual:@"starting"]) {
            streak = old + 1;   // 上一次停在构造函数里，或者在前台开始工作后没活过观察期
        } else if ([state isEqual:@"loaded"] || [state isEqual:@"left"]) {
            streak = old;       // 没到前台就结束了，或者观察期内退到后台 / 被关掉：不算，也不清零
        } else if ([state isEqual:@"safe"]) {
            double since = [record[@"since"] isKindOfClass:NSNumber.class] ? [record[@"since"] doubleValue] : 0;
            if (wall >= since && wall - since < IKLaunchGuardRest)
                return @{@"build":build, @"state":@"safe", @"streak":@(old), @"since":@(since), @"wall":@(wall)};
            streak = 1;         // 歇够了再试一次；这一次又很快没了就马上回到 safe
        }
        if (streak >= 2) return @{@"build":build, @"state":@"safe", @"streak":@(streak), @"since":@(wall), @"wall":@(wall)};
    }
    return @{@"build":build, @"state":@"init", @"streak":@(streak), @"wall":@(wall)};
}

NSString *IKHostModelDecision(NSDictionary *options, NSDictionary *guard, NSString *build) {
    if (![options isKindOfClass:NSDictionary.class] || ![options[@"hostModel"] isEqual:@YES]) return @"off";
    if (![guard isKindOfClass:NSDictionary.class]) return @"probe";
    BOOL sameRun = [guard[@"build"] isEqual:build ?: @""] && [guard[@"epoch"] ?: @0 isEqual:options[@"epoch"] ?: @0];
    // probing：上次装好钩子后没活过观察期就没了（按崩溃算）；disabled：已经因此停用
    if (sameRun && [@[@"probing", @"disabled"] containsObject:guard[@"state"] ?: @""]) return @"disabled";
    // 装着钩子时连续两次“播放中被结束”（见 IKSessionEndedWhilePlaying）：也停用，直到用户重新打开开关或换了插件版本
    if (sameRun && [guard[@"kills"] isKindOfClass:NSNumber.class] && [guard[@"kills"] integerValue] >= 2) return @"disabled";
    return @"probe";
}

BOOL IKSessionEndedWhilePlaying(NSDictionary *session) {
    if (![session isKindOfClass:NSDictionary.class] || [session[@"clean"] isEqual:@YES]) return NO;
    return [session[@"rate"] isKindOfClass:NSNumber.class] && [session[@"rate"] doubleValue] > 0;
}
