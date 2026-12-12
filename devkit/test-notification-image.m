#import <Intents/INInteraction.h>
#import <Intents/INPerson.h>
#import <Intents/INPersonHandle.h>
#import <Intents/INSendMessageIntent.h>
#import <UserNotifications/UserNotifications.h>
#import "IKController.h"
#import "IKPrefs.h"

static NSString *logFile;
static NSMutableSet<NSString *> *systemEvents;
static void recordSystemEvent(NSString *line) {
    @synchronized (systemEvents) { [systemEvents addObject:line]; }
}
static BOOL sawSystemEvent(NSString *line) {
    @synchronized (systemEvents) { return [systemEvents containsObject:line]; }
}
#define IKAvatarSystemLog(line) recordSystemEvent(line)
#define IKNotifLogPath logFile
#import "../sources/IKNotificationSource.m"

static NSUInteger checks, presentations, activeNotificationToken, acceptedUpdates, rejectedUpdates;
// 横屏时还在飞的横幅：它们的编号一直有效，直到飞完；补上的图片记在 flyImages 里
static NSMutableSet<NSNumber *> *flyingTokens;
static NSMutableDictionary<NSNumber *, UIImage *> *flyImages;
static UIImage *presentedImage;
static BOOL presentedAsSender, requestedPortraitWait, fixtureIslandRoute;

@implementation IKPrefs
@synthesize wechatLinkedAvatar = _wechatLinkedAvatar, douyinAvatarHost = _douyinAvatarHost;
@synthesize wechatWorkLinkedAvatar;
@synthesize wechatAutoAvatar = _wechatAutoAvatar;
@synthesize notifDuration = _notifDuration;
+ (instancetype)shared {
    static IKPrefs *prefs;
    if (!prefs) prefs = [IKPrefs new];
    return prefs;
}
@end

static NSString *presentedBulletinID, *presentedSubject, *removedSection, *removedBulletinID;
static BOOL removedSingleFeed;

@implementation IKController
@synthesize orientation = _orientation;
+ (instancetype)shared {
    static IKController *controller;
    if (!controller) controller = [IKController new];
    return controller;
}
- (BOOL)shouldTakeBundle:(NSString *)bundleID { return YES; }
- (BOOL)acceptsOrdinaryPreview:(NSString *)bundleID { return YES; }
- (BOOL)consumeBeadPreview:(NSString *)bundle title:(NSString *)title subtitle:(NSString *)subtitle
                  message:(NSString *)message bulletinID:(NSString *)bulletinID token:(NSUInteger *)token { return NO; }
- (BOOL)isCurrentNotificationToken:(NSUInteger)token {
    return token != 0 && (token == activeNotificationToken || [flyingTokens containsObject:@(token)]);
}
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title subtitle:(NSString *)subtitle message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)isSender awaitingPortrait:(BOOL)awaitingPortrait bulletinID:(NSString *)bulletinID {
    presentedBulletinID = [bulletinID copy];
    presentedSubject = [subtitle copy];
    presentedImage = avatar;
    presentedAsSender = isSender;
    requestedPortraitWait = awaitingPortrait;
    activeNotificationToken = ++presentations;
    if (!fixtureIslandRoute && UIInterfaceOrientationIsLandscape(self.orientation)) activeNotificationToken += IKFlyTokenBase;
    return activeNotificationToken;
}
- (BOOL)removeNotificationForBundle:(NSString *)section bulletinID:(NSString *)identifier fromSingleFeed:(BOOL)singleFeed {
    removedSection = [section copy];
    removedBulletinID = [identifier copy];
    removedSingleFeed = singleFeed;
    return [identifier isEqual:presentedBulletinID];
}
- (BOOL)updateNotificationImage:(UIImage *)image isSender:(BOOL)isSender token:(NSUInteger)token {
    if (token != activeNotificationToken && [flyingTokens containsObject:@(token)]) {
        flyImages[@(token)] = image;
        return YES;
    }
    if (![self isCurrentNotificationToken:token]) {
        rejectedUpdates++;
        return NO;
    }
    acceptedUpdates++;
    presentedImage = image;
    presentedAsSender = isSender;
    return YES;
}
@end

@interface FixtureBulletin : NSObject
@property(nonatomic, copy) NSString *sectionID, *bulletinID, *title, *subtitle, *message;
@property(nonatomic, copy) NSDictionary *userInfo;
@property(nonatomic, copy) NSDictionary *context;
@property(nonatomic, copy) NSDictionary *communicationContext;
@property(nonatomic, strong) id content;
@property(nonatomic, strong) id primaryAttachment;
@end
@implementation FixtureBulletin
@end

// Catalyst CLI processes cannot register attachments with the system. Substitute the
// delivered attachment object; use real notification content and the normal file decoder.
@interface FixtureAttachment : UNNotificationAttachment
@property(nonatomic, copy) NSURL *fixtureURL;
@end
@implementation FixtureAttachment
- (NSURL *)URL { return self.fixtureURL; }
@end

@interface FixtureAttachmentMetadata : NSObject
@property(nonatomic, copy) NSURL *URL;
@end
@implementation FixtureAttachmentMetadata
@end

@interface FixtureProxyImage : INImage
@property(nonatomic, copy) NSString *fixtureService;
@property(nonatomic, copy) NSURL *fixtureProxyURL;
@property(nonatomic, strong) UIImage *fixtureImage;
@property(nonatomic, strong) NSError *fixtureServiceError;
@property(nonatomic) NSUInteger serviceCalls;
@property(nonatomic, strong) dispatch_semaphore_t defaultGate;
@end
@implementation FixtureProxyImage
- (NSURL *)_URLRepresentation { return self.fixtureProxyURL; }
- (void)fetchUIImageWithCompletion:(void (^)(UIImage *))completion { completion(nil); }
- (id)_proxiedImageWithError:(NSError **)error {
    if (self.defaultGate) dispatch_semaphore_wait(self.defaultGate, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    *error = [NSError errorWithDomain:INIntentErrorDomain code:INIntentErrorImageStorageFailed userInfo:nil];
    return nil;
}
- (id)retrieveProxiedImageSynchronouslyUsingService:(id)service error:(NSError **)error {
    self.serviceCalls++;
    if (self.fixtureServiceError) { *error = self.fixtureServiceError; return nil; }
    return [IKValue(service, @"serviceIdentifier") isEqual:self.fixtureService] ? self.fixtureImage : nil;
}
@end

@interface FixtureProxyWithUnderscoredService : FixtureProxyImage
@end
@implementation FixtureProxyWithUnderscoredService
- (NSString *)_storageServiceIdentifier { return self.fixtureService; }
@end

@interface FixtureProxyWithService : FixtureProxyImage
@end
@implementation FixtureProxyWithService
- (NSString *)storageServiceIdentifier { return self.fixtureService; }
@end

@interface FixtureLinkSource : IKNotificationSource
@property (nonatomic, strong) IKLocalAvatar *fixtureStore;
@property (nonatomic, copy) IKNetReply pending;
@property (nonatomic) NSUInteger requests;
@property (nonatomic, strong) NSURLRequest *lastRequest;
@end
@implementation FixtureLinkSource
- (IKLocalAvatar *)avatarStore { return self.fixtureStore; }
- (IKNetTransport)portraitTransport {
    return ^(NSURLRequest *request, IKNetReply reply) {
        self.requests++;
        self.lastRequest = request;
        self.pending = reply;
    };
}
@end

static void check(BOOL ok, const char *name) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", name); exit(1); }
    checks++;
}

static void waitFor(BOOL (^ready)(void), const char *name) {
    double deadline = NSProcessInfo.processInfo.systemUptime + 2;
    while (!ready() && NSProcessInfo.processInfo.systemUptime < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check(ready(), name);
}

static FixtureBulletin *bulletin(id content, NSDictionary *context) {
    FixtureBulletin *b = [FixtureBulletin new];
    b.sectionID = @"com.tencent.xin";
    b.bulletinID = NSUUID.UUID.UUIDString;
    b.title = @"fixture sender";
    b.message = @"fixture message";
    b.content = content;
    b.context = context;
    return b;
}

int main(int argc, char **argv) { @autoreleasepool {
    systemEvents = [NSMutableSet set];
    if (argc != 2) return 2;
    NSURL *directory = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
    logFile = [directory URLByAppendingPathComponent:@"notif.log"].path;
    [NSFileManager.defaultManager removeItemAtPath:logFile error:nil];
    NSString *serviceMarker = IKIntentsImageServiceAttemptMarker();
    [NSFileManager.defaultManager removeItemAtPath:serviceMarker error:nil];
    NSError *deep = [NSError errorWithDomain:@"FixtureFourthLevel" code:1 userInfo:nil];
    NSError *posix = [NSError errorWithDomain:NSPOSIXErrorDomain code:13 userInfo:@{NSUnderlyingErrorKey:deep}];
    NSError *storage = [NSError errorWithDomain:NSCocoaErrorDomain code:513 userInfo:@{
        NSFilePathErrorKey:@"/private/fixture/avatar", NSUnderlyingErrorKey:posix}];
    NSError *imageError = [NSError errorWithDomain:@"IntentsErrorDomain" code:6002 userInfo:@{
        NSLocalizedDescriptionKey:@"fixture description", NSUnderlyingErrorKey:storage, @"/private/fixture/key":@1}];
    NSString *chain = IKImageErrorChain(imageError);
    NSDictionary *fields = @{@"z-list":@[@"secret"], @"a.b":@{@"privateNestedName":@"secret"},
                             @"image_1":@"123456789", @"number":@81297, @"bad/key":@"secret",
                             @"line\nbreak":@0, @8:@"nonStringKey", @"empty":@"", @"nilValue":NSNull.null};
    check([IKContextFieldSummary(fields) isEqual:@"[a.b:dict/1-8,empty:str/0,image_1:str/9-32,nilValue:null,number:number,z-list:array/1-8]"],
          "include only valid sorted top-level names and bucketed types, with no field values");
    check([IKContextFieldSummary(nil) isEqual:@"-"] && [IKContextFieldSummary(@{}) isEqual:@"[]"],
          "distinguish missing and empty context userInfo");
    NSMutableDictionary *manyFields = [NSMutableDictionary dictionary];
    for (int i = 28; i >= 0; i--) manyFields[[NSString stringWithFormat:@"key%02d", i]] = @2;
    NSString *boundedFields = IKContextFieldSummary(manyFields);
    check([[boundedFields componentsSeparatedByString:@","] count] == 20 && [boundedFields hasPrefix:@"[key00:number,"] &&
          [boundedFields hasSuffix:@"key19:number]"], "choose the first twenty keys after sorting");
    check([IKPayloadFieldShape([NSMutableData dataWithLength:513]) isEqual:@"data/513+"] &&
          [IKPayloadFieldShape([NSObject new]) isEqual:@"object"], "do not describe arbitrary objects or bytes");
    check([chain containsString:@"domain=IntentsErrorDomain code=6002 keys=["] &&
          [chain containsString:@"domain=NSCocoaErrorDomain code=513 keys=["] &&
          [chain containsString:@"domain=NSPOSIXErrorDomain code=13 keys=["] && [chain containsString:NSFilePathErrorKey],
          "report domains, codes and key names from the nested image error");
    check([[chain componentsSeparatedByString:@" -> "] count] == 3 && ![chain containsString:@"FixtureFourthLevel"] &&
          ![chain containsString:@"/private/"] && ![chain containsString:@"fixture description"],
          "limit the error chain to three levels and omit values and paths");
    NSURL *proxy = [NSURL URLWithString:@"intents-remote-image-proxy://fixture/sensitive?key=private&key=repeat&bad%2Fname=x"
        @"&proxyIdentifier=hidden-image-key&storageServiceIdentifier=com.fixture%2Eimages"];
    NSString *proxyDetails = IKProxyQueryDetails(proxy);
    check([proxyDetails isEqual:@"queryKeys=[key,proxyIdentifier,storageServiceIdentifier] "
               @"storageServiceIdentifier=com.fixture.images storageServiceIdentifier.len=18 proxyIdentifier.len=16 proxyIdentifier.shape=opaque"],
          "log the service name and proxy length without the URL, proxy value or other query values");
    check([IKValueShape(proxy) isEqual:@"url.scheme=intents-remote-image-proxy"],
          "the notification structure log also omits the proxy path and query");
    NSURL *nonService = [NSURL URLWithString:@"intents-remote-image-proxy:?storageServiceIdentifier=%2Fprivate%2Ffixture"];
    check([IKProxyQueryDetails(nonService) isEqual:@"queryKeys=[storageServiceIdentifier] "
               @"storageServiceIdentifier=- storageServiceIdentifier.len=16 proxyIdentifier.len=- proxyIdentifier.shape=-"],
          "log only the length of a value that does not look like a service name");
    NSURL *repeated = [NSURL URLWithString:@"intents-remote-image-proxy:?storageServiceIdentifier=com.fixture.images"
        @"&storageServiceIdentifier=com.other.images&proxyIdentifier"];
    check([IKProxyQueryDetails(repeated) isEqual:@"queryKeys=[proxyIdentifier,storageServiceIdentifier] "
               @"storageServiceIdentifier=- storageServiceIdentifier.len=18 proxyIdentifier.len=0 proxyIdentifier.shape=empty"],
          "omit ambiguous service names and distinguish an empty identifier from an absent one");
    check([IKProxyQueryDetails([NSURL URLWithString:@"https://fixture/?storageServiceIdentifier=com.fixture.images"])
          isEqual:@"queryKeys=[]"], "only diagnose the system image proxy scheme");
    NSURL *fileIdentifier = [NSURL URLWithString:@"intents-remote-image-proxy:?proxyIdentifier=file%3A%2F%2F%2Fprivate%2Favatar.png"];
    NSString *fileDetails = IKProxyQueryDetails(fileIdentifier);
    check([fileDetails containsString:@"proxyIdentifier.shape=fileURL"] && ![fileDetails containsString:@"avatar.png"],
          "classify file-shaped identifiers without exposing the path or testing file access");
    check([IKProxyIdentifierShape(@"0123456789abcdef0123456789abcdef01234567") isEqual:@"hex"] &&
          [IKProxyIdentifierShape(@"11223344-1122-1122-1122-112233445566") isEqual:@"uuid"] &&
          [IKProxyIdentifierShape(@"/private/fixture") isEqual:@"path"],
          "distinguish hexadecimal, UUID and path shapes");
    BOOL writable = NO;
    check(IKImageDirectoryStatus(directory.path, &writable) && writable, "recognize the writable fixture directory");
    NSString *missingDirectory = [directory.path stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    check(!IKImageDirectoryStatus(missingDirectory, &writable) && !writable, "recognize a missing directory without creating it");
    IKStartIntentsImageSelfCheck();
    IKStartIntentsImageSelfCheck();
    waitFor(^BOOL{
        NSString *selfCheck = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [selfCheck containsString:@"头像自检 result=ok uid="] && [selfCheck containsString:@"tmpExists="] &&
            [selfCheck containsString:@"cacheWritable="] && [[selfCheck componentsSeparatedByString:@"头像自检 result="] count] == 2;
    }, "run the embedded PNG through the real IntentsUI fetch once and record directory flags");
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = 1;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(240,120) format:format];
    NSData *bytes = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.orangeColor setFill];
        [context fillRect:CGRectMake(0,0,240,120)];
    }];
    UIImage *inlineImage = IKNotificationAttachmentImage(@[@{@"imageData":bytes}]);
    check(inlineImage.size.width == 160 && inlineImage.size.height == 80, "decode embedded notification bytes as a bounded thumbnail");
    check(!IKNotificationAttachmentImage(@[@{@"imageData":[@"not an image" dataUsingEncoding:NSUTF8StringEncoding]}]),
          "non-image data is not displayed");
    check(!IKDeliveredAttachmentImage([NSURL URLWithString:@"https://example.invalid/avatar.png"]),
          "attachment handling does not fetch a URL in the payload");

    NSURL *picture = [directory URLByAppendingPathComponent:@"fixture.png"];
    check([bytes writeToURL:picture atomically:YES], "prepare a real attachment file");
    FixtureAttachment *file = class_createInstance(FixtureAttachment.class, 0);
    file.fixtureURL = picture;
    UNMutableNotificationContent *content = [UNMutableNotificationContent new];
    content.attachments = @[file];
    check(IKNotificationAttachmentImage(IKNotificationAttachmentGroups(content, nil, nil)).size.width == 160,
          "take the image from notification content attachments");

    INPersonHandle *handle = [[INPersonHandle alloc] initWithValue:@"fixture" type:INPersonHandleTypeUnknown];
    INPerson *sender = [[INPerson alloc] initWithPersonHandle:handle nameComponents:nil displayName:@"fixture sender"
                                                      image:nil contactIdentifier:nil customIdentifier:@"fixture"];
    INSendMessageIntent *intent = [[INSendMessageIntent alloc] initWithRecipients:nil outgoingMessageType:0 content:nil
       speakableGroupName:nil conversationIdentifier:nil serviceName:nil sender:sender attachments:nil];
    [intent setImage:[INImage imageWithImageData:bytes] forParameterNamed:@"sender"];
    INInteraction *interaction = [[INInteraction alloc] initWithIntent:intent response:nil];
    NSDictionary *payload = @{@"interaction":interaction};
    NSMutableDictionary *contextWithFields = [payload mutableCopy];
    contextWithFields[@"userInfo"] = fields;
    FixtureBulletin *withAvatar = bulletin(nil, contextWithFields);
    withAvatar.communicationContext = @{@"contentURL":proxy};
    NSString *source = nil;
    check(!intent.sender.image && IKSenderIntentImage(withAvatar, &source) && [source isEqual:@"intentParameter"],
          "find the sender image stored on the intent parameter with no person image");

    IKNotificationSource *notifications = [IKNotificationSource new];
    [IKPrefs shared].wechatAutoAvatar = YES;
    [IKPrefs shared].notifDuration = 5;
    [notifications handleBulletin:bulletin(content, nil) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 1; }, "the real bulletin handler presents the image");
    check(presentedImage.size.width == 160 && !presentedAsSender, "an attachment is shown as an image and not a sender portrait");
    [notifications handleBulletin:withAvatar feed:1 fresh:YES];
    waitFor(^BOOL{ return acceptedUpdates == 1; }, "the SDK sender image is applied to the displayed notification");
    check(presentedImage.size.width == 240 && presentedAsSender, "the notification shows the sender pixels as an avatar");
    NSString *requestLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    BOOL loggedSchema = NO;
    for (NSString *line in [requestLog componentsSeparatedByString:@"\n"])
        if ([line containsString:@"头像阶段 request=com.tencent.xin"] &&
            [line containsString:[@"contextFields=" stringByAppendingString:IKContextFieldSummary(fields)]]) loggedSchema = YES;
    check(loggedSchema && ![requestLog containsString:@"privateNestedName"] && ![requestLog containsString:@"123456789"],
          "write the redacted schema on the real image request line");
    check(sawSystemEvent(@"IKAvatar request=1 app=wechat") &&
          sawSystemEvent(@"IKAvatar result=1 stage=publicFetch status=ok domain=- code=0 source=1"),
          "pair the real bulletin request and public image delivery in system telemetry");

    [notifications handleBulletin:bulletin(nil, payload) feed:1 fresh:YES];
    [notifications handleBulletin:bulletin(content, nil) feed:1 fresh:YES];
    waitFor(^BOOL{ return rejectedUpdates == 1; }, "a sender image callback for a replaced notification is rejected");
    check(presentedImage.size.width == 160 && !presentedAsSender, "a late avatar leaves the newer notification image intact");

    [IKPrefs shared].wechatAutoAvatar = NO;
    [notifications handleBulletin:bulletin(nil, payload) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 5; }, "a notification is still presented with auto-avatar disabled");
    NSString *log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check(!presentedAsSender && acceptedUpdates == 1 && [log containsString:@"payload=intentParameter"] &&
          [[log componentsSeparatedByString:@"payload=intentParameter"] count] == 3,
          "the switch skips the request and the diagnostic records only the source");
    check([log containsString:[NSString stringWithFormat:@"%@ %@", proxyDetails, IKNotificationVersion()]] &&
          ![log containsString:@"hidden-image-key"] && ![log containsString:@"fixture/sensitive"],
          "the production request log records service details and version with the proxy value and URL omitted");

    [IKPrefs shared].wechatAutoAvatar = YES;
    FixtureBulletin *placeholder = bulletin(nil, nil);
    [notifications handleBulletin:placeholder feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 6; }, "present the notification before its image arrives");
    check([notifications respondsToSelector:@selector(observer:modifyBulletin:forFeed:)],
          "receive the notification revision callback that carries a feed");
    FixtureBulletin *attachmentUpdate = bulletin(content, nil);
    attachmentUpdate.bulletinID = placeholder.bulletinID;
    [notifications observer:nil modifyBulletin:attachmentUpdate];
    waitFor(^BOOL{ return presentedImage.size.width == 160; }, "show the image supplied in a later revision of the visible notification");
    check(presentations == 6 && !presentedAsSender, "the later attachment does not replay the notification or become a portrait");

    FixtureBulletin *senderUpdate = bulletin(nil, payload);
    senderUpdate.bulletinID = placeholder.bulletinID;
    [notifications observer:nil modifyBulletin:senderUpdate forFeed:32];
    waitFor(^BOOL{ return presentedAsSender; }, "a later revision can provide the real sender image");
    check(presentedImage.size.width == 240 && presentations == 6, "the original sender image replaces an earlier attachment without replaying");
    FixtureBulletin *current = bulletin(nil, nil);
    [notifications handleBulletin:current feed:1 fresh:YES];
    [notifications observer:nil modifyBulletin:attachmentUpdate];
    waitFor(^BOOL{ return presentations == 7; }, "present a different notification");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.03, false);
    check(presentedImage.size.width != 160 && !presentedAsSender, "ignore a late file attachment for another message");
    FixtureBulletin *emptyUpdate = bulletin(nil, nil);
    emptyUpdate.bulletinID = current.bulletinID;
    [notifications observer:nil modifyBulletin:emptyUpdate forFeed:32];
    FixtureBulletin *directUpdate = bulletin(nil, nil);
    directUpdate.bulletinID = current.bulletinID;
    directUpdate.communicationContext = @{@"sender":@{@"imageData":bytes}};
    [notifications observer:nil modifyBulletin:directUpdate];
    waitFor(^BOOL{ return presentedAsSender; }, "do not require an intent or proxy for a directly delivered sender image");
    check(presentations == 7 && presentedImage.size.width == 160, "direct sender image replaces the icon in place");
    log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check([log containsString:@"callback=modify app=com.tencent.xin feed=- sameBulletin=1 showing=1 eligible=1 sender=0 intent=- attachments=1"] &&
          [log containsString:@"callback=modifyForFeed app=com.tencent.xin feed=32 sameBulletin=1 showing=1 eligible=1 sender=1 intent=intentParameter attachments=0"] &&
          [log containsString:@"callback=modify app=com.tencent.xin feed=- sameBulletin=0 showing=0 eligible=0 sender=0 intent=- attachments=1"] &&
          [log containsString:@"callback=modifyForFeed app=com.tencent.xin feed=32 sameBulletin=1 showing=1 eligible=1 sender=0 intent=- attachments=0"] &&
          ![log containsString:current.bulletinID] && ![log containsString:current.message],
          "both callbacks log matching and payload presence without notification identifiers or bodies");
    activeNotificationToken = 0;
    [notifications observer:nil modifyBulletin:emptyUpdate forFeed:32];
    FixtureBulletin *other = bulletin(nil, nil);
    other.sectionID = @"com.fixture.mail";
    for (NSUInteger i = 0; i < 4; i++) [notifications observer:nil modifyBulletin:other];
    __block BOOL revisionsDone = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ revisionsDone = YES; });
    waitFor(^BOOL{ return revisionsDone; }, "process the expired and unrelated revisions");
    log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check([log containsString:@"app=com.tencent.xin feed=32 sameBulletin=1 showing=0 eligible=0"],
          "record a matching bulletin after it leaves the island without updating the image");
    check([[log componentsSeparatedByString:@"app=com.fixture.mail feed=-"] count] == 2,
          "limit unrelated revisions while preserving updates from the current app");

    FixtureBulletin *firstFeed = bulletin(nil, nil);
    firstFeed.sectionID = @"com.fixture.messages";
    [notifications handleBulletin:firstFeed feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 8; }, "present the first feed once");
    FixtureBulletin *otherFeed = bulletin(nil, nil);
    otherFeed.sectionID = firstFeed.sectionID;
    otherFeed.bulletinID = firstFeed.bulletinID;
    otherFeed.communicationContext = @{@"sender":@{@"imageData":bytes}};
    [notifications observer:nil addBulletin:otherFeed forFeed:2];
    waitFor(^BOOL{ return presentedAsSender; }, "use sender pixels from an add callback for the visible notification");
    check(presentations == 8 && presentedImage.size.width == 160,
          "a supplemental add updates the image without replaying the banner");

    FixtureBulletin *firstAlert = bulletin(content, nil);
    FixtureBulletin *secondAlert = bulletin(nil, payload);
    secondAlert.bulletinID = firstAlert.bulletinID;
    [notifications observer:nil addBulletin:firstAlert forFeed:1 playLightsAndSirens:YES withReply:nil];
    [notifications observer:nil addBulletin:secondAlert forFeed:2 playLightsAndSirens:YES withReply:nil];
    waitFor(^BOOL{ return presentedAsSender && presentedImage.size.width == 240; },
            "use the original intent image when another alerting feed supplies it");
    check(presentations == 9, "two alerting feeds for the same message present it once");

    FixtureBulletin *newer = bulletin(nil, nil);
    [notifications handleBulletin:newer feed:1 fresh:YES];
    [notifications observer:nil addBulletin:otherFeed forFeed:2];
    [notifications observer:nil addBulletin:secondAlert forFeed:3 playLightsAndSirens:NO withReply:nil];
    __block BOOL feedsDone = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ feedsDone = YES; });
    waitFor(^BOOL{ return feedsDone; }, "process supplemental feeds after the original notifications leave");
    check(presentations == 10 && !presentedAsSender, "supplemental feeds cannot replay history or replace a newer image");

    log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check([log containsString:@"callback=addForFeed app=com.fixture.messages feed=2 sameBulletin=1 showing=1 eligible=1"] &&
          [log containsString:@"callback=addDuplicate app=com.tencent.xin feed=2 sameBulletin=1 showing=1 eligible=1"] &&
          [log containsString:@"callback=addQuiet app=com.tencent.xin feed=3 sameBulletin=0 showing=0 eligible=0"] &&
          ![log containsString:otherFeed.bulletinID],
          "distinguish all three add paths without writing bulletin identifiers");

    FixtureAttachmentMetadata *metadata = [FixtureAttachmentMetadata new];
    metadata.URL = picture;
    FixtureBulletin *share = bulletin(nil, nil);
    share.sectionID = @"com.fixture.messages";
    share.primaryAttachment = metadata;
    NSUInteger updatesBeforeShare = acceptedUpdates;
    [notifications handleBulletin:share feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 11; }, "present the delivered video cover");
    check(!presentedAsSender && acceptedUpdates == updatesBeforeShare,
          "a file delivered as attachment metadata stays a cover without being reapplied as a sender");
    check(presentedImage.size.width == 160 && presentedImage.size.height == 80,
          "bound the thumbnail decoded from a notification attachment URL");

    FixtureProxyImage *knownService = class_createInstance(FixtureProxyImage.class, 0);
    knownService.fixtureService = @"com.apple.Intents.INImageServiceConnection";
    knownService.fixtureProxyURL = [NSURL URLWithString:@"intents-remote-image-proxy:?proxyIdentifier=fixture"
        @"&storageServiceIdentifier=com.apple.Intents.INImageServiceConnection"];
    knownService.fixtureImage = inlineImage;
    check(![knownService respondsToSelector:NSSelectorFromString(@"_storageServiceIdentifier")] &&
          ![knownService respondsToSelector:NSSelectorFromString(@"storageServiceIdentifier")],
          "the URL-only fixture has neither service identifier accessor");
    NSArray *serviceItems = IKProxyQueryItems(knownService.fixtureProxyURL);
    if ([NSClassFromString(@"INImageServiceConnection") respondsToSelector:NSSelectorFromString(@"sharedConnection")]) {
        __block UIImage *resolved = nil;
        __block NSString *route = nil;
        IKResolveNotificationImage(knownService, nil, nil, 41, ^(UIImage *image, NSString *stage) {
            resolved = image;
            route = stage;
        });
        waitFor(^BOOL{ return resolved != nil; }, "use the proxy URL when the image has no service identifier accessor");
        check(resolved == inlineImage && [route isEqual:@"serviceData"] && knownService.serviceCalls == 1,
              "use the verified Intents service once and identify the resulting image source");
        NSString *serviceLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        check([serviceLog containsString:@"serviceResolve=started serviceSource=url defaultCode=6002"] &&
              [serviceLog containsString:@"serviceResolve=returnedImage serviceSource=url defaultCode=6002"] &&
              ![NSFileManager.defaultManager fileExistsAtPath:serviceMarker],
              "log the URL-based service call and clear its interruption marker on return");

        for (Class klass in @[FixtureProxyWithUnderscoredService.class, FixtureProxyWithService.class]) {
            FixtureProxyImage *accessorProxy = class_createInstance(klass, 0);
            accessorProxy.fixtureService = knownService.fixtureService;
            accessorProxy.fixtureImage = inlineImage;
            NSString *status = nil;
            NSString *accessor = klass == FixtureProxyWithUnderscoredService.class ? @"_storageServiceIdentifier" : @"storageServiceIdentifier";
            check(IKReadProxyFromAdvertisedService(accessorProxy, nil, &status, nil) == inlineImage &&
                  [status isEqual:[@"returnedImage serviceSource=" stringByAppendingString:accessor]] &&
                  accessorProxy.serviceCalls == 1, "use each accessor as a fallback when a proxy provides no service URL");
        }

        check([NSFileManager.defaultManager createDirectoryAtPath:serviceMarker withIntermediateDirectories:NO attributes:nil error:nil],
              "simulate a service call that did not finish");
        NSString *status = nil;
        check(!IKReadProxyFromAdvertisedService(knownService, serviceItems, &status, nil) &&
              [status isEqual:@"skipped reason=unfinishedServiceAttempt serviceSource=url"] &&
              knownService.serviceCalls == 1 && [NSFileManager.defaultManager fileExistsAtPath:serviceMarker],
              "leave an unfinished marker in place and skip further direct service calls");
        check([NSFileManager.defaultManager removeItemAtPath:serviceMarker error:nil], "remove the fixture marker");
        knownService.fixtureServiceError = [NSError errorWithDomain:INIntentErrorDomain code:6004
                                                           userInfo:@{NSLocalizedDescriptionKey:@"private fixture detail"}];
        IKResolveNotificationImage(knownService, nil, nil, 51, ^(UIImage *image, NSString *route) {
            check(NO, "a failed fallback cannot deliver an image");
        });
        waitFor(^BOOL{
            return sawSystemEvent(@"IKAvatar result=51 stage=default status=error domain=IntentsErrorDomain code=6002 source=51") &&
                   sawSystemEvent(@"IKAvatar result=51 stage=service status=error domain=IntentsErrorDomain code=6004 source=51");
        }, "correlate both errors via system telemetry alone and omit error descriptions");
    }
    FixtureProxyWithService *unknownService = class_createInstance(FixtureProxyWithService.class, 0);
    unknownService.fixtureService = knownService.fixtureService;
    unknownService.fixtureProxyURL = [NSURL URLWithString:@"intents-remote-image-proxy:?storageServiceIdentifier=com.fixture.otherImageService"];
    IKResolveNotificationImage(unknownService, nil, nil, 42, ^(UIImage *image, NSString *stage) {
        check(NO, "an accessor cannot override an unsupported service stated by the proxy URL");
    });
    waitFor(^BOOL{
        NSString *currentLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [currentLog containsString:@"serviceResolve=skipped reason=unsupportedServiceIdentifier serviceSource=url defaultCode=6002"] &&
               [currentLog containsString:@"resolve=error domain=IntentsErrorDomain code=6002"];
    }, "log the reason for skipping a 6002 service fallback and retain the default error");
    check(unknownService.serviceCalls == 0, "do not open a different service when the URL takes precedence");

    unknownService.defaultGate = dispatch_semaphore_create(0);
    for (NSUInteger request = 70; request <= 72; request++)
        IKResolveNotificationImage(unknownService, unknownService.fixtureProxyURL, @[@"fixture-thread"], request,
                                   ^(UIImage *image, NSString *stage) { check(NO, "a shared failed lookup cannot supply pixels"); });
    waitFor(^BOOL{
        NSString *entries = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [entries containsString:@"resolve=joined trace=72"];
    }, "identify the request that joined an outstanding lookup");
    dispatch_semaphore_signal(unknownService.defaultGate);
    waitFor(^BOOL{
        NSString *entries = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [entries containsString:@"resolve=shared trace=72 sourceTrace=70"] &&
               [entries containsString:@"resolve=error domain=IntentsErrorDomain code=6002 keys=[] trace=70"] &&
               [entries containsString:@"reason=unsupportedServiceIdentifier serviceSource=url defaultCode=6002 trace=70"];
    }, "associate both lookup results with their originating request and link the later recipient");
    check(sawSystemEvent(@"IKAvatar result=71 stage=default status=joined domain=- code=0 source=70") &&
          sawSystemEvent(@"IKAvatar result=72 stage=default status=joined domain=- code=0 source=70") &&
          sawSystemEvent(@"IKAvatar result=72 stage=default status=shared domain=- code=0 source=70") &&
          sawSystemEvent(@"IKAvatar result=70 stage=service status=skipped domain=- code=0 source=70"),
          "link a joined request to the original service result in the USB recording");

    NSString *skipped = nil;
    check(!IKReadProxyFromAdvertisedService(unknownService, IKProxyQueryItems(repeated), &skipped, nil) &&
          [skipped isEqual:@"skipped reason=ambiguousServiceIdentifier serviceSource=url"],
          "reject a repeated storage service key");
    FixtureProxyImage *missingService = class_createInstance(FixtureProxyImage.class, 0);
    IKResolveNotificationImage(missingService, knownService.fixtureProxyURL, nil, 43, ^(UIImage *image, NSString *stage) {
        check(NO, "a separately supplied proxy cannot take its service from a different URL");
    });
    waitFor(^BOOL{
        NSString *currentLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [currentLog containsString:@"serviceResolve=skipped reason=missingServiceIdentifier serviceSource=- defaultCode=6002"];
    }, "log a missing service identifier without borrowing a different notification image URL");
    check(missingService.serviceCalls == 0, "avoid calling the service for an unidentified image");

    // 0.7.12：横屏时两条横幅同时在飞，先到的那条之后才补送头像，也要落到它自己身上（审查 #284）
    flyingTokens = [NSMutableSet set];
    flyImages = [NSMutableDictionary dictionary];
    FixtureBulletin *flyA = bulletin(nil, nil), *flyB = bulletin(nil, nil);
    flyA.sectionID = flyB.sectionID = @"com.fixture.fly";
    NSUInteger shownBefore = presentations;
    [notifications observer:nil addBulletin:flyA forFeed:1 playLightsAndSirens:YES withReply:nil];
    waitFor(^BOOL{ return presentations == shownBefore + 1; }, "present the first flying banner");
    NSUInteger tokenA = activeNotificationToken;
    [flyingTokens addObject:@(tokenA)];
    [notifications observer:nil addBulletin:flyB forFeed:1 playLightsAndSirens:YES withReply:nil];
    waitFor(^BOOL{ return presentations == shownBefore + 2; }, "present a second banner while the first is still flying");
    NSUInteger tokenB = activeNotificationToken;
    [flyingTokens addObject:@(tokenB)];
    FixtureBulletin *lateA = bulletin(nil, nil);
    lateA.sectionID = flyA.sectionID;
    lateA.bulletinID = flyA.bulletinID;
    lateA.communicationContext = @{@"sender":@{@"imageData":bytes}};
    UIImage *shownOnB = presentedImage;
    [notifications observer:nil modifyBulletin:lateA];
    waitFor(^BOOL{ return flyImages[@(tokenA)] != nil; }, "a late sender image reaches the earlier banner that is still flying");
    check(flyImages.count == 1 && presentedImage == shownOnB, "the later banner keeps its own icon");
    log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check([log containsString:@"callback=modify app=com.fixture.fly feed=- sameBulletin=1 showing=1 eligible=1 sender=1"],
          "the revision is matched to the earlier banner by app and notification");
    // 先到的那条飞完以后，再来的补图不再生效
    [flyingTokens removeObject:@(tokenA)];
    [flyImages removeAllObjects];
    FixtureBulletin *tooLate = bulletin(nil, nil);
    tooLate.sectionID = flyA.sectionID;
    tooLate.bulletinID = flyA.bulletinID;
    tooLate.communicationContext = @{@"sender":@{@"imageData":bytes}};
    [notifications observer:nil modifyBulletin:tooLate];
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
    check(flyImages.count == 0 && presentedImage == shownOnB, "nothing is applied once the earlier banner has left");
    [flyingTokens removeAllObjects];

    // 0.7.13：十条横幅同时有效（三行在飞，排队的陆续起飞，又来新的），第一条的补图记录不能被挤掉（审查 #289）
    NSMutableArray<FixtureBulletin *> *batch = [NSMutableArray array];
    NSMutableArray<NSNumber *> *batchTokens = [NSMutableArray array];
    for (int i = 0; i < 10; i++) {
        FixtureBulletin *one = bulletin(nil, nil);
        one.sectionID = @"com.fixture.fly";
        NSUInteger shown = presentations;
        [notifications observer:nil addBulletin:one forFeed:1 playLightsAndSirens:YES withReply:nil];
        waitFor(^BOOL{ return presentations == shown + 1; }, "present one of ten banners");
        [flyingTokens addObject:@(activeNotificationToken)];
        [batch addObject:one];
        [batchTokens addObject:@(activeNotificationToken)];
    }
    FixtureBulletin *lateFirst = bulletin(nil, nil);
    lateFirst.sectionID = batch[0].sectionID;
    lateFirst.bulletinID = batch[0].bulletinID;
    lateFirst.communicationContext = @{@"sender":@{@"imageData":bytes}};
    [notifications observer:nil modifyBulletin:lateFirst];
    waitFor(^BOOL{ return flyImages[batchTokens[0]] != nil; }, "with ten banners live, the first one still receives its late image");
    check(flyImages.count == 1 && [[notifications valueForKey:@"earlierPresentations"] count] == 9, "every live banner keeps its record");
    // 第一条飞完：控制器发通知，记录当场解除，不必等下一条通知来
    [flyingTokens removeObject:batchTokens[0]];
    [NSNotificationCenter.defaultCenter postNotificationName:IKNotificationPresentationDidEndNotification object:nil userInfo:@{@"token":batchTokens[0]}];
    check([[notifications valueForKey:@"earlierPresentations"] count] == 8, "a banner that left releases its record right away");
    // 舞台被清空（转屏、关开关）：全部解除，包括最近那一条的补图回调
    check([notifications valueForKey:@"updateDeliveredImage"] != nil, "the latest banner has an update handler while it is live");
    [flyingTokens removeAllObjects];
    activeNotificationToken = 0;
    for (NSNumber *token in batchTokens)
        [NSNotificationCenter.defaultCenter postNotificationName:IKNotificationPresentationDidEndNotification object:nil userInfo:@{@"token":token}];
    check([[notifications valueForKey:@"earlierPresentations"] count] == 0 && ![notifications valueForKey:@"updateDeliveredImage"],
          "clearing the stage releases every record, including the latest one");

    NSDictionary *senderInfo = @{@"sender":@{@"avatar":bytes}, @"recipients":@[@{@"image":bytes}]};
    FixtureBulletin *embedded = bulletin(nil, @{@"userInfo":@{@"apns_avatar_arg":@{@"imageData":bytes}}});
    embedded.sectionID = @"com.ss.iphone.ugc.Aweme";
    NSUInteger count = presentations;
    [notifications handleBulletin:embedded feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 1; }, "present a bulletin with embedded sender data");
    check(presentedAsSender && presentedImage.size.width == 160, "use sender bytes delivered in bulletin context");
    NSString *encoded = [bytes base64EncodedStringWithOptions:0];
    NSString *dataURI = [@"data:image/png;base64," stringByAppendingString:encoded];
    INImage *directIntent = nil;
    NSString *shape = nil;
    check(IKInlineSenderPortrait(@{@"senderImageData":encoded}, &directIntent, &shape).size.width == 160,
          "decode a JSON sender data field with the bounded attachment decoder");
    check(!IKInlineSenderPortrait(@{@"image":dataURI, @"recipients":@[@{@"image":dataURI}]}, &directIntent, NULL),
          "ignore unattributed and recipient images in JSON");
    check(!IKInlinePortraitBytes(@"https://example.test/portrait", @"senderImage") &&
          !IKInlinePortraitBytes(@"/private/avatar.png", @"senderImage") &&
          !IKInlinePortraitBytes([@"" stringByPaddingToLength:262145 withString:@"A" startingAtIndex:0], @"senderImageData"),
          "ignore image locations and oversized inline encodings");

    FixtureBulletin *empty = bulletin(nil, nil);
    [notifications handleBulletin:empty feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 2; }, "present a new WeChat bulletin");
    FixtureBulletin *revision = bulletin(nil, @{@"userInfo":@{@"recipients":@[@{@"image":bytes}]}});
    revision.bulletinID = empty.bulletinID;
    [notifications observer:nil modifyBulletin:revision];
    __block BOOL drained = NO;
    dispatch_async(dispatch_get_main_queue(), ^{ drained = YES; });
    waitFor(^BOOL{ return drained; }, "finish the recipient-only revision");
    check(!presentedAsSender, "a recipient portrait cannot stand in for the sender");
    UNMutableNotificationContent *message = [UNMutableNotificationContent new];
    message.userInfo = @{@"senderImage":dataURI};
    check(IKDeliveredSenderPortrait(bulletin(message, nil), &directIntent, NULL).size.width == 160,
          "preserve the generic UNNotificationContent sender field");
    message.userInfo = @{@"cgcontent":@{@"senderImage":dataURI}};
    FixtureBulletin *withSender = bulletin(message, nil);
    withSender.bulletinID = empty.bulletinID;
    NSUInteger updates = acceptedUpdates;
    [notifications observer:nil modifyBulletin:withSender];
    waitFor(^BOOL{ return acceptedUpdates > updates; }, "apply the sender bytes from updated notification content");
    check(acceptedUpdates == updates + 1 && presentedAsSender && presentations == count + 2,
          "ignore recipient images and update the visible message once");
    [IKPrefs shared].wechatAutoAvatar = NO;
    [notifications handleBulletin:bulletin(nil, @{@"userInfo":@{@"cbd":senderInfo}}) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 3; }, "present WeChat with automatic sender images disabled");
    check(!presentedAsSender, "the WeChat switch also covers inline sender images");
    [IKPrefs shared].wechatAutoAvatar = YES;
    NSDictionary *sdkImage = @{@"userInfo":@{@"senderImage":[INImage imageWithImageData:bytes]}};
    [notifications handleBulletin:bulletin(nil, sdkImage) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 4 && presentedAsSender && presentedImage.size.width == 240; },
            "resolve an original SDK sender image delivered in context through IntentsUI");

    FixtureBulletin *wrongApp = bulletin(nil, embedded.context);
    check(!IKDeliveredSenderPortrait(wrongApp, &directIntent, NULL), "Douyin portrait envelope is scoped to its app");
    FixtureBulletin *uriPortrait = bulletin(nil, @{@"userInfo":@{@"apns_avatar_arg":@{@"url":dataURI}}});
    uriPortrait.sectionID = embedded.sectionID;
    check(IKDeliveredSenderPortrait(uriPortrait, &directIntent, NULL).size.width == 160, "accept inline pixels in the portrait URL slot");
    NSDictionary *linkOnly = @{@"url":@"https://example.test/private", @"recipients":@[@{@"avatar":bytes}]};
    FixtureBulletin *noSender = bulletin(nil, @{@"userInfo":@{@"cbd":linkOnly}});
    check(!IKDeliveredSenderPortrait(noSender, &directIntent, NULL), "ordinary URLs and recipients in a WeChat envelope cannot supply a portrait");
    NSString *topURL = @"HTTPS://private-user:private-pass@Img.Example.test:8443/private-path?private-query#private-fragment";
    NSDictionary *proxyFields = @{@"fixtureField":@"private fixture value", @"cgcontent":linkOnly,
        @"cbd":@{@"new_key-1.2":@[@"HTTPS://example.test/private-array", dataURI, @{@"privateElement":@1}, @"private-fourth"]},
        @"url":topURL, @"metadata":@{@"nestedPrivate":@1}};
    FixtureBulletin *proxyOnly = bulletin(nil, @{@"userInfo":proxyFields});
    proxyOnly.communicationContext = @{@"contentURL":proxy};
    [notifications handleBulletin:proxyOnly feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 5; }, "present a proxy-only WeChat bulletin with context userInfo");
    NSString *proxyLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    BOOL loggedProxyFields = NO;
    for (NSString *line in [proxyLog componentsSeparatedByString:@"\n"]) {
        if ([line containsString:@"request=com.tencent.xin original=0 payload=- scheme=intents-remote-image-proxy"] &&
            [line containsString:@"contextInfo=1 contentInfo=0 bulletinInfo=0"] &&
            [line containsString:IKContextFieldSummary(proxyFields)]) loggedProxyFields = YES;
    }
    check(loggedProxyFields && ![proxyLog containsString:@"private fixture value"] && ![proxyLog containsString:@"nestedPrivate"],
          "record the field schema in the proxy-only device case without exposing values or nested keys");
    check([proxyLog containsString:@"location=context cgcontent=[recipients:array/1-8(dict),url:str/9-32(https)] cbd=[new_key-1.2:array/1-8(https,inlineImage,dict)] url(scheme=https,host=img.example.test)"],
          "unfamiliar field names, ordered array kinds and the normalized URL origin reach notif.log");
    for (NSString *secret in @[@"private-user", @"private-pass", @"private-path", @"private-query", @"private-fragment",
                               @"8443", @"private-array", @"privateElement", @"private-fourth"]) {
        check(![proxyLog containsString:secret], "omit credentials, content and everything after the host");
    }
    NSMutableDictionary *many = [NSMutableDictionary dictionary];
    for (int i = 24; i >= 0; --i) many[[NSString stringWithFormat:@"k%02d", i]] = @1;
    many[@"bad key"] = @1;
    many[@1] = @1;
    many[@"k00"] = @[@1, @"arbitrary text", NSNull.null, @"https://fourth.example.test"];
    NSDictionary *douyin = @{@"apns_avatar_arg":many, @"o_url":@"weixin://link.example.test/secret"};
    FixtureBulletin *envelopeOnly = bulletin(nil, @{@"userInfo":douyin});
    envelopeOnly.sectionID = embedded.sectionID;
    [notifications handleBulletin:envelopeOnly feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == count + 6; }, "collect the envelope even when no proxy request is made");
    NSString *lastLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    NSString *schema = IKPortraitEnvelopeSummary(@[@"apns_avatar_arg"], douyin);
    check([lastLog containsString:schema] && [schema hasPrefix:@"apns_avatar_arg=[k00:array/1-8(other,other,other),k01:number"] &&
          [schema hasSuffix:@"k19:number] o_url(scheme=weixin,host=link.example.test)"] && ![schema containsString:@"bad key"],
          "limit nested fields to the first twenty valid names without losing the top-level app link");
    check([IKPortraitFieldShape(@[bytes, @"not a URL", @{}]) isEqual:@"array/1-8(inlineImage,other,dict)"] &&
          [IKPortraitFieldShape(@[]) isEqual:@"array/0()"], "classify image headers and empty arrays");
    check([IKPayloadOrigin(@"data:image/png;base64,private-value") isEqual:@"scheme=data,host=-"] &&
          [IKPayloadOrigin(@"private-text") isEqual:@"scheme=-,host=-"] &&
          [IKPayloadOrigin(@"https://bad%2fpath.example.test/private") isEqual:@"scheme=https,host=-"],
          "opaque strings and encoded path characters cannot enter the host field");
    check([IKPortraitEnvelopeSummary(@[], @{@"photo_url":@"//CDN.example.test./private", @"body":@"https://private.example.test"})
           isEqual:@"photo_url(scheme=-,host=cdn.example.test)"],
          "retain a protocol-relative DNS origin from another URL field without searching message text");

    FixtureLinkSource *linked = [FixtureLinkSource new];
    linked.fixtureStore = [[IKLocalAvatar alloc] initWithDirectory:[directory URLByAppendingPathComponent:@"WeChatAvatars"]];
    IKPrefs *prefs = IKPrefs.shared;
    FixtureBulletin *(^packet)(NSString *, NSString *) = ^(NSString *app, NSString *link) {
        NSDictionary *info = [app isEqual:@"com.tencent.xin"] ? @{@"url":link} :
            @{@"apns_avatar_arg":@{@"avatar_url":link}, @"o_url":@"https://navigation.example.test/unused"};
        FixtureBulletin *item = bulletin(nil, @{@"userInfo":info});
        item.sectionID = app;
        return item;
    };
    NSString *wx = @"com.tencent.xin", *aweme = @"com.ss.iphone.ugc.Aweme";
    NSString *wxLink = @"https://wx.qlogo.cn/synthetic-avatar?private-test=1";
    for (NSString *invalid in @[@"http://wx.qlogo.cn/img", @"https://wx.qlogo.cn.other.test/img",
            @"https://wx.qlogo.cn:8443/img", @"https://u@wx.qlogo.cn/img", @"file:///private/img"]) {
        check(!IKPortraitLink(packet(wx, invalid), wx), "restrict WeChat fetches to its exact HTTPS image origin");
    }
    FixtureBulletin *wechat = packet(wx, wxLink);
    wechat.communicationContext = @{@"sender":@{@"customHandle":@"sender-a"}};
    NSUInteger shown = presentations;
    [linked handleBulletin:wechat feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == shown + 1; }, "show the original notification with network disabled");
    check(!linked.requests && !requestedPortraitWait, "an unauthorized candidate neither fetches nor delays the banner");
    prefs.wechatLinkedAvatar = YES;
    prefs.wechatAutoAvatar = NO;
    check(!IKPortraitLinkEnabled(IKPortraitLink(wechat, wx), wx), "WeChat master setting overrides link consent");
    prefs.wechatAutoAvatar = YES;
    [linked handleBulletin:wechat feed:2 fresh:YES];
    waitFor(^BOOL{ return linked.requests == 1; }, "duplicate feed can supply an authorized portrait link");
    [linked handleBulletinRevision:wechat callback:@"fixture" feed:@3];
    check(linked.requests == 1 && !linked.lastRequest.HTTPShouldHandleCookies &&
          [linked.lastRequest.URL.absoluteString isEqual:wxLink], "deduplicate the selected URL and request without cookies");
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "finish offline WeChat image response");
    check(presentedAsSender && presentedImage.size.width == 160 && presentations == shown + 1,
          "decoded portrait updates the same visible notification once");
    for (NSString *handle in @[@"sender-a", @"sender-b", @""]) {
        FixtureBulletin *missing = bulletin(nil, nil);
        missing.sectionID = wx;
        missing.communicationContext = @{@"sender":@{@"customHandle":handle}};
        NSUInteger before = presentations;
        [linked handleBulletin:missing feed:1 fresh:YES];
        waitFor(^BOOL{ return presentations > before; }, "deliver a notification without an image link");
        check(presentedAsSender == [handle isEqual:@"sender-a"] && linked.requests == 1,
              "reuse only the identified sender's authorized cached portrait");
    }
    NSURL *work = IKPortraitLink(packet(wx, @"https://wework.qpic.cn/test-image"), wx);
    check(work && !IKPortraitLinkEnabled(work, wx), "an existing WeChat grant excludes the newly observed host");
    prefs.wechatWorkLinkedAvatar = YES;
    check(IKPortraitLinkEnabled(work, wx) && !IKPortraitLink(packet(wx, @"https://wework.qpic.cn.other.test/image"), wx),
          "the independent grant accepts only the exact corporate WeChat HTTPS host");
    prefs.wechatWorkLinkedAvatar = NO;
    NSString *dyLink = @"https://images.example.test/fixture";
    FixtureBulletin *dy = packet(aweme, dyLink);
    check(!IKPortraitLinkEnabled(IKPortraitLink(dy, aweme), aweme), "discovery does not authorize Douyin downloads");
    prefs.douyinAvatarHost = @"images.example.test";
    check(!IKPortraitLinkEnabled(IKPortraitLink(packet(aweme, @"https://elsewhere.example.test/img"), aweme), aweme) &&
          !IKPortraitLink(packet(aweme, @"https://127.0.0.1/img"), aweme) &&
          !IKPortraitLink(packet(aweme, @"https://machine.local/img"), aweme), "require the approved host and a public DNS name");
    [linked handleBulletin:dy feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == 2; }, "Douyin selects the dedicated avatar field with mixed-case bundle ID");
    check([linked.lastRequest.URL.absoluteString isEqual:dyLink], "ignore the top-level navigation URL");
    prefs.douyinAvatarHost = @"";
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "drain a response after consent was withdrawn");
    check(!presentedAsSender, "revoked approval prevents display");
    [linked handleBulletin:packet(wx, [wxLink stringByAppendingString:@"&variant=2"]) feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == 3; }, "start an independent image request");
    activeNotificationToken = 0;
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "drain expired notification response");
    check(!presentedAsSender, "a superseded notification never receives the late portrait");
    for (NSNumber *status in @[@302, @403, @200]) {
        NSUInteger before = linked.requests;
        [linked handleBulletin:packet(wx, [wxLink stringByAppendingString:@"&variant=negative"]) feed:1 fresh:YES];
        waitFor(^BOOL{ return linked.requests == before + 1; }, "start a negative response fixture");
        linked.pending(status.integerValue == 200 ? [NSMutableData dataWithLength:IKNetLyricsMaxBytes+1] : bytes,
                       status.integerValue, nil);
        waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "finish negative image fixture");
        check(!presentedAsSender, "redirect, denied and oversized responses retain the fallback");
    }
    check([linked.fixtureStore.observedDouyinHost isEqual:@"images.example.test"], "Settings can read the last candidate host");
    FixtureBulletin *bound = packet(wx, wxLink);
    IKAvatarSaveResult *binding = [linked.fixtureStore saveImageData:bytes forBundle:wx title:bound.title];
    check(binding.saved, "prepare a user binding");
    NSUInteger reads = linked.requests, shownBeforeBinding = presentations;
    [linked handleBulletin:bound feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == shownBeforeBinding + 1; }, "present manual portrait");
    check(presentedAsSender && !requestedPortraitWait && linked.requests == reads, "manual portrait takes precedence without a request or delay");
    [linked.fixtureStore removeImageForBundle:wx title:bound.title];
    FixtureBulletin *late = packet(wx, [wxLink stringByAppendingString:@"&variant=late"]);
    [linked handleBulletin:late feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == reads + 1; }, "start the link before receiving system pixels");
    late.context = @{@"userInfo":@{@"sender":@{@"imageData":bytes}}};
    [linked handleBulletinRevision:late callback:@"fixture" feed:@2];
    NSUInteger appliedAfterRevision = acceptedUpdates;
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "finish after the system image");
    check(presentedAsSender && acceptedUpdates == appliedAfterRevision, "a late link cannot override system sender pixels");
    // A different notification using the cached URL still has to pass consent.
    NSUInteger requestCount = linked.requests, presented = presentations;
    prefs.wechatLinkedAvatar = NO;
    [linked handleBulletin:packet(wx, wxLink) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == presented + 1; }, "receive a notification after opt-out");
    check(!presentedAsSender && linked.requests == requestCount, "opt-out prevents cache display and network");
    prefs.wechatLinkedAvatar = YES;
    [linked handleBulletin:packet(wx, wxLink) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == presented + 2; }, "receive a repeat avatar URL");
    check(presentedAsSender && linked.requests == requestCount, "a second notification uses the memory hit");

    NSString *burst = [wxLink stringByAppendingString:@"&variant=burst"];
    [linked handleBulletin:packet(wx, burst) feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == requestCount + 1; }, "start one fetch for a different query");
    NSUInteger firstToken = activeNotificationToken;
    [flyingTokens addObject:@(firstToken)];
    [linked handleBulletin:packet(wx, burst) feed:1 fresh:YES];
    waitFor(^BOOL{ return activeNotificationToken != firstToken; }, "two visible notifications share a pending URL");
    check(linked.requests == requestCount + 1, "overlapping notifications coalesce the request");
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "deliver both coalesced callbacks");
    check(presentedAsSender && flyImages[@(firstToken)] == presentedImage, "apply the same pixels to both live tokens");
    [flyingTokens removeObject:@(firstToken)];

    NSMutableArray<IKNetReply> *pending = [NSMutableArray array];
    for (int i = 0; i < 4; i++) {
        NSString *url = [wxLink stringByAppendingFormat:@"&variant=limit%d", i];
        [linked handleBulletin:packet(wx, url) feed:1 fresh:YES];
        waitFor(^BOOL{ return linked.pendingPortraits.count == i + 1; }, "fill a distinct transport slot");
        [pending addObject:linked.pending];
    }
    NSUInteger full = linked.requests;
    FixtureBulletin *overflow = packet(wx, [wxLink stringByAppendingString:@"&variant=overflow"]);
    presented = presentations;
    [linked handleBulletin:overflow feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == presented + 1; }, "present a fifth distinct notification immediately");
    check(linked.requests == full && !presentedAsSender, "the concurrency cap keeps the existing fallback");
    for (IKNetReply reply in pending) reply(nil, 503, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "release all transport slots");
    [linked handleBulletinRevision:overflow callback:@"fixture" feed:@2];
    check(linked.requests == full + 1, "a revision can retry after a slot becomes available");
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "finish the retry");
    IKController.shared.orientation = UIInterfaceOrientationLandscapeLeft;
    NSString *alternate = [wxLink stringByAppendingString:@"&variant=wrapper"];
    FixtureBulletin *contentFeed = bulletin(@{@"userInfo":@{@"url":alternate}}, @{@"userInfo":@{@"url":@"sslocal://navigation"}});
    NSUInteger wrappedReads = linked.requests;
    [linked handleBulletin:contentFeed feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == wrappedReads + 1; }, "a landscape feed can deliver the link on content.userInfo");
    check(requestedPortraitWait, "authorized link from content requests the landscape portrait grace period");
    activeNotificationToken = 0;
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "a late image completes after its banner leaves");
    FixtureBulletin *nextFeed = bulletin(nil, nil);
    nextFeed.userInfo = @{@"url":alternate};
    presented = presentations;
    [linked handleBulletin:nextFeed feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == presented + 1; }, "receive the next bulletin with top-level userInfo");
    check(presentedAsSender && linked.requests == wrappedReads + 1, "an authorized late success is reusable without a second request");
    NSString *networkLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    NSString *displayLine = [NSString stringWithFormat:@"头像展示 target=landscape token=%lu source=payloadLink display=applied",
                             (unsigned long)activeNotificationToken];
    check([networkLog containsString:displayLine], "identify the landscape target and the token that accepted the portrait");
    check([networkLog containsString:@"source=payloadLink http=200 display=applied"] &&
          [networkLog containsString:@"source=payloadLink cache=memory display=applied"] &&
          [networkLog containsString:@"source=payloadLink display=skipped reason=concurrencyLimit"] &&
          ![networkLog containsString:@"private-test"] && ![networkLog containsString:@"synthetic-avatar"],
          "log the outcome without revealing the avatar URL");
    prefs.douyinAvatarHost = @"images.example.test";
    IKController.shared.orientation = UIInterfaceOrientationLandscapeRight;
    FixtureBulletin *dyRight = packet(aweme, dyLink);
    dyRight.userInfo = dyRight.context[@"userInfo"];
    dyRight.context = nil;
    NSUInteger seen = linked.requests;
    [linked handleBulletin:dyRight feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == seen + 1; }, "landscape Douyin finds the authorized link in bulletin userInfo");
    check(requestedPortraitWait && !presentedAsSender, "a Douyin sender receives the same wait as WeChat");
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return linked.pendingPortraits.count == 0; }, "deliver the offline Douyin thumbnail");
    check(presentedAsSender && presentedImage.size.width == 160, "show the decoded Douyin sender in the original notification");
    fixtureIslandRoute = YES;
    shown = presentations;
    [linked handleBulletin:packet(wx, wxLink) feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == shown + 1; }, "direct invocation routes to the island with a landscape orientation");
    networkLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    NSString *actualTarget = [NSString stringWithFormat:@"头像展示 target=portrait token=%lu source=payloadLink display=applied",
                              (unsigned long)activeNotificationToken];
    check([networkLog containsString:actualTarget], "diagnostic target follows the presentation token even when orientation differs");
    prefs.wechatWorkLinkedAvatar = YES;
    FixtureBulletin *external = packet(wx, work.absoluteString);
    external.communicationContext = @{@"sender":@{@"handle":@"external-contact"}};
    seen = linked.requests;
    [linked handleBulletin:external feed:1 fresh:YES];
    waitFor(^BOOL{ return linked.requests == seen + 1; }, "the selected corporate host follows the normal notification path");
    linked.pending(bytes, 200, nil);
    waitFor(^BOOL{ return !linked.pendingPortraits.count; }, "finish corporate sender image");
    check(presentedAsSender, "display the returned image on the notification");
    prefs.wechatWorkLinkedAvatar = NO;
    FixtureBulletin *revoked = bulletin(nil, nil);
    revoked.sectionID = wx;
    revoked.communicationContext = external.communicationContext;
    shown = presentations;
    [linked handleBulletin:revoked feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations > shown; }, "accept the same sender after consent changes");
    check(!presentedAsSender && linked.requests == seen + 1, "revoking the host grant also stops sender cache reuse");
    check([revoked.bulletinID isEqual:presentedBulletinID], "the delivery carries the system bulletin identifier into the HUD");
    [linked observer:nil removeBulletin:revoked forFeed:1];
    waitFor(^BOOL{ return removedSingleFeed && [removedSection isEqual:wx] && [removedBulletinID isEqual:presentedBulletinID]; },
            "pass single-feed withdrawal and identity to the HUD");
    [linked observer:nil removeBulletin:revoked];
    waitFor(^BOOL{ return !removedSingleFeed && [removedSection isEqual:wx] && [removedBulletinID isEqual:presentedBulletinID]; },
            "pass global withdrawal to the HUD");
    FixtureBulletin *mail = bulletin(nil, nil);
    mail.sectionID = @"com.apple.mobilemail";
    mail.title = @"Fixture sender";
    mail.subtitle = @"Verification code: 08C700";
    mail.message = @"Please confirm in the app.";
    shown = presentations;
    [linked handleBulletin:mail feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations > shown; }, "deliver a mail preview with a sender and a distinct subject");
    check([presentedSubject isEqual:mail.subtitle], "the normal notification entry point passes the mail subject through");
    NSString *mailLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check(mailLog && ![mailLog containsString:@"08C700"], "notification diagnostics exclude the verification code");
    printf("Notification payload images: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
