#import "IKAvatarProxy.h"
#import "IKLocalAvatar.h"
#import "IKNetLyrics.h"
#import "IKPrefs.h"
#import "IKNotificationSource.h"
#import "IKController.h"
#import <ImageIO/ImageIO.h>
#import <Intents/INIntent.h>
#import <Intents/INIntentErrors.h>
#import <IntentsUI/INImage+IntentsUI.h>
#import <UserNotifications/UNNotificationAttachment.h>
#import <UserNotifications/UNNotificationContent.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <errno.h>
#import <os/log.h>
#import <sys/stat.h>
#import <unistd.h>

#ifndef IKNotifLogPath
#define IKNotifLogPath [IKDataDir stringByAppendingPathComponent:@"notif.log"]
#endif
#ifndef IKAvatarSystemLog
#define IKAvatarSystemLog(line) os_log(OS_LOG_DEFAULT, "%{public}@", (line))
#endif

static NSString *const IKIntentsProxyScheme = @"intents-remote-image-proxy";
static NSString *const IKIntentsImageServiceIdentifier = @"com.apple.Intents.INImageServiceConnection";
static NSString *const IKStorageServiceQueryKey = @"storageServiceIdentifier";

// The USB reader recognizes this fixed schema. Error userInfo and notification values stay out of the system marker.
static void IKAvatarResult(NSUInteger trace, NSString *stage, NSString *status, NSError *error, NSUInteger source) {
    static NSSet<NSString *> *domains;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        domains = [NSSet setWithObjects:INIntentErrorDomain, NSPOSIXErrorDomain, NSCocoaErrorDomain, NSOSStatusErrorDomain,
                   NSMachErrorDomain, NSURLErrorDomain, @"YcLDDAvatar", nil];
    });
    NSString *domain = error ? ([domains containsObject:error.domain] ? error.domain : @"other") : @"-";
    NSString *line = [NSString stringWithFormat:@"IKAvatar result=%lu stage=%@ status=%@ domain=%@ code=%ld source=%lu",
                      (unsigned long)trace, stage, status, domain, (long)error.code, (unsigned long)source];
    IKAvatarSystemLog(line);
}

static NSString *IKNotificationVersion(void) {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    return [NSString stringWithFormat:@"version=%@ build=%@",
            info[@"CFBundleShortVersionString"] ?: @"-", info[@"CFBundleVersion"] ?: @"-"];
}

static void IKNotifLog(NSString *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:args];
    va_end(args);

    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [NSDateFormatter new];
        df.dateFormat = @"MM-dd HH:mm:ss";
        [[NSFileManager defaultManager] createDirectoryAtPath:[IKNotifLogPath stringByDeletingLastPathComponent]
                                  withIntermediateDirectories:YES attributes:nil error:nil];
    });
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [df stringFromDate:[NSDate date]], msg];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:IKNotifLogPath];
    if (!h) {
        [line writeToFile:IKNotifLogPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    // 日志超过 200KB 就清空重写
    if ([h seekToEndOfFile] > 200 * 1024) [h truncateFileAtOffset:0];
    [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [h closeFile];
}

static NSString *IKString(id obj, NSString *key) {
    @try {
        id v = [obj valueForKey:key];
        return [v isKindOfClass:[NSString class]] ? v : nil;
    } @catch (__unused NSException *e) {
        return nil;
    }
}

// 列出一个对象所属类（含父类，到 NSObject 为止）的属性名和类型，只用于诊断
static NSString *IKDescribeProperties(id obj) {
    if (!obj) return @"(nil)";
    NSMutableArray *parts = [NSMutableArray array];
    for (Class c = [obj class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(c, &count);
        for (unsigned int i = 0; i < count; i++) {
            const char *attr = property_getAttributes(props[i]) ?: "";
            NSString *type = [[[NSString stringWithUTF8String:attr] componentsSeparatedByString:@","] firstObject];
            [parts addObject:[NSString stringWithFormat:@"%s:%@", property_getName(props[i]), type]];
        }
        free(props);
    }
    return [NSString stringWithFormat:@"%@{%@}", NSStringFromClass([obj class]), [parts componentsJoinedByString:@" "]];
}

static id IKValue(id obj, NSString *key) {
    @try {
        if (![obj respondsToSelector:NSSelectorFromString(key)]) return nil;
        return [obj valueForKey:key];
    } @catch (__unused NSException *e) {
        return nil;
    }
}

static id IKPayloadField(id object, NSString *key) {
    return [object isKindOfClass:NSDictionary.class] ? [(NSDictionary *)object objectForKey:key] : IKValue(object, key);
}

static NSString *IKPathShape(NSString *path) {
    if (path.length == 0) return @"-";
    NSArray<NSString *> *components = path.pathComponents;
    NSUInteger libraryIndex = [components indexOfObject:@"Library"];
    if (libraryIndex != NSNotFound) {
        NSUInteger count = MIN(components.count - libraryIndex, 3);
        return [[components subarrayWithRange:NSMakeRange(libraryIndex, count)]
                componentsJoinedByString:@"/"];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in components) {
        if (part.length == 0 || [part isEqualToString:@"/"]) continue;
        [parts addObject:part];
        if (parts.count == 2) break;
    }
    return parts.count ? [parts componentsJoinedByString:@"/"] : @"-";
}

// 只记录值的形状和本地文件可读性，不记录通知正文、完整路径或图片内容。
static NSString *IKValueShape(id value) {
    if (!value || value == [NSNull null]) return @"empty";
    if ([value isKindOfClass:[UIImage class]]) {
        UIImage *image = value;
        return [NSString stringWithFormat:@"image %.0fx%.0f", image.size.width, image.size.height];
    }
    if ([value isKindOfClass:[NSData class]]) {
        return [NSString stringWithFormat:@"data.len=%lu", (unsigned long)[(NSData *)value length]];
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [NSString stringWithFormat:@"number=%@", [(NSNumber *)value boolValue] ? @"true" : @"false"];
    }
    NSURL *url = [value isKindOfClass:[NSURL class]] ? value : nil;
    NSString *string = [value isKindOfClass:[NSString class]] ? value : nil;
    if (string.length) {
        NSURL *candidate = [NSURL URLWithString:string];
        if (candidate.scheme.length) url = candidate;
    }
    if (url) {
        if ([url.scheme.lowercaseString isEqual:IKIntentsProxyScheme])
            return [NSString stringWithFormat:@"url.scheme=%@", IKIntentsProxyScheme];
        NSString *path = url.path ?: @"";
        BOOL readable = url.isFileURL && [[NSFileManager defaultManager] isReadableFileAtPath:path];
        return [NSString stringWithFormat:@"url.scheme=%@ path=%@ ext=%@ readable=%d",
                url.scheme ?: @"-", IKPathShape(path), path.pathExtension ?: @"-", readable];
    }
    if (string) {
        NSString *expanded = [string stringByExpandingTildeInPath];
        BOOL pathLike = [expanded hasPrefix:@"/"] || [expanded containsString:@"/"];
        BOOL readable = pathLike && [[NSFileManager defaultManager] isReadableFileAtPath:expanded];
        return [NSString stringWithFormat:@"string.len=%lu ext=%@%@",
                (unsigned long)string.length, expanded.pathExtension ?: @"-",
                pathLike ? [NSString stringWithFormat:@" path=%@ readable=%d", IKPathShape(expanded), readable] : @""];
    }
    return NSStringFromClass([value class]);
}

static UIImage *IKImageFromValueEnhanced(id value);
static UIImage *IKImageFromRemoteURL(NSURL *url);

static void IKLogINImageMethodsOnce(id imageObject) {
    if (!imageObject) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (Class c = [imageObject class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
            unsigned int count = 0;
            Method *methods = class_copyMethodList(c, &count);
            for (unsigned int i = 0; i < count; i++) {
                NSString *name = NSStringFromSelector(method_getName(methods[i]));
                NSString *lower = name.lowercaseString;
                if ([lower containsString:@"image"] || [lower containsString:@"fetch"]
                    || [lower containsString:@"retrieve"] || [lower containsString:@"url"]) {
                    if (![names containsObject:name]) [names addObject:name];
                }
            }
            free(methods);
        }
        [names sortUsingSelector:@selector(compare:)];
        IKNotifLog(@"INImage对象：class=%@ methods=%@", NSStringFromClass([imageObject class]),
                   names.count ? [names componentsJoinedByString:@","] : @"-");
    });
}

static UIImage *IKImageFromNamedValue(NSString *name) {
    if (name.length == 0) return nil;

    if ([name hasPrefix:@"file://"]) {
        NSURL *url = [NSURL URLWithString:name];
        if (url.isFileURL) {
            UIImage *image = [UIImage imageWithContentsOfFile:url.path];
            if (image) return image;
        }
    }

    NSString *expanded = [name stringByExpandingTildeInPath];
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    if ([expanded hasPrefix:@"/"]) [paths addObject:expanded];

    NSString *leaf = expanded.lastPathComponent;
    if (leaf.length == 0) leaf = expanded;
    NSArray<NSString *> *directories = @[
        @"/var/mobile/Library/BulletinBoard/Images",
        @"/var/mobile/Library/BulletinBoard/Images/Attachments",
        @"/var/mobile/Library/BulletinBoard/Attachments",
        @"/var/mobile/Library/BulletinBoard",
        @"/var/mobile/Library/SpringBoard/SharedImages",
        @"/var/mobile/Library/SpringBoard/Images",
        @"/var/mobile/Library/Notifications/Images",
        @"/var/mobile/Library/Notifications/Attachments",
        @"/var/mobile/Library/NotificationCenter/Images",
        @"/var/mobile/Library/NotificationCenter/Attachments",
        @"/private/var/mobile/Library/BulletinBoard/Images",
        @"/private/var/mobile/Library/Notifications/Images"
    ];
    for (NSString *directory in directories) {
        [paths addObject:[directory stringByAppendingPathComponent:leaf]];
        if (![leaf isEqualToString:expanded] && ![expanded hasPrefix:@"/"]) {
            [paths addObject:[directory stringByAppendingPathComponent:expanded]];
        }
    }

    BOOL hasExtension = leaf.pathExtension.length > 0;
    NSArray<NSString *> *extensions = hasExtension ? @[@""] : @[@"", @".png", @".jpg", @".jpeg", @"@2x.png", @"@2x.jpg"];
    for (NSString *path in [paths copy]) {
        for (NSString *extension in extensions) {
            NSString *candidate = extension.length ? [path stringByAppendingString:extension] : path;
            if ([[NSFileManager defaultManager] isReadableFileAtPath:candidate]) {
                UIImage *image = [UIImage imageWithContentsOfFile:candidate];
                if (image) return image;
            }
        }
    }

    // 某些系统版本把 imageName 当作 BulletinBoard framework bundle 内的资源名。
    NSBundle *bulletinBundle = [NSBundle bundleWithPath:@"/System/Library/PrivateFrameworks/BulletinBoard.framework"];
    UIImage *image = bulletinBundle
        ? [UIImage imageNamed:name inBundle:bulletinBundle compatibleWithTraitCollection:nil]
        : nil;
    return image ?: [UIImage imageNamed:name];
}

static UIImage *IKImageFromBundleName(NSString *name, NSBundle *bundle) {
    if (name.length == 0 || !bundle) return nil;

    NSString *leaf = name.lastPathComponent.length ? name.lastPathComponent : name;
    NSArray<NSString *> *names = @[name, leaf, [leaf stringByDeletingPathExtension]];
    for (NSString *candidate in names) {
        UIImage *image = [UIImage imageNamed:candidate inBundle:bundle compatibleWithTraitCollection:nil];
        if (image) return image;
    }
    return nil;
}

static void IKAppendIconNames(NSMutableArray<NSString *> *names, id value) {
    if ([value isKindOfClass:[NSString class]]) {
        if ([(NSString *)value length] > 0 && ![names containsObject:value]) [names addObject:value];
    } else if ([value isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)value) IKAppendIconNames(names, item);
    }
}

// BulletinBoard 的头像代理并不总能被悬浮进程读取。至少保证通知有应用图标，
// 同时保留代理头像的异步替换机会。优先读应用自己的 CFBundle 图标声明，
// 再调用系统已有的图标解析入口。
static UIImage *IKApplicationIconFromBundle(NSBundle *bundle, NSString *bundleID) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSDictionary *info = bundle.infoDictionary;
    IKAppendIconNames(names, info[@"CFBundleIconName"]);
    IKAppendIconNames(names, info[@"CFBundleIconFiles"]);
    for (NSString *key in @[@"CFBundleIcons", @"CFBundleIcons~ipad"]) {
        NSDictionary *icons = [info[key] isKindOfClass:[NSDictionary class]] ? info[key] : nil;
        NSDictionary *primary = [icons[@"CFBundlePrimaryIcon"] isKindOfClass:[NSDictionary class]]
            ? icons[@"CFBundlePrimaryIcon"] : nil;
        IKAppendIconNames(names, primary[@"CFBundleIconName"]);
        IKAppendIconNames(names, primary[@"CFBundleIconFiles"]);
    }
    for (NSString *name in names) {
        UIImage *image = IKImageFromBundleName(name, bundle);
        if (image) return image;
    }

    SEL iconSelector = NSSelectorFromString(@"_applicationIconImageForBundleIdentifier:format:scale:");
    if (bundleID.length && [UIImage respondsToSelector:iconSelector]) {
        @try {
            return ((UIImage *(*)(id, SEL, id, NSUInteger, CGFloat))objc_msgSend)(
                [UIImage class], iconSelector, bundleID, 2, [UIScreen mainScreen].scale);
        } @catch (__unused NSException *e) {}
    }
    return nil;
}

// 在一个对象的属性里找一张图：名字里带 image/avatar/thumbnail 的 NSData、UIImage，或指向本地文件的 URL/路径
static UIImage *IKFindImage(id obj) {
    if (!obj) return nil;
    if ([obj isKindOfClass:[UIImage class]]) return obj;
    for (Class c = [obj class]; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        unsigned int count = 0;
        objc_property_t *props = class_copyPropertyList(c, &count);
        UIImage *found = nil;
        for (unsigned int i = 0; i < count && !found; i++) {
            NSString *name = [NSString stringWithUTF8String:property_getName(props[i])];
            NSString *lower = name.lowercaseString;
            if ([lower containsString:@"recipient"]) continue;
            NSString *attr = [NSString stringWithUTF8String:property_getAttributes(props[i]) ?: ""];
            if (![attr hasPrefix:@"T@"]) continue; // 只看对象类型
            BOOL imageish = [lower containsString:@"image"] || [lower containsString:@"avatar"] || [lower containsString:@"thumbnail"];
            BOOL pathish = [lower containsString:@"url"] || [lower containsString:@"path"];
            if (!imageish && !pathish) continue;
            id v = IKValue(obj, name);
            if (imageish || pathish) found = IKImageFromValueEnhanced(v);
        }
        free(props);
        if (found) return found;
    }
    return nil;
}

static UIImage *IKImageFromValueEnhanced(id value) {
    if ([value isKindOfClass:[UIImage class]]) return value;
    if ([value isKindOfClass:[NSData class]]) return [UIImage imageWithData:value];
    if ([value isKindOfClass:[NSURL class]] && [(NSURL *)value isFileURL]) {
        return [UIImage imageWithContentsOfFile:[(NSURL *)value path]];
    }
    if ([value isKindOfClass:[NSURL class]] && [[[(NSURL *)value scheme] lowercaseString] isEqualToString:@"data"]) {
        NSString *absolute = [(NSURL *)value absoluteString];
        NSRange comma = [absolute rangeOfString:@","];
        if (comma.location != NSNotFound) {
            NSString *metadata = [absolute substringToIndex:comma.location];
            NSString *payload = [absolute substringFromIndex:comma.location + 1];
            NSDataBase64DecodingOptions options = [metadata.lowercaseString containsString:@";base64"]
                ? NSDataBase64DecodingIgnoreUnknownCharacters : 0;
            NSData *data = options ? [[NSData alloc] initWithBase64EncodedString:payload options:options]
                                   : [[payload stringByRemovingPercentEncoding] dataUsingEncoding:NSUTF8StringEncoding];
            return [UIImage imageWithData:data];
        }
    }
    // INImage 通常是惰性对象。某些系统版本会在 imageWithURL: 后暴露 imageData，
    // 另一些版本只暴露 imageURL，两个属性都尝试一次。
    id imageData = IKValue(value, @"imageData");
    if (imageData && imageData != value) {
        UIImage *image = IKImageFromValueEnhanced(imageData);
        if (image) return image;
    }
    id imageURL = IKValue(value, @"imageURL");
    if (imageURL && imageURL != value) {
        UIImage *image = IKImageFromValueEnhanced(imageURL);
        if (image) return image;
    }
    if ([value isKindOfClass:[NSString class]]) return IKImageFromNamedValue(value);
    return nil;
}

// BBCommunicationContext 在微信通知里给的是 intents-remote-image-proxy URL。
// 这个 URL 不是本地文件名，交给 IntentsUI 的公开回调解码。
// 本地 file/data 资源可以直接解码，避免通知内容触发任意网络请求。
static UIImage *IKImageFromRemoteURL(NSURL *url) {
    if (!url) return nil;
    NSString *scheme = [[url scheme] lowercaseString];
    if ([scheme isEqualToString:@"file"] || [scheme isEqualToString:@"data"]) {
        return IKImageFromValueEnhanced(url);
    }
    return nil;
}

// Keep a late success for another bulletin from the same sender. No image or identity is written to disk.
static NSCache *IKAvatarCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSCache new]; cache.countLimit = 64; cache.totalCostLimit = 4*1024*1024; });
    return cache;
}

static INImage *IKSenderIntentImage(id bulletin, NSString **source) {
    id context = IKPayloadField(bulletin, @"context");
    id interaction = IKPayloadField(context, @"interaction") ?: IKPayloadField(IKPayloadField(context, @"userInfo"), @"interaction");
    if (!interaction) interaction = IKPayloadField(IKPayloadField(bulletin, @"userInfo"), @"interaction");
    if (!interaction) interaction = IKPayloadField(IKPayloadField(IKPayloadField(bulletin, @"content"), @"userInfo"), @"interaction");
    id intent = [interaction isKindOfClass:INIntent.class] ? interaction : IKPayloadField(interaction, @"intent");
    if (!intent) intent = IKPayloadField(context, @"intent");
    if ([intent isKindOfClass:INIntent.class]) {
        @try {
            INImage *image = [(INIntent *)intent imageForParameterNamed:@"sender"];
            if ([image isKindOfClass:INImage.class]) {
                *source = @"intentParameter";
                return image;
            }
        } @catch (__unused NSException *exception) {}
    }
    id image = IKPayloadField(IKPayloadField(intent, @"sender"), @"image");
    if (![image isKindOfClass:INImage.class]) return nil;
    *source = @"intentPerson";
    return image;
}

static void IKFetchIntentsImage(id image, void (^reply)(UIImage *)) {
    if (![image isKindOfClass:INImage.class]) { reply(nil); return; }
    SEL fetch = @selector(fetchUIImageWithCompletion:);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Release linking can strip IntentsUI because this API is an Objective-C category.
        if (![INImage instancesRespondToSelector:fetch])
            dlopen("/System/Library/Frameworks/IntentsUI.framework/IntentsUI", RTLD_LAZY | RTLD_LOCAL);
    });
    if (![image respondsToSelector:fetch]) {
        IKNotifLog(@"头像阶段 fetchAPI=unavailable");
        reply(nil);
        return;
    }
    @try { [(INImage *)image fetchUIImageWithCompletion:reply]; }
    @catch (__unused NSException *e) { reply(nil); }
}

static NSString *IKErrorSymbol(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 128) return nil;
    static NSCharacterSet *invalid;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        invalid = [[NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-"] invertedSet];
    });
    return [value rangeOfCharacterFromSet:invalid].location == NSNotFound ? value : nil;
}

static NSString *IKPayloadSizeBand(NSUInteger n) {
    if (!n) return @"0";
    if (n <= 8) return @"1-8";
    if (n <= 32) return @"9-32";
    if (n <= 128) return @"33-128";
    if (n <= 512) return @"129-512";
    return @"513+";
}

static NSString *IKPayloadFieldShape(id value) {
    if ([value isKindOfClass:NSString.class]) return [@"str/" stringByAppendingString:IKPayloadSizeBand([value length])];
    if ([value isKindOfClass:NSData.class]) return [@"data/" stringByAppendingString:IKPayloadSizeBand([value length])];
    if ([value isKindOfClass:NSDictionary.class]) return [@"dict/" stringByAppendingString:IKPayloadSizeBand([value count])];
    if ([value isKindOfClass:NSArray.class]) return [@"array/" stringByAppendingString:IKPayloadSizeBand([value count])];
    if ([value isKindOfClass:NSNumber.class]) return @"number";
    return value == NSNull.null ? @"null" : @"object";
}

static NSArray<NSString *> *IKDiagnosticFieldNames(NSDictionary *info) {
    NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:20];
    NSComparator compare = ^NSComparisonResult(id a, id b) { return [a compare:b options:NSLiteralSearch]; };
    for (id key in info) {
        NSString *name = IKErrorSymbol(key);
        if (!name || (keys.count == 20 && compare(name, keys.lastObject) != NSOrderedAscending)) continue;
        NSUInteger index = [keys indexOfObject:name inSortedRange:NSMakeRange(0, keys.count)
                                      options:NSBinarySearchingInsertionIndex usingComparator:compare];
        if (keys.count == 20) [keys removeLastObject];
        [keys insertObject:name atIndex:index];
    }
    return keys;
}

static NSString *IKContextFieldSummary(id info) {
    if (![info isKindOfClass:NSDictionary.class]) return @"-";
    NSMutableArray<NSString *> *fields = [NSMutableArray array];
    for (NSString *key in IKDiagnosticFieldNames(info))
        [fields addObject:[NSString stringWithFormat:@"%@:%@", key, IKPayloadFieldShape(info[key])]];
    return [NSString stringWithFormat:@"[%@]", [fields componentsJoinedByString:@","]];
}

static NSString *IKImageErrorChain(NSError *error) {
    NSMutableArray<NSString *> *levels = [NSMutableArray array];
    for (NSUInteger level = 0; level < 3 && [error isKindOfClass:NSError.class]; level++) {
        NSDictionary *info = error.userInfo;
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (id key in info) {
            NSString *symbol = IKErrorSymbol(key);
            if (symbol) [keys addObject:symbol];
            if (keys.count == 16) break;
        }
        [keys sortUsingSelector:@selector(compare:)];
        [levels addObject:[NSString stringWithFormat:@"domain=%@ code=%ld keys=[%@]",
            IKErrorSymbol(error.domain) ?: @"-", (long)error.code, [keys componentsJoinedByString:@","]]];
        error = info[NSUnderlyingErrorKey];
    }
    return [levels componentsJoinedByString:@" -> "];
}

static NSArray<NSURLQueryItem *> *IKProxyQueryItems(id value) {
    if (![value isKindOfClass:NSURL.class]) return nil;
    NSURL *url = value;
    if (![url.scheme.lowercaseString isEqual:IKIntentsProxyScheme]) return nil;
    return [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].queryItems ?: @[];
}

static NSString *IKProxyIdentifierShape(NSString *identifier) {
    if (!identifier.length) return @"empty";
    if ([identifier hasPrefix:@"/"] || [identifier hasPrefix:@"~/"]) return @"path";
    NSString *scheme = [NSURLComponents componentsWithString:identifier].scheme.lowercaseString;
    if (scheme.length) return [scheme isEqual:@"file"] ? @"fileURL" : @"url";
    if (identifier.length == 36 && [[NSUUID alloc] initWithUUIDString:identifier]) return @"uuid";
    if ([identifier rangeOfString:@"\\A[0-9A-Fa-f]+\\z" options:NSRegularExpressionSearch].location != NSNotFound)
        return @"hex";
    return @"opaque";
}

static NSString *IKProxyQueryDetails(NSURL *url) {
    NSArray<NSURLQueryItem *> *items = IKProxyQueryItems(url);
    if (!items) return @"queryKeys=[]";
    NSMutableSet<NSString *> *keys = [NSMutableSet set];
    NSURLQueryItem *service = nil, *proxy = nil;
    BOOL repeatedService = NO;
    for (NSURLQueryItem *item in items) {
        NSString *key = IKErrorSymbol(item.name);
        if (key && keys.count < 12) [keys addObject:key];
        if ([key isEqualToString:IKStorageServiceQueryKey]) {
            if (service) repeatedService = YES;
            else service = item;
        } else if (!proxy && [key isEqualToString:@"proxyIdentifier"]) {
            proxy = item;
        }
    }
    // 只输出反向域名形式的服务名。代理标识只记长度和形状。
    NSString *identifier = repeatedService ? nil : IKErrorSymbol(service.value);
    if (identifier && [identifier rangeOfString:@"\\A[A-Za-z]{2,63}(?:\\.[A-Za-z][A-Za-z0-9_-]{0,62}){2,}\\z"
                                         options:NSRegularExpressionSearch].location == NSNotFound)
        identifier = nil;
    NSString *keyList = [[[keys allObjects] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","];
    return [NSString stringWithFormat:@"queryKeys=[%@] storageServiceIdentifier=%@ storageServiceIdentifier.len=%@ proxyIdentifier.len=%@ proxyIdentifier.shape=%@",
            keyList, identifier ?: @"-", service ? (id)@(service.value.length) : @"-", proxy ? (id)@(proxy.value.length) : @"-",
            proxy ? IKProxyIdentifierShape(proxy.value) : @"-"];
}

static BOOL IKImageDirectoryStatus(NSString *path, BOOL *writable) {
    NSFileManager *fm = NSFileManager.defaultManager;
    BOOL directory = NO;
    BOOL exists = path.length && [fm fileExistsAtPath:path isDirectory:&directory] && directory;
    *writable = exists && [fm isWritableFileAtPath:path];
    return exists;
}

static void IKStartIntentsImageSelfCheck(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *cache = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject.path;
            BOOL tmpWritable, cacheWritable;
            BOOL tmpExists = IKImageDirectoryStatus(NSTemporaryDirectory(), &tmpWritable);
            BOOL cacheExists = IKImageDirectoryStatus(cache, &cacheWritable);
            __block BOOL finished = NO;
            void (^finish)(NSString *) = ^(NSString *result) {
                if (finished) return;
                finished = YES;
                IKNotifLog(@"头像自检 result=%@ uid=%u tmpExists=%d tmpWritable=%d cacheExists=%d cacheWritable=%d",
                           result, getuid(), tmpExists, tmpWritable, cacheExists, cacheWritable);
            };
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ finish(@"timeout"); });
            @try {
                // 1×1 RGB PNG。仅用本进程自己的内置图像测试公开解码回调。
                NSData *png = [[NSData alloc] initWithBase64EncodedString:
                    @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNQaLgAAAI0AXFUk8N2AAAAAElFTkSuQmCC" options:0];
                IKFetchIntentsImage([INImage imageWithImageData:png], ^(UIImage *image) {
                    dispatch_async(dispatch_get_main_queue(), ^{ finish(image ? @"ok" : @"empty"); });
                });
            } @catch (__unused NSException *e) { finish(@"empty"); }
        });
    });
}

static NSString *IKIntentsImageServiceAttemptMarker(void) {
    NSString *build = IKErrorSymbol(NSBundle.mainBundle.infoDictionary[@"CFBundleVersion"]) ?: @"0";
    NSString *name = [NSString stringWithFormat:@"notification-image-service-%@.pending", build];
    return [[IKNotifLogPath stringByDeletingLastPathComponent] stringByAppendingPathComponent:name];
}

static id IKReadProxyFromIntentsImageService(id proxy, NSString *source, NSString **status, NSError **serviceError) {
    NSString *marker = nil;
    BOOL marked = NO, invoked = NO;
    @try {
        SEL retrieve = NSSelectorFromString(@"retrieveProxiedImageSynchronouslyUsingService:error:");
        NSMethodSignature *signature = [proxy methodSignatureForSelector:retrieve];
        *status = @"skipped reason=incompatibleProxyMethod";
        if (signature.numberOfArguments != 4 || signature.methodReturnType[0] != '@' ||
            strcmp([signature getArgumentTypeAtIndex:2], "@") != 0 ||
            !IKIsAvatarErrorOutArgument([signature getArgumentTypeAtIndex:3])) return nil;

        Class serviceClass = NSClassFromString(@"INImageServiceConnection");
        SEL shared = NSSelectorFromString(@"sharedConnection");
        NSMethodSignature *factory = [serviceClass methodSignatureForSelector:shared];
        *status = @"skipped reason=serviceFactoryUnavailable";
        if (factory.numberOfArguments != 2 || factory.methodReturnType[0] != '@') return nil;

        // 原子创建空目录，跨线程和进程最多允许一次显式取图。进程异常退出会留下标记。
        marker = IKIntentsImageServiceAttemptMarker();
        if (mkdir(marker.fileSystemRepresentation, 0700) != 0) {
            int code = errno;
            *status = code == EEXIST ? @"skipped reason=unfinishedServiceAttempt" :
                [NSString stringWithFormat:@"skipped reason=markerCreateFailed errno=%d", code];
            return nil;
        }
        marked = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            IKNotifLog(@"头像阶段 serviceResolve=started serviceSource=%@ defaultCode=%ld",
                       source, (long)INIntentErrorImageStorageFailed);
        });
        id service = ((id (*)(id, SEL))objc_msgSend)(serviceClass, shared);
        *status = @"skipped reason=serviceIdentifierMismatch";
        if (![IKValue(service, @"serviceIdentifier") isEqual:IKIntentsImageServiceIdentifier]) return nil;

        NSError *error = nil;
        invoked = YES;
        id image = ((id (*)(id, SEL, id, NSError *__autoreleasing *))objc_msgSend)(proxy, retrieve, service, &error);
        if (error) {
            if (serviceError) *serviceError = error;
            *status = [@"error " stringByAppendingString:IKImageErrorChain(error)];
        } else if (image && image != proxy) {
            *status = @"returnedImage";
            return image;
        } else {
            *status = (image == proxy) ? @"sameProxy" : @"empty";
        }
    } @catch (__unused NSException *exception) {
        *status = invoked ? @"exception" : @"skipped reason=serviceSetupException";
    } @finally {
        if (marked && rmdir(marker.fileSystemRepresentation) != 0) {
            int code = errno;
            *status = [*status stringByAppendingFormat:@" markerCleanupErrno=%d", code];
        }
    }
    return nil;
}

static id IKReadProxyFromAdvertisedService(id proxy, NSArray<NSURLQueryItem *> *items, NSString **status, NSError **serviceError) {
    if (serviceError) *serviceError = nil;
    NSString *identifier = nil, *source = nil;
    for (NSURLQueryItem *item in items) {
        if (![item.name isEqualToString:IKStorageServiceQueryKey]) continue;
        if (source) {
            *status = @"skipped reason=ambiguousServiceIdentifier serviceSource=url";
            return nil;
        }
        source = @"url";
        identifier = item.value;
    }
    if (!source) {
        for (NSString *key in @[@"_storageServiceIdentifier", IKStorageServiceQueryKey]) {
            id value = IKValue(proxy, key);
            if ([value isKindOfClass:NSString.class] && [value length]) {
                identifier = value;
                source = key;
                break;
            }
        }
    }
    if (!identifier.length) {
        *status = [NSString stringWithFormat:@"skipped reason=missingServiceIdentifier serviceSource=%@", source ?: @"-"];
        return nil;
    }
    if (![identifier isEqualToString:IKIntentsImageServiceIdentifier]) {
        *status = [NSString stringWithFormat:@"skipped reason=unsupportedServiceIdentifier serviceSource=%@", source];
        return nil;
    }
    id image = IKReadProxyFromIntentsImageService(proxy, source, status, serviceError);
    *status = [*status stringByAppendingFormat:@" serviceSource=%@", source];
    return image;
}

static void IKResolveNotificationImage(id suppliedImage, NSURL *url, NSArray *senderKey, NSUInteger trace, void (^reply)(UIImage *, NSString *)) {
    UIImage *local = suppliedImage ? nil : IKImageFromRemoteURL(url);
    if (local) { IKAvatarResult(trace, @"local", @"ok", nil, trace); reply(local, @"local"); return; }
    if (!suppliedImage && ![url.scheme.lowercaseString isEqual:IKIntentsProxyScheme]) {
        IKAvatarResult(trace, @"input", @"unsupported", nil, trace);
        return;
    }
    id proxy = suppliedImage;
    @try {
        if (!proxy) proxy = [INImage imageWithURL:url];
    } @catch (__unused NSException *e) {}
    if (!proxy) {
        IKAvatarResult(trace, @"input", @"unavailable", nil, trace);
        IKNotifLog(@"头像阶段 create=unavailable trace=%lu", (unsigned long)trace);
        return;
    }
    IKLogINImageMethodsOnce(proxy);
    __block BOOL delivered = NO;
    __block BOOL timedOut = NO;
    __block BOOL publicDone = NO, proxyDone = NO;
    __block NSUInteger sourceTrace = trace;
    void (^finish)(UIImage *, NSString *) = ^(UIImage *image, NSString *stage) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (delivered) return;
            IKAvatarResult(trace, stage, image ? @"ok" : @"empty", nil, [stage isEqual:@"publicFetch"] ? trace : sourceTrace);
            if ([stage isEqual:@"publicFetch"]) publicDone = YES;
            else proxyDone = YES;
            if (image) {
                delivered = YES;
                reply(image, timedOut ? [stage stringByAppendingString:@".late"] : stage);
            } else IKNotifLog(@"头像阶段 %@=empty trace=%lu", stage, (unsigned long)trace);
        });
    };
    IKFetchIntentsImage(proxy, ^(UIImage *image) { finish(image, @"publicFetch"); });
    // Give the public path first chance. The proxy itself stays alive until both paths return.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC*150), dispatch_get_main_queue(), ^{
        if (delivered) return;
        SEL resolve = NSSelectorFromString(@"_proxiedImageWithError:");
        if (!IKCanResolveProxy(proxy, resolve)) {
            proxyDone = YES;
            IKAvatarResult(trace, @"default", @"unavailable", nil, trace);
            IKNotifLog(@"头像阶段 resolve=unavailable trace=%lu", (unsigned long)trace);
            return;
        }
        // The main queue owns the two real outstanding service calls. A UI timeout cannot release one.
        typedef void (^ResultHandler)(id, UIImage *, NSError *, BOOL, BOOL, NSUInteger);
        static NSMutableDictionary<id<NSCopying>,NSDictionary *> *pending;
        if (!pending) pending = [NSMutableDictionary dictionary];
        id<NSCopying> key = senderKey && url ? (id)@[senderKey,url] : (id)NSUUID.UUID;
        ResultHandler replyToLatest = ^(id result, UIImage *concrete, NSError *error, BOOL sameProxy, BOOL usedService, NSUInteger lookupTrace) {
            if (lookupTrace != trace) {
                IKAvatarResult(trace, @"default", @"shared", nil, lookupTrace);
                IKNotifLog(@"头像阶段 resolve=shared trace=%lu sourceTrace=%lu", (unsigned long)trace, (unsigned long)lookupTrace);
            }
            if (delivered) return;
            if (error || !result || sameProxy) {
                proxyDone = YES;
                if (!error) IKNotifLog(@"头像阶段 resolve=%@ trace=%lu", sameProxy ? @"sameProxy" : @"empty", (unsigned long)lookupTrace);
            } else if (concrete) {
                finish(concrete, usedService ? @"serviceData" : @"resolvedData");
            } else {
                IKFetchIntentsImage(result, ^(UIImage *decoded) { finish(decoded, usedService ? @"serviceFetch" : @"resolvedFetch"); });
            }
        };
        NSNumber *original = pending[key][@"source"] ?: @(trace);
        sourceTrace = original.unsignedIntegerValue;
        IKAvatarAdmission admission = IKAwaitAvatar(pending, key, @{@"source":original, @"reply":[replyToLatest copy]});
        if (admission == IKAvatarJoined) {
            IKAvatarResult(trace, @"default", @"joined", nil, sourceTrace);
            IKNotifLog(@"头像阶段 resolve=joined trace=%lu", (unsigned long)trace);
            return;
        }
        if (admission == IKAvatarBusy) {
            proxyDone = YES;
            IKAvatarResult(trace, @"default", @"busy", nil, trace);
            IKNotifLog(@"头像阶段 resolve=busy publicOnly=1 trace=%lu", (unsigned long)trace);
            return;
        }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0), ^{
            NSError *error = nil;
            id result = IKReadProxyImage(proxy, resolve, &error);
            NSString *outcome = error ? @"error" : (!result ? @"empty" : (result == proxy ? @"sameProxy" : @"returnedImage"));
            IKAvatarResult(trace, @"default", outcome, error, trace);
            NSString *serviceStatus = nil;
            NSError *serviceError = nil;
            BOOL usedService = NO;
            if ([error.domain isEqual:INIntentErrorDomain] && error.code == INIntentErrorImageStorageFailed) {
                serviceStatus = @"skipped reason=defaultReturnedObject";
                if (!result || result == proxy) {
                    // A separately delivered INImage uses its own URL. The bulletin's URL
                    // may belong to another image.
                    NSArray<NSURLQueryItem *> *items = IKProxyQueryItems(suppliedImage ? IKValue(proxy, @"_URLRepresentation") : url);
                    if (!items && suppliedImage) items = IKProxyQueryItems(IKValue(proxy, @"imageURL"));
                    id serviceImage = IKReadProxyFromAdvertisedService(proxy, items, &serviceStatus, &serviceError);
                    if (serviceImage) {
                        result = serviceImage;
                        error = nil;
                        usedService = YES;
                    }
                }
            }
            if (serviceStatus) {
                // The first word is the internal outcome; the rest can include NSError key names.
                NSString *status = [serviceStatus componentsSeparatedByString:@" "].firstObject;
                IKAvatarResult(trace, @"service", status, serviceError, trace);
            }
            UIImage *concrete = nil;
            if (result && result != proxy) {
                concrete = IKImageFromValueEnhanced(result);
                if (!concrete) {
                    // INImage's byte accessor is present in the device's method listing.
                    id data = IKValue(result, @"_imageData");
                    if ([data isKindOfClass:NSData.class] && [data length] <= 4*1024*1024)
                        concrete = [UIImage imageWithData:data];
                }
            }
            BOOL sameProxy = result == proxy;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (error) IKNotifLog(@"头像阶段 resolve=error %@ trace=%lu", IKImageErrorChain(error), (unsigned long)trace);
                if (serviceStatus) IKNotifLog(@"头像阶段 serviceResolve=%@ defaultCode=%ld trace=%lu", serviceStatus,
                                              (long)INIntentErrorImageStorageFailed, (unsigned long)trace);
                ResultHandler handler = pending[key][@"reply"];
                if (handler != replyToLatest) proxyDone = YES;
                [pending removeObjectForKey:key];
                if (handler) handler(result,concrete,error,sameProxy,usedService,trace);
            });
        });
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!delivered && (!publicDone || !proxyDone)) {
            timedOut = YES;
            IKAvatarResult(trace, @"wait", @"timeout", nil, sourceTrace);
            IKNotifLog(@"头像阶段 timeout=5s waitingPublic=%d waitingProxy=%d trace=%lu", !publicDone, !proxyDone, (unsigned long)trace);
        }
    });
}

// Use image bytes and file URLs already attached to the notification. ImageIO checks the
// actual format and decodes a small thumbnail; notification text, web URLs and file names are not fetched here.
static UIImage *IKDeliveredAttachmentImage(id attachment) {
    if ([attachment isKindOfClass:UIImage.class]) return attachment;
    NSURL *url = nil;
    if ([attachment isKindOfClass:UNNotificationAttachment.class]) url = [(UNNotificationAttachment *)attachment URL];
    else if ([attachment isKindOfClass:NSURL.class]) url = attachment;
    const unsigned long long byteLimit = 16 * 1024 * 1024;
    CGImageSourceRef source = NULL;
    if ([attachment isKindOfClass:NSData.class] && [attachment length] <= byteLimit) {
        source = CGImageSourceCreateWithData((__bridge CFDataRef)attachment, NULL);
    } else if (url.isFileURL) {
        NSNumber *regular = nil, *size = nil;
        // The notification attachment supplies the file URL and, where present, its scope.
        BOOL scoped = [url startAccessingSecurityScopedResource];
        @try {
            if ([url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] && regular.boolValue &&
                [url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] && size.unsignedLongLongValue <= byteLimit) {
                // Read while the attachment's scope is open. The image decoder then owns its input.
                NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:nil];
                NSData *bytes = [file readDataUpToLength:(NSUInteger)byteLimit + 1 error:nil];
                [file closeAndReturnError:nil];
                if (bytes.length && bytes.length <= byteLimit)
                    source = CGImageSourceCreateWithData((__bridge CFDataRef)bytes, NULL);
            }
        } @finally {
            if (scoped) [url stopAccessingSecurityScopedResource];
        }
    }
    if (!source) return nil;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    double width = [properties[(__bridge id)kCGImagePropertyPixelWidth] doubleValue];
    double height = [properties[(__bridge id)kCGImagePropertyPixelHeight] doubleValue];
    UIImage *image = nil;
    if (width > 0 && height > 0 && width * height <= 50e6) {
        NSDictionary *options = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
            (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES,
            (__bridge id)kCGImageSourceShouldCacheImmediately:@YES, (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@160};
        CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
        if (thumbnail) {
            image = [UIImage imageWithCGImage:thumbnail];
            CGImageRelease(thumbnail);
        }
    }
    CFRelease(source);
    return image;
}

static NSArray *IKNotificationAttachmentGroups(id content, id primary, id additional) {
    NSMutableArray *groups = [NSMutableArray arrayWithCapacity:3];
    for (id group in @[primary ?: NSNull.null, IKPayloadField(content, @"attachments") ?: NSNull.null, additional ?: NSNull.null]) {
        if (group == NSNull.null || ([group isKindOfClass:NSArray.class] && ![group count])) continue;
        [groups addObject:group];
    }
    return groups;
}

static UIImage *IKNotificationAttachmentImage(NSArray *groups) {
    for (id group in groups) {
        NSArray *items = [group isKindOfClass:NSArray.class] ? group : @[group];
        for (NSUInteger i = 0; i < MIN(items.count, 8); i++) {
            id item = items[i];
            UIImage *image = IKDeliveredAttachmentImage(item);
            if (image) return image;
            for (NSString *key in @[@"image", @"imageData", @"thumbnail", @"data", @"URL"]) {
                image = IKDeliveredAttachmentImage(IKPayloadField(item, key));
                if (image) return image;
            }
        }
    }
    return nil;
}

// APNs userInfo can carry image bytes as JSON strings. Only the sender's
// explicit data fields accept bare Base64. Never interpret a string as a path.
static NSData *IKInlinePortraitBytes(NSString *value, NSString *key) {
    if (!value.length || value.length > 256 * 1024) return nil;
    if ([value hasPrefix:@"data:image/"]) {
        NSRange header = [value rangeOfString:@";base64," options:0 range:NSMakeRange(0, MIN(60, value.length))];
        if (header.location == NSNotFound) return nil;
        value = [value substringFromIndex:NSMaxRange(header)];
    } else if (![key hasSuffix:@"Data"]) {
        return nil;
    }
    return [[NSData alloc] initWithBase64EncodedString:value options:0];
}

// Only decode pixels explicitly attributed to the sender. A payload can also contain
// recipient photos, the app badge and message thumbnails.
static UIImage *IKInlineSenderPortrait(id payload, INImage **original, NSString **fieldShape) {
    if (!payload) return nil;
    id sender = IKPayloadField(payload, @"sender");
    for (NSString *key in @[@"image", @"imageData", @"avatar", @"avatarData", @"senderImage", @"senderImageData", @"senderAvatar"]) {
        BOOL topLevel = [key hasPrefix:@"sender"];
        id value = IKPayloadField(topLevel ? payload : sender, key);
        BOOL encoded = [value isKindOfClass:NSString.class];
        if (encoded) {
            if (fieldShape && !*fieldShape) *fieldShape = @"text";
            value = IKInlinePortraitBytes(value, key);
        }
        if ([value isKindOfClass:INImage.class] && !*original) {
            *original = value;
            if (fieldShape) *fieldShape = @"intentImage";
        }
        if ([value isKindOfClass:UIImage.class] || [value isKindOfClass:NSData.class]) {
            if (fieldShape) *fieldShape = encoded ? @"encodedData" : @"imageData";
            UIImage *image = IKDeliveredAttachmentImage(value);
            if (image) return image;
        }
    }
    return nil;
}

static UIImage *IKEnvelopePortrait(NSString *app, id info, INImage **original, NSString **fieldShape) {
    UIImage *image = nil;
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    if ([app isEqual:@"com.ss.iphone.ugc.aweme"]) {
        id avatar = info[@"apns_avatar_arg"];
        if (![avatar isKindOfClass:NSDictionary.class]) return nil;
        image = IKInlineSenderPortrait(@{@"sender":avatar}, original, fieldShape);
        if (image) return image;
        // Accept a data URI inside the dedicated portrait envelope. Ordinary
        // links and identifiers are metadata, even when they look like paths.
        id uri = avatar[@"url"];
        if ([uri isKindOfClass:NSString.class] && [uri hasPrefix:@"data:image/"]) {
            image = IKDeliveredAttachmentImage(IKInlinePortraitBytes(uri, @"avatar"));
            if (image && fieldShape) *fieldShape = @"encodedData";
        }
        return image;
    }
    if ([app isEqual:@"com.tencent.xin"]) {
        for (NSString *key in @[@"cgcontent", @"cbd"]) {
            id envelope = info[key];
            if (![envelope isKindOfClass:NSDictionary.class]) continue;
            image = IKInlineSenderPortrait(envelope, original, fieldShape);
            if (image) return image;
        }
    }
    return nil;
}

static UIImage *IKDeliveredSenderPortrait(id bulletin, INImage **original, NSString **fieldShape) {
    id context = IKPayloadField(bulletin, @"context");
    id info = IKPayloadField(context, @"userInfo");
    id contentInfo = IKPayloadField(IKPayloadField(bulletin, @"content"), @"userInfo");
    id bulletinInfo = IKPayloadField(bulletin, @"userInfo");
    UIImage *image = IKInlineSenderPortrait(IKPayloadField(bulletin, @"communicationContext"), original, fieldShape)
        ?: IKInlineSenderPortrait(info, original, fieldShape)
        ?: IKInlineSenderPortrait(contentInfo, original, fieldShape)
        ?: IKInlineSenderPortrait(bulletinInfo, original, fieldShape)
        ?: IKInlineSenderPortrait(context, original, fieldShape);
    if (image) return image;
    NSString *app = IKString(bulletin, @"sectionID").lowercaseString;
    return IKEnvelopePortrait(app, info, original, fieldShape)
        ?: IKEnvelopePortrait(app, contentInfo, original, fieldShape)
        ?: IKEnvelopePortrait(app, bulletinInfo, original, fieldShape);
}

// Parse the origin locally. Never write the input, credentials, port, path,
// query or fragment, including when a notification contains a malformed URL.
static NSURLComponents *IKPayloadLink(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length] || [value length] > 16384) return nil;
    return [NSURLComponents componentsWithString:value];
}

static NSString *IKPayloadDNSHost(NSURLComponents *parts) {
    NSString *host = parts.percentEncodedHost.lowercaseString;
    if ([host hasSuffix:@"."]) host = [host substringToIndex:host.length - 1];
    // Only DNS names enter the log. Reject percent escapes, IP literals and
    // single-label authorities, which can be opaque identifiers in app links.
    NSString *domain = @"\\A(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+(?:[a-z]{2,63}|xn--[a-z0-9-]{1,59})\\z";
    if (!host.length || host.length > 253 || [host rangeOfString:domain options:NSRegularExpressionSearch].location == NSNotFound)
        return nil;
    return host;
}

// Only the two fields seen on the device have sender-image semantics here.
static NSURL *IKPortraitLinkInInfo(id info, BOOL wechat) {
    if (![info isKindOfClass:NSDictionary.class]) return nil;
    id value = wechat ? IKPayloadField(info, @"url") :
        IKPayloadField(IKPayloadField(info, @"apns_avatar_arg"), @"avatar_url");
    NSURLComponents *parts = IKPayloadLink(value);
    NSString *host = IKPayloadDNSHost(parts);
    if (!host || ![parts.scheme.lowercaseString isEqual:@"https"] || parts.user != nil || parts.password != nil ||
        (parts.port && ![parts.port isEqual:@443]) || ![host isEqual:parts.host.lowercaseString]) return nil;
    if (wechat && ![host isEqual:@"wx.qlogo.cn"] && ![host isEqual:@"wework.qpic.cn"]) return nil;
    for (NSString *suffix in @[@".local", @".localhost", @".internal", @".home.arpa", @".lan", @".localdomain", @".onion"])
        if ([host hasSuffix:suffix]) return nil;
    parts.fragment = nil;
    return parts.URL;
}

static NSURL *IKPortraitLink(id bulletin, NSString *bundle) {
    BOOL wechat = [bundle.lowercaseString isEqual:@"com.tencent.xin"];
    if (!wechat && ![bundle.lowercaseString isEqual:@"com.ss.iphone.ugc.aweme"]) return nil;
    // Different feeds can wrap the same app payload in different bulletin fields.
    return IKPortraitLinkInInfo(IKPayloadField(IKPayloadField(bulletin, @"context"), @"userInfo"), wechat)
        ?: IKPortraitLinkInInfo(IKPayloadField(IKPayloadField(bulletin, @"content"), @"userInfo"), wechat)
        ?: IKPortraitLinkInInfo(IKPayloadField(bulletin, @"userInfo"), wechat);
}

static BOOL IKPortraitLinkEnabled(NSURL *url, NSString *app) {
    if (!url) return NO;
    IKPrefs *prefs = IKPrefs.shared;
    if ([app isEqual:@"com.tencent.xin"]) {
        if (!prefs.wechatAutoAvatar) return NO;
        if ([url.host.lowercaseString isEqual:@"wework.qpic.cn"]) return prefs.wechatWorkLinkedAvatar;
        return [url.host.lowercaseString isEqual:@"wx.qlogo.cn"] && prefs.wechatLinkedAvatar;
    }
    return [app.lowercaseString isEqual:@"com.ss.iphone.ugc.aweme"] && [url.host.lowercaseString isEqual:prefs.douyinAvatarHost];
}

static NSString *IKPayloadOrigin(NSString *value) {
    NSURLComponents *parts = IKPayloadLink(value);
    NSString *scheme = parts.scheme.lowercaseString;
    if (scheme.length > 32) scheme = nil;
    NSString *host = IKPayloadDNSHost(parts);
    return [NSString stringWithFormat:@"scheme=%@,host=%@", scheme ?: @"-", host ?: @"-"];
}

static NSString *IKPortraitMemberKind(id value) {
    if ([value isKindOfClass:NSDictionary.class]) return @"dict";
    if ([value isKindOfClass:UIImage.class]) return @"inlineImage";
    if ([value isKindOfClass:NSData.class] && [value length]) {
        // Check just the header, with no pixel decoding.
        NSData *header = [value subdataWithRange:NSMakeRange(0, MIN([value length], 128))];
        CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)header, NULL);
        BOOL image = src && CGImageSourceGetType(src) != NULL;
        if (src) CFRelease(src);
        if (image) return @"inlineImage";
    }
    if ([value isKindOfClass:NSString.class]) {
        if ([value rangeOfString:@"data:image/" options:NSAnchoredSearch | NSCaseInsensitiveSearch].location == 0)
            return @"inlineImage";
        NSURLComponents *parts = IKPayloadLink(value);
        if ([parts.scheme.lowercaseString isEqual:@"https"] && parts.host.length) return @"https";
    }
    return @"other";
}

static NSString *IKPortraitFieldShape(id value) {
    NSString *shape = IKPayloadFieldShape(value);
    if (![value isKindOfClass:NSArray.class]) {
        NSString *kind = IKPortraitMemberKind(value);
        if ([kind isEqual:@"https"] || [kind isEqual:@"inlineImage"])
            return [NSString stringWithFormat:@"%@(%@)", shape, kind];
        return shape;
    }
    NSMutableArray *members = [NSMutableArray array];
    for (NSUInteger i = 0; i < MIN([value count], 3); i++)
        [members addObject:IKPortraitMemberKind(value[i])];
    return [NSString stringWithFormat:@"%@(%@)", shape, [members componentsJoinedByString:@","]];
}

static NSString *IKPortraitEnvelopeSummary(NSArray<NSString *> *envelopes, NSDictionary *info) {
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *key in envelopes) {
        NSDictionary *item = info[key];
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSMutableArray *fields = [NSMutableArray array];
        for (NSString *field in IKDiagnosticFieldNames(item)) {
            NSString *shape = IKPortraitFieldShape(item[field]);
            if ([key isEqual:@"apns_avatar_arg"] && [field isEqual:@"avatar_url"])
                shape = [shape stringByAppendingFormat:@"(%@)", IKPayloadOrigin(item[field])];
            [fields addObject:[NSString stringWithFormat:@"%@:%@", field, shape]];
        }
        [result addObject:[NSString stringWithFormat:@"%@=[%@]", key, [fields componentsJoinedByString:@","]]];
    }
    // These two keys were present in the actual payloads. Inspect both even
    // when they sort beyond the top-level diagnostic's 20-key limit.
    NSMutableOrderedSet *linkKeys = [NSMutableOrderedSet orderedSetWithObjects:@"url", @"o_url", nil];
    for (NSString *key in IKDiagnosticFieldNames(info)) {
        if ([key.lowercaseString hasSuffix:@"_url"] || [key hasSuffix:@"URL"] || [key hasSuffix:@"Url"])
            [linkKeys addObject:key];
    }
    for (NSString *key in linkKeys) {
        if ([info[key] isKindOfClass:NSString.class])
            [result addObject:[NSString stringWithFormat:@"%@(%@)", key, IKPayloadOrigin(info[key])]];
    }
    return [result componentsJoinedByString:@" "];
}

static void IKLogPortraitPayload(id bulletin, NSString *app) {
    NSArray *envelopes;
    if ([app isEqual:@"com.tencent.xin"]) envelopes = @[@"cgcontent", @"cbd"];
    else if ([app.lowercaseString isEqual:@"com.ss.iphone.ugc.aweme"]) envelopes = @[@"apns_avatar_arg"];
    else return;
    for (NSString *location in @[@"context", @"content", @"bulletin"]) {
        id container = [location isEqual:@"bulletin"] ? bulletin : IKPayloadField(bulletin, location);
        NSDictionary *info = IKPayloadField(container, @"userInfo");
        if (![info isKindOfClass:NSDictionary.class]) continue;
        NSString *summary = IKPortraitEnvelopeSummary(envelopes, info);
        if (summary.length) IKNotifLog(@"头像载荷 app=%@ location=%@ %@", app, location, summary);
    }
}

static NSURL *IKRemoteImageURLFromValue(id value, NSInteger depth) {
    if (!value || depth > 3) return nil;
    if ([value isKindOfClass:[NSURL class]]) {
        NSString *scheme = [[(NSURL *)value scheme] lowercaseString];
        if ([scheme isEqualToString:IKIntentsProxyScheme] || [scheme isEqualToString:@"file"]
            || [scheme isEqualToString:@"data"]) return value;
        return nil;
    }
    if ([value isKindOfClass:[NSString class]]) {
        if ([(NSString *)value hasPrefix:@"/"]) {
            return IKRemoteImageURLFromValue([NSURL fileURLWithPath:(NSString *)value], depth + 1);
        }
        NSURL *url = [NSURL URLWithString:(NSString *)value];
        return IKRemoteImageURLFromValue(url, depth + 1);
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        for (NSString *key in @[@"URL", @"url", @"contentURL", @"imageURL", @"thumbnailURL", @"fileURL", @"uri", @"data", @"path"]) {
            NSURL *url = IKRemoteImageURLFromValue(((NSDictionary *)value)[key], depth + 1);
            if (url) return url;
        }
        return nil;
    }
    for (NSString *key in @[@"URL", @"contentURL", @"imageURL", @"thumbnailURL", @"fileURL", @"thumbnailGeneratorUserInfo"]) {
        NSURL *url = IKRemoteImageURLFromValue(IKValue(value, key), depth + 1);
        if (url) return url;
    }
    return nil;
}

// 兼容聊天通知把头像放在 communicationContext、userInfo 或附件字典中的情况。
static UIImage *IKFindImageEnhanced(id obj, NSInteger depth) {
    if (!obj || depth > 3) return nil;
    UIImage *direct = IKImageFromValueEnhanced(obj);
    if (direct) return direct;

    if ([obj isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)obj) {
            UIImage *found = IKFindImageEnhanced(item, depth + 1);
            if (found) return found;
        }
        return nil;
    }

    if ([obj isKindOfClass:[NSDictionary class]]) {
        for (id key in (NSDictionary *)obj) {
            NSString *name = [key isKindOfClass:[NSString class]] ? [key lowercaseString] : @"";
            if ([name containsString:@"recipient"]) continue;
            BOOL relevant = [name containsString:@"image"] || [name containsString:@"avatar"]
                || [name containsString:@"photo"] || [name containsString:@"thumbnail"]
                || [name containsString:@"attachment"]
                || [name containsString:@"sender"] || [name containsString:@"contact"]
                || [name containsString:@"user"];
            if (!relevant) continue;
            UIImage *found = IKFindImageEnhanced(((NSDictionary *)obj)[key], depth + 1);
            if (found) return found;
        }
        return nil;
    }

    NSArray<NSString *> *knownKeys = @[
        @"image", @"imageData", @"avatar", @"avatarImage", @"senderImage",
        @"contactImage", @"contactAvatar", @"photo", @"photoImage",
        @"thumbnail", @"userInfo", @"userInfoDictionary",
        @"context", @"communicationContext", @"sender", @"contact", @"imageName",
        @"fileURL", @"filePath", @"contentURL", @"data", @"content",
        @"modalAlertContent", @"starkBannerContent", @"accessoryImage",
        @"accessoryIconMask", @"primaryAttachment",
        @"additionalAttachments", @"attachments"
    ];
    for (NSString *key in knownKeys) {
        UIImage *found = IKFindImageEnhanced(IKValue(obj, key), depth + 1);
        if (found) return found;
    }
    return IKFindImage(obj);
}

typedef BOOL (^IKApplyPortrait)(UIImage *image);

@interface IKNotificationSource ()
@property (nonatomic, strong) NSMutableSet<NSString *> *dumpedSections; // 每个应用只记一次结构
@property (nonatomic, strong) id observer;
@property (nonatomic, strong) NSMutableOrderedSet<NSArray<NSString *> *> *seen; // 应用、通知 ID
@property (nonatomic, copy) NSString *presentedSection, *presentedBulletinID;
@property (nonatomic) NSUInteger presentedToken;
// 横屏时几条横幅可以同时在飞或排队：除了最近一条（上面三项），之前展示、现在还在显示的也各记一份
// @{section, bulletinID, token, update}，补送的图片按应用和通知 ID 找回它自己那一条。
// 留不留只看那条横幅还在不在（飞完、被丢、被清空时控制器会发通知）；不按条数淘汰还有效的
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *earlierPresentations;
@property (nonatomic) double nextUnrelatedRevisionLog;
// Accessed on the bulletin presentation queue (main).
@property (nonatomic, strong) NSMutableDictionary<NSArray *, NSMutableArray<IKApplyPortrait> *> *pendingPortraits;
@property (nonatomic, copy) void (^updateDeliveredImage)(id senderImage, INImage *intentImage, NSArray *attachmentGroups, NSURL *candidate);
@end

@implementation IKNotificationSource

- (IKLocalAvatar *)avatarStore { return IKLocalAvatar.shared; }

- (IKNetTransport)portraitTransport { return IKAvatarLinkTransport(); }

// Keys include the source namespace, app and full URL (including its query).
// Link results stay separate from unobstructed system portraits in the same bounded RAM cache.
- (BOOL)loadPortraitAtURL:(NSURL *)url app:(NSString *)app apply:(IKApplyPortrait)apply {
    if (!IKPortraitLinkEnabled(url, app)) return NO;
    NSArray *key = @[@"payloadLink", app.lowercaseString, url.absoluteString];
    NSArray *cached = [IKAvatarCache() objectForKey:key];
    if (cached && NSProcessInfo.processInfo.systemUptime < [cached[1] doubleValue]) {
        if (apply(cached[0])) IKNotifLog(@"头像阶段 source=payloadLink cache=memory display=applied");
        return YES;
    }
    NSMutableArray *waiters = self.pendingPortraits[key];
    if (waiters) {
        [waiters addObject:[apply copy]];
        return YES;
    }
    if (self.pendingPortraits.count >= 4) {
        IKNotifLog(@"头像阶段 source=payloadLink display=skipped reason=concurrencyLimit");
        return NO;
    }
    self.pendingPortraits[key] = [NSMutableArray arrayWithObject:[apply copy]];
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:IKNetLyricsTimeout];
    request.HTTPShouldHandleCookies = NO;
    [request setValue:@"image/*" forHTTPHeaderField:@"Accept"];
    [self portraitTransport](request, ^(NSData *bytes, NSInteger status, NSError *error) {
        UIImage *image = !error && status == 200 && bytes.length && bytes.length <= IKNetLyricsMaxBytes
            ? IKDeliveredAttachmentImage(bytes) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSArray *callbacks = self.pendingPortraits[key];
            [self.pendingPortraits removeObjectForKey:key];
            if (!IKPortraitLinkEnabled(url, app)) return;
            BOOL applied = NO;
            if (image) {
                for (IKApplyPortrait callback in callbacks) {
                    if (callback(image)) applied = YES;
                }
                NSUInteger cost = CGImageGetBytesPerRow(image.CGImage) * CGImageGetHeight(image.CGImage);
                [IKAvatarCache() setObject:@[image, @(NSProcessInfo.processInfo.systemUptime + 300)]
                                    forKey:key cost:cost];
            }
            IKNotifLog(@"头像阶段 source=payloadLink http=%ld display=%@", (long)status,
                       applied ? @"applied" : (image ? @"superseded" : @"unavailable"));
        });
    });
    return YES;
}

- (NSURL *)linkedCandidate:(id)bulletin app:(NSString *)app {
    NSURL *url = IKPortraitLink(bulletin, app);
    if (url && [app.lowercaseString isEqual:@"com.ss.iphone.ugc.aweme"])
        [self.avatarStore recordDouyinHost:url.host.lowercaseString];
    return url;
}

+ (instancetype)shared {
    static IKNotificationSource *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IKNotificationSource new]; });
    return s;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _pendingPortraits = [NSMutableDictionary dictionary];
        _seen = [NSMutableOrderedSet orderedSet];
        _dumpedSections = [NSMutableSet set];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(presentationDidEnd:)
                                                   name:IKNotificationPresentationDidEndNotification object:nil];
    }
    return self;
}

// 一条横屏横幅不再显示了：解除它的补图关联（闭包里带着这条通知的取图状态，不必留到下一条通知来）
- (void)presentationDidEnd:(NSNotification *)note {
    dispatch_block_t release = ^{
        NSUInteger token = [note.userInfo[@"token"] unsignedIntegerValue];
        [self pruneEarlierPresentations];
        if (token && token == self.presentedToken && ![IKController.shared isCurrentNotificationToken:token])
            self.updateDeliveredImage = nil;
    };
    if (NSThread.isMainThread) release();
    else dispatch_async(dispatch_get_main_queue(), release);
}

- (void)start {
    IKStartIntentsImageSelfCheck();
    if (self.observer) return;
    if ([NSFileManager.defaultManager fileExistsAtPath:IKIntentsImageServiceAttemptMarker()]) {
        IKNotifLog(@"头像阶段 serviceResolve=skipped reason=unfinishedServiceAttempt when=start %@", IKNotificationVersion());
    }

    dlopen("/System/Library/PrivateFrameworks/BulletinBoard.framework/BulletinBoard", RTLD_NOW);
    Class cls = NSClassFromString(@"BBObserver");
    if (!cls) {
        IKNotifLog(@"启动失败：找不到 BBObserver 类");
        return;
    }

    @try {
        id obs = nil;
        SEL initQ = NSSelectorFromString(@"initWithQueue:");
        if ([cls instancesRespondToSelector:initQ]) {
            obs = ((id (*)(id, SEL, id))objc_msgSend)([cls alloc], initQ, dispatch_get_main_queue());
        } else {
            obs = [[cls alloc] init];
        }
        if (!obs) {
            IKNotifLog(@"启动失败：BBObserver 创建失败");
            return;
        }

        SEL setDelegate = NSSelectorFromString(@"setDelegate:");
        if ([obs respondsToSelector:setDelegate]) {
            ((void (*)(id, SEL, id))objc_msgSend)(obs, setDelegate, self);
        }
        // 订阅全部 feed，再按通知 ID 去重
        SEL setFeed = NSSelectorFromString(@"setObserverFeed:");
        if ([obs respondsToSelector:setFeed]) {
            ((void (*)(id, SEL, unsigned long long))objc_msgSend)(obs, setFeed, 0xFFFFULL);
        }
        self.observer = obs;
        IKNotifLog(@"已启动：observer=%@ uid=%u setDelegate=%d setObserverFeed=%d %@", NSStringFromClass([obs class]),
                   getuid(), [obs respondsToSelector:setDelegate], [obs respondsToSelector:setFeed], IKNotificationVersion());
    } @catch (NSException *e) {
        IKNotifLog(@"启动异常：%@", e);
    }
}

#pragma mark BBObserverDelegate（按运行时方法名响应，不依赖头文件）

- (void)observer:(id)observer addBulletin:(id)bulletin forFeed:(unsigned long long)feed
    playLightsAndSirens:(BOOL)playLightsAndSirens withReply:(void (^)(BOOL))reply {
    [self handleBulletin:bulletin feed:feed fresh:playLightsAndSirens];
    // 回复 NO：声音和横幅仍由系统自己处理
    if (reply) reply(NO);
}

- (void)observer:(id)observer addBulletin:(id)bulletin forFeed:(unsigned long long)feed {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self handleBulletinRevision:bulletin callback:@"addForFeed" feed:@(feed)];
    });
}

- (void)observer:(id)observer modifyBulletin:(id)bulletin {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self handleBulletinRevision:bulletin callback:@"modify" feed:nil];
    });
}

- (void)observer:(id)observer modifyBulletin:(id)bulletin forFeed:(unsigned long long)feed {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self handleBulletinRevision:bulletin callback:@"modifyForFeed" feed:@(feed)];
    });
}

- (void)pruneEarlierPresentations {
    NSIndexSet *gone = [self.earlierPresentations indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, NSUInteger index, BOOL *stop) {
        return ![IKController.shared isCurrentNotificationToken:[entry[@"token"] unsignedIntegerValue]];
    }];
    if (gone.count) [self.earlierPresentations removeObjectsAtIndexes:gone];
}

// 新的一条要占用“最近一条”的位置了：上一条如果还在显示（横屏时还在飞），挪到 earlierPresentations 里
- (void)keepPresentedAsEarlier {
    [self pruneEarlierPresentations];
    if (!self.presentedSection.length || !self.presentedBulletinID.length) return;
    if (![IKController.shared isCurrentNotificationToken:self.presentedToken]) return;
    if (!self.earlierPresentations) self.earlierPresentations = [NSMutableArray array];
    [self.earlierPresentations addObject:@{@"section":self.presentedSection, @"bulletinID":self.presentedBulletinID,
                                          @"token":@(self.presentedToken), @"update":(id)self.updateDeliveredImage ?: (id)NSNull.null}];
    // 上面已经清掉了不在显示的。同时有效的横幅数由舞台限制（三行在飞的加上最多 6 条排队的，窄横幅时二十来条），
    // 这里不按条数淘汰还有效的：0.7.12 的上限是 8，第 10 条到达时会把还在飞的第一条挤掉（审查 #289）。
    // 64 只是防止万一失控的保险
    while (self.earlierPresentations.count > 64) [self.earlierPresentations removeObjectAtIndex:0];
}

- (NSDictionary *)earlierPresentationForSection:(NSString *)section bulletinID:(NSString *)identifier {
    [self pruneEarlierPresentations];
    if (!section.length || !identifier.length) return nil;
    for (NSDictionary *entry in self.earlierPresentations)
        if ([entry[@"section"] isEqual:section] && [entry[@"bulletinID"] isEqual:identifier]) return entry;
    return nil;
}

// 在展示通知的主队列上，用同一组标识处理其他 feed 和修改回调。
- (void)handleBulletinRevision:(id)bulletin callback:(NSString *)callback feed:(NSNumber *)feed {
    NSString *app = IKString(bulletin, @"sectionID");
    NSString *identifier = IKString(bulletin, @"bulletinID");
    BOOL sameApp = [app isEqualToString:self.presentedSection];
    BOOL sameBulletin = sameApp && identifier.length && [identifier isEqualToString:self.presentedBulletinID];
    BOOL appOnIsland = sameApp && [IKController.shared isCurrentNotificationToken:self.presentedToken];
    BOOL showing = sameBulletin && appOnIsland;
    void (^update)(id, INImage *, NSArray *, NSURL *) = self.updateDeliveredImage;
    if (!showing) {
        // 不是最近那一条：看看是不是先到、还在飞的某一条横幅（审查 #284：它补送的图片以前会被丢掉）
        NSDictionary *earlier = [self earlierPresentationForSection:app bulletinID:identifier];
        if (earlier) {
            sameBulletin = YES;
            showing = YES;
            update = earlier[@"update"] == NSNull.null ? nil : earlier[@"update"];
        }
    }
    if (!sameBulletin && !appOnIsland) {
        double now = NSProcessInfo.processInfo.systemUptime;
        if (now < self.nextUnrelatedRevisionLog) return;
        self.nextUnrelatedRevisionLog = now + 10;
    }
    BOOL eligible = showing && update != nil && (![app isEqual:@"com.tencent.xin"] || IKPrefs.shared.wechatAutoAvatar);
    INImage *inlineOriginal = nil;
    UIImage *senderImage = eligible ? IKDeliveredSenderPortrait(bulletin, &inlineOriginal, NULL) : nil;
    NSString *intentSource = nil;
    INImage *intentImage = IKSenderIntentImage(bulletin, &intentSource);
    if (!intentImage && inlineOriginal) { intentImage = inlineOriginal; intentSource = @"deliveredINImage"; }
    NSArray *attachments = IKNotificationAttachmentGroups(IKValue(bulletin, @"content"),
        IKValue(bulletin, @"primaryAttachment"), IKValue(bulletin, @"additionalAttachments"));
    // 只记字段是否到达，不写通知 ID、文字、文件路径或代理地址。
    IKNotifLog(@"头像更新 callback=%@ app=%@ feed=%@ sameBulletin=%d showing=%d eligible=%d sender=%d intent=%@ attachments=%d",
               callback, app ?: @"-", feed ?: @"-", sameBulletin, showing, eligible,
               senderImage != nil || intentImage != nil, intentSource ?: @"-", attachments.count > 0);
    if (eligible) {
        IKLogPortraitPayload(bulletin, app);
        update(senderImage, intentImage, attachments, [self linkedCandidate:bulletin app:app]);
    }
}
- (void)handleRemovedBulletin:(id)bulletin fromSingleFeed:(BOOL)singleFeed {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *section = IKString(bulletin, @"sectionID");
        BOOL matched = [IKController.shared removeNotificationForBundle:section bulletinID:IKString(bulletin, @"bulletinID")
                                                         fromSingleFeed:singleFeed];
        IKNotifLog(@"通知撤回 app=%@ singleFeed=%d matched=%d", section ?: @"-", singleFeed, matched);
    });
}
- (void)observer:(id)observer removeBulletin:(id)bulletin {
    [self handleRemovedBulletin:bulletin fromSingleFeed:NO];
}
- (void)observer:(id)observer removeBulletin:(id)bulletin forFeed:(unsigned long long)feed {
    [self handleRemovedBulletin:bulletin fromSingleFeed:YES];
}
- (void)observer:(id)observer noteServerConnectionStateChanged:(BOOL)connected {
    IKNotifLog(@"与通知服务的连接：%@", connected ? @"已连接" : @"已断开");
}

- (void)handleBulletin:(id)bulletin feed:(unsigned long long)feed fresh:(BOOL)fresh {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *bundleID = IKString(bulletin, @"sectionID");
        if (!bundleID.length) return;
        if (!fresh) {
            [self handleBulletinRevision:bulletin callback:@"addQuiet" feed:@(feed)];
            return;
        }

        NSString *bulletinID = IKString(bulletin, @"bulletinID");
        NSString *title = IKString(bulletin, @"title");
        NSString *subtitle = IKString(bulletin, @"subtitle");
        NSString *message = IKString(bulletin, @"message");
        IKNotifLog(@"收到：%@ feed=%llu fresh=1 title.len=%lu message.len=%lu", bundleID, feed,
                   (unsigned long)title.length, (unsigned long)message.length);
        if (bulletinID.length) {
            NSArray<NSString *> *key = @[bundleID, bulletinID];
            if ([self.seen containsObject:key]) {
                [self handleBulletinRevision:bulletin callback:@"addDuplicate" feed:@(feed)];
                return;
            }
            [self.seen addObject:key];
            if (self.seen.count > 200) [self.seen removeObjectAtIndex:0];
        }

        IKController *ctl = [IKController shared];
        if (![ctl shouldTakeBundle:bundleID]) return;
        if ([ctl consumeBeadPreview:bundleID title:title subtitle:subtitle message:message bulletinID:bulletinID token:NULL] ||
            ![ctl acceptsOrdinaryPreview:bundleID]) return;

        // 发送者头像（聊天类通知）。不同应用放的位置不一样，逐个地方找
        id context = IKValue(bulletin, @"communicationContext");
        id sender = IKPayloadField(context, @"sender");
        id content = IKValue(bulletin, @"content");
        id modalContent = IKValue(bulletin, @"modalAlertContent");
        id starkContent = IKValue(bulletin, @"starkBannerContent");
        id attachment = IKValue(bulletin, @"primaryAttachment");
        id attachments = IKValue(bulletin, @"additionalAttachments");
        id accessoryImage = IKValue(bulletin, @"accessoryImage");
        id icon = IKValue(bulletin, @"icon");
        NSString *imageName = IKString(context, @"imageName");
        NSString *sectionBundlePath = IKString(bulletin, @"sectionBundlePath");
        NSBundle *sectionBundle = sectionBundlePath.length ? [NSBundle bundleWithPath:sectionBundlePath] : nil;
        NSString *appName = nil;
        @try {
            Class proxyCls = NSClassFromString(@"LSApplicationProxy");
            SEL make = NSSelectorFromString(@"applicationProxyForIdentifier:");
            if ([proxyCls respondsToSelector:make]) {
                id proxy = ((id (*)(id, SEL, id))objc_msgSend)(proxyCls, make, bundleID);
                appName = IKString(proxy, @"localizedName");
                if (!sectionBundle) {
                    NSURL *bundleURL = IKValue(proxy, @"bundleURL");
                    if ([bundleURL isKindOfClass:[NSURL class]]) sectionBundle = [NSBundle bundleWithURL:bundleURL];
                }
            }
        } @catch (__unused NSException *e) {}
        UIImage *avatar = nil;
        INImage *inlineOriginal = nil;
        NSString *avatarFrom = @"-";
        NSString *senderField = nil;
        // 0.6.8 的取图顺序：用户给这个会话设置的头像（任何应用）→ 系统给的发送者头像 →
        // 用户给这个应用设置的图标 → 应用自己的图标。微信的“自动获取发送者头像”关掉时跳过第二步
        NSString *conversation = title.length ? title : subtitle;
        BOOL autoAvatar = ![bundleID isEqual:@"com.tencent.xin"] || [IKPrefs shared].wechatAutoAvatar;
        NSURL *customFile = conversation.length ? [self.avatarStore imageForBundle:bundleID title:conversation] : nil;
        if (customFile) {
            avatar = [UIImage imageWithContentsOfFile:customFile.path];
            if (avatar) {
                avatarFrom = @"customConversation";
                // 和设置页保存时那一行自证信息对照：两边亮度一致说明文件没问题，岛上发黑就是显示那一步的事
                NSData *bytes = [NSData dataWithContentsOfURL:customFile];
                IKNotifLog(@"自定义头像 %@ size=%.0fx%.0f", [IKLocalAvatar describeImageData:bytes] ?: @"无法解码",
                           avatar.size.width * avatar.scale, avatar.size.height * avatar.scale);
            } else {
                IKNotifLog(@"自定义头像 文件存在但读不出图片");
            }
        }
        @try {
            if (avatar || !autoAvatar) {}
            else if ((avatar = IKDeliveredSenderPortrait(bulletin, &inlineOriginal, &senderField))) avatarFrom = @"deliveredSender";
            else if ((avatar = IKFindImageEnhanced(sender, 0))) avatarFrom = @"sender";
            else if ((avatar = IKFindImageEnhanced(context, 0))) avatarFrom = @"communicationContext";
            else if ((avatar = IKImageFromNamedValue(imageName))) avatarFrom = @"communicationContext.imageName";
            else if ((avatar = IKImageFromBundleName(imageName, sectionBundle))) avatarFrom = @"sectionBundle.imageName";
            else if ((avatar = IKNotificationAttachmentImage(IKNotificationAttachmentGroups(content, attachment, attachments)))) avatarFrom = @"notificationAttachment";
            else if ((avatar = IKFindImageEnhanced(content, 0))) avatarFrom = @"content";
            else if ((avatar = IKFindImageEnhanced(modalContent, 0))) avatarFrom = @"modalAlertContent";
            else if ((avatar = IKFindImageEnhanced(starkContent, 0))) avatarFrom = @"starkBannerContent";
            else if ((avatar = IKFindImageEnhanced(accessoryImage, 0))) avatarFrom = @"accessoryImage";
            else if ((avatar = IKFindImageEnhanced(attachment, 0))) avatarFrom = @"primaryAttachment";
            else if ((avatar = IKFindImageEnhanced(attachments, 0))) avatarFrom = @"additionalAttachments";
            else if ((avatar = IKFindImageEnhanced(IKValue(bulletin, @"userInfo"), 0))) avatarFrom = @"userInfo";
        } @catch (__unused NSException *e) {}
        // Only sender identifiers qualify; conversation titles and group IDs can refer to several people.
        NSArray *senderKey = nil;
        for (NSString *field in @[@"customIdentifier", @"handle", @"customHandle", @"cnContactIdentifier"]) {
            NSString *identifier = IKString(sender, field);
            if (identifier.length && identifier.length <= 512) {
                senderKey = @[bundleID, field, identifier];
                break;
            }
        }
        NSURL *candidate = [self linkedCandidate:bulletin app:bundleID];
        NSArray *senderLinkKey = senderKey ? @[@"senderLink", senderKey] : nil;
        if (avatar && senderKey && ([avatarFrom isEqual:@"deliveredSender"] || [avatarFrom isEqual:@"sender"] || [avatarFrom isEqual:@"communicationContext"])) {
            [IKAvatarCache() setObject:avatar forKey:senderKey cost:avatar.CGImage ?
                CGImageGetBytesPerRow(avatar.CGImage) * CGImageGetHeight(avatar.CGImage) : 65536];
        }
        if (!avatar && senderKey && autoAvatar) {
            avatar = [IKAvatarCache() objectForKey:senderKey];
            if (avatar) avatarFrom = @"senderCache";
        }
        if (!avatar && !candidate && autoAvatar && senderLinkKey) {
            NSURL *remembered = [IKAvatarCache() objectForKey:senderLinkKey];
            if (IKPortraitLinkEnabled(remembered, bundleID)) {
                NSArray *cached = [IKAvatarCache() objectForKey:@[@"payloadLink", bundleID.lowercaseString, remembered.absoluteString]];
                if ([cached[1] doubleValue] > NSProcessInfo.processInfo.systemUptime) {
                    avatar = cached[0];
                    avatarFrom = @"linkedSenderCache";
                }
            }
        }
        if (!avatar) {
            NSURL *iconFile = [self.avatarStore imageForBundle:bundleID title:nil];
            if (iconFile) avatar = [UIImage imageWithContentsOfFile:iconFile.path];
            if (avatar) avatarFrom = @"customAppIcon";
        }
        if (!avatar) {
            UIImage *appIcon = IKApplicationIconFromBundle(sectionBundle, bundleID);
            if (appIcon) {
                avatar = appIcon;
                avatarFrom = @"applicationIcon";
            }
        }
        if (autoAvatar) IKLogPortraitPayload(bulletin, bundleID);
        IKNotifLog(@"头像：%@ from=%@ imageName.len=%lu bundle=%d candidates=sender:%d context:%d content:%d attachment:%d accessory:%d icon:%d senderField=%@",
                   bundleID, avatarFrom, (unsigned long)imageName.length, sectionBundle != nil,
                   sender != nil, context != nil, content != nil, attachment != nil,
                   accessoryImage != nil, icon != nil, senderField ?: @"none");

        // 第一次遇到这个应用时，把通知对象的结构记下来（只有属性名和类型，没有内容），方便定位头像在哪
        if (![self.dumpedSections containsObject:bundleID]) {
            [self.dumpedSections addObject:bundleID];
            id contentURL = IKValue(context, @"contentURL") ?: IKValue(bulletin, @"contentURL");
            id systemImage = IKValue(context, @"systemImage") ?: IKValue(bulletin, @"systemImage");
            id contactIdentifier = IKValue(sender, @"cnContactIdentifier") ?: IKValue(context, @"cnContactIdentifier");
            IKNotifLog(@"值形状 %@ imageName=%@ contentURL=%@ systemImage=%@ sender.cnContactIdentifier=%@ content=%@ accessoryImage=%@ attachment=%@ additionalAttachments=%@",
                       bundleID, IKValueShape(imageName), IKValueShape(contentURL),
                       IKValueShape(systemImage), IKValueShape(contactIdentifier),
                       IKValueShape(content), IKValueShape(accessoryImage),
                       IKValueShape(attachment), IKValueShape(attachments));
            IKNotifLog(@"结构 bulletin=%@", IKDescribeProperties(bulletin));
            IKNotifLog(@"结构 communicationContext=%@", IKDescribeProperties(context));
            IKNotifLog(@"结构 sender=%@", IKDescribeProperties(sender));
            IKNotifLog(@"结构 content=%@", IKDescribeProperties(content));
            IKNotifLog(@"结构 primaryAttachment=%@", IKDescribeProperties(attachment));
            IKNotifLog(@"结构 additionalAttachments=%@", IKDescribeProperties([attachments isKindOfClass:NSArray.class] ? [attachments firstObject] : attachments));
            IKNotifLog(@"结构 accessoryImage=%@", IKDescribeProperties(accessoryImage));
            IKNotifLog(@"结构 icon=%@", IKDescribeProperties(icon));
        }

        BOOL imageIsAttachment = [@[@"notificationAttachment", @"primaryAttachment", @"additionalAttachments"] containsObject:avatarFrom];
        BOOL appIcon = !avatar || [avatarFrom isEqual:@"applicationIcon"] || [avatarFrom isEqual:@"customAppIcon"];
        BOOL avatarIsSender = !appIcon && !imageIsAttachment;
        BOOL linkAllowed = IKPortraitLinkEnabled(candidate, bundleID);
        NSUInteger notificationToken = [ctl showNotificationWithBundle:bundleID
                                                                appName:appName ?: bundleID
                                                                  title:title
                                                               subtitle:subtitle
                                                                message:message
                                                                 avatar:avatar
                                                         avatarIsSender:avatarIsSender
                                                     awaitingPortrait:autoAvatar && (appIcon || imageIsAttachment) && linkAllowed bulletinID:bulletinID];
        NSString *target = notificationToken >= IKFlyTokenBase ? @"landscape" : @"portrait";
        if (![ctl isCurrentNotificationToken:notificationToken]) target = @"skipped";
        IKNotifLog(@"头像展示 target=%@ token=%lu initial=%@ linkAllowed=%d", target,
                   (unsigned long)notificationToken, avatarFrom, linkAllowed);

        [self keepPresentedAsEarlier];
        self.presentedSection = bundleID;
        self.presentedBulletinID = bulletinID;
        self.presentedToken = notificationToken;
        self.updateDeliveredImage = nil;
        // 用户指定的会话头像和已经收到的真实头像不需要被替换。
        if (autoAvatar && (appIcon || [avatarFrom isEqual:@"senderCache"] || [avatarFrom isEqual:@"linkedSenderCache"] || imageIsAttachment)) {
            BOOL (^automaticEnabled)(void) = ^BOOL{
                return ![bundleID isEqualToString:@"com.tencent.xin"] || [IKPrefs shared].wechatAutoAvatar;
            };
            __block BOOL senderApplied = NO;
            void (^showSender)(UIImage *, NSString *) = ^(UIImage *resolved, NSString *source) {
                if (!resolved || senderApplied || !automaticEnabled()) return;
                if (senderKey) [IKAvatarCache() setObject:resolved forKey:senderKey
                    cost:(resolved.CGImage ? CGImageGetBytesPerRow(resolved.CGImage) * CGImageGetHeight(resolved.CGImage) : 65536)];
                senderApplied = [ctl updateNotificationImage:resolved isSender:YES token:notificationToken];
                IKNotifLog(@"头像阶段 source=%@ display=%@", source, senderApplied ? @"applied" : @"superseded");
            };
            __block BOOL linkedApplied = NO;
            __block NSURL *lastLink = nil;
            __weak IKNotificationSource *weakSource = self;
            void (^loadLink)(NSURL *) = ^(NSURL *url) {
                IKNotificationSource *source = weakSource;
                if (!source || !url || senderApplied || ![ctl isCurrentNotificationToken:notificationToken]) return;
                if ([url isEqual:lastLink]) return;
                // A revision may replace the link while the old response is in flight.
                lastLink = url;
                BOOL accepted = [source loadPortraitAtURL:url app:bundleID apply:^BOOL(UIImage *image) {
                    if (![url isEqual:lastLink] || senderApplied || ![ctl isCurrentNotificationToken:notificationToken]) return NO;
                    BOOL applied = [ctl updateNotificationImage:image isSender:YES token:notificationToken];
                    if (applied) {
                        linkedApplied = YES;
                        if (senderLinkKey) [IKAvatarCache() setObject:url forKey:senderLinkKey];
                        IKNotifLog(@"头像展示 target=%@ token=%lu source=payloadLink display=applied", target,
                                   (unsigned long)notificationToken);
                    }
                    return applied;
                }];
                if (!accepted) lastLink = nil;
            };
            __block BOOL mayShowAttachment = appIcon || [avatarFrom isEqual:@"senderCache"];
            void (^showAttachment)(UIImage *, NSString *) = ^(UIImage *image, NSString *source) {
                if (!image || senderApplied || linkedApplied || !mayShowAttachment || !automaticEnabled()) return;
                mayShowAttachment = NO;
                BOOL applied = [ctl updateNotificationImage:image isSender:NO token:notificationToken];
                IKNotifLog(@"头像阶段 source=%@ display=%@", source, applied ? @"applied" : @"superseded");
            };
            id contentURL = IKValue(context, @"contentURL");
            NSURL *remoteURL = IKRemoteImageURLFromValue(contentURL, 0);
            if (!remoteURL) remoteURL = IKRemoteImageURLFromValue(context, 0);
            if (!remoteURL) remoteURL = IKRemoteImageURLFromValue(bulletin, 0);
            NSString *originalSource = nil;
            INImage *original = IKSenderIntentImage(bulletin, &originalSource);
            if (!original && inlineOriginal) { original = inlineOriginal; originalSource = @"deliveredINImage"; }
            if (bulletinID.length) {
                __block BOOL fetchingRevision = NO;
                __block INImage *lastOriginal = original;
                self.updateDeliveredImage = ^(id senderImage, INImage *revised, NSArray *attachmentGroups, NSURL *revisionLink) {
                    if (senderApplied || !automaticEnabled()) return;

                    UIImage *portrait = IKDeliveredAttachmentImage(senderImage);
                    if (portrait) {
                        showSender(portrait, @"updatedSender");
                        return;
                    }

                    if (mayShowAttachment) {
                        showAttachment(IKNotificationAttachmentImage(attachmentGroups), @"updatedAttachment");
                    }
                    loadLink(revisionLink);
                    if (!revised || [revised isEqual:lastOriginal] || fetchingRevision) return;
                    lastOriginal = revised;
                    fetchingRevision = YES;
                    IKFetchIntentsImage(revised, ^(UIImage *image) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            fetchingRevision = NO;
                            if (image) showSender(image, @"updatedIntent");
                        });
                    });
                };
            }
            loadLink(candidate);
            BOOL attachmentRequest = NO;
            if (!remoteURL && !original && mayShowAttachment) {
                remoteURL = IKRemoteImageURLFromValue(attachment, 0) ?: IKRemoteImageURLFromValue(attachments, 0);
                attachmentRequest = remoteURL != nil;
            }
            if (remoteURL || original) {
                id contextInfo = IKPayloadField(IKPayloadField(bulletin, @"context"), @"userInfo");
                // The main queue assigns this per-process sequence. It identifies the lookup, not a person or message.
                static NSUInteger sequence;
                NSUInteger trace = ++sequence;
                const char *appKind = [bundleID isEqual:@"com.tencent.xin"] ? "wechat" :
                    ([bundleID.lowercaseString isEqual:@"com.ss.iphone.ugc.aweme"] ? "douyin" : "other");
                NSString *marker = [NSString stringWithFormat:@"IKAvatar request=%lu app=%s", (unsigned long)trace, appKind];
                IKAvatarSystemLog(marker);
                IKNotifLog(@"头像阶段 request=%@ original=%d payload=%@ scheme=%@ %@ %@ kind=%@ contextInfo=%d contentInfo=%d bulletinInfo=%d senderField=%@ trace=%lu contextFields=%@", bundleID, original != nil,
                           originalSource ?: @"-", remoteURL.scheme ?: @"-", IKProxyQueryDetails(remoteURL),
                           IKNotificationVersion(), attachmentRequest ? @"attachment" : @"sender",
                           [contextInfo isKindOfClass:NSDictionary.class],
                           [IKPayloadField(content, @"userInfo") isKindOfClass:NSDictionary.class],
                           [IKPayloadField(bulletin, @"userInfo") isKindOfClass:NSDictionary.class], senderField ?: @"none",
                           (unsigned long)trace, IKContextFieldSummary(contextInfo));
                IKResolveNotificationImage(original, remoteURL, attachmentRequest ? nil : senderKey, trace,
                                           attachmentRequest ? showAttachment : showSender);
            }
        }
    });
}

@end
