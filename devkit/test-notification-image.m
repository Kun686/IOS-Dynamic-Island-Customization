#import <Intents/INInteraction.h>
#import <Intents/INPerson.h>
#import <Intents/INPersonHandle.h>
#import <Intents/INSendMessageIntent.h>
#import <UserNotifications/UserNotifications.h>
#import "IKController.h"
#import "IKPrefs.h"

static NSString *logFile;
#define IKNotifLogPath logFile
#import "../sources/IKNotificationSource.m"

static NSUInteger checks, presentations, activeNotificationToken, acceptedUpdates, rejectedUpdates;
static UIImage *presentedImage;
static BOOL presentedAsSender;

@implementation IKPrefs
@synthesize wechatAutoAvatar = _wechatAutoAvatar;
@synthesize notifDuration = _notifDuration;
+ (instancetype)shared {
    static IKPrefs *prefs;
    if (!prefs) prefs = [IKPrefs new];
    return prefs;
}
@end

@implementation IKController
+ (instancetype)shared {
    static IKController *controller;
    if (!controller) controller = [IKController new];
    return controller;
}
- (BOOL)shouldTakeBundle:(NSString *)bundleID { return YES; }
- (BOOL)isCurrentNotificationToken:(NSUInteger)token { return token != 0 && token == activeNotificationToken; }
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)isSender {
    presentedImage = avatar;
    presentedAsSender = isSender;
    activeNotificationToken = ++presentations;
    return activeNotificationToken;
}
- (BOOL)updateNotificationImage:(UIImage *)image isSender:(BOOL)isSender token:(NSUInteger)token {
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
@property(nonatomic, copy) NSString *sectionID, *bulletinID, *title, *message;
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
@property(nonatomic, strong) UIImage *fixtureImage;
@property(nonatomic) NSUInteger serviceCalls;
@end
@implementation FixtureProxyImage
- (NSString *)_storageServiceIdentifier { return self.fixtureService; }
- (void)fetchUIImageWithCompletion:(void (^)(UIImage *))completion { completion(nil); }
- (id)_proxiedImageWithError:(NSError **)error {
    *error = [NSError errorWithDomain:INIntentErrorDomain code:INIntentErrorImageStorageFailed userInfo:nil];
    return nil;
}
- (id)retrieveProxiedImageSynchronouslyUsingService:(id)service error:(NSError **)error {
    self.serviceCalls++;
    return [IKValue(service, @"serviceIdentifier") isEqual:self.fixtureService] ? self.fixtureImage : nil;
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
    if (argc != 2) return 2;
    NSURL *directory = [NSURL fileURLWithPath:@(argv[1]) isDirectory:YES];
    logFile = [directory URLByAppendingPathComponent:@"notif.log"].path;
    [NSFileManager.defaultManager removeItemAtPath:logFile error:nil];
    NSError *deep = [NSError errorWithDomain:@"FixtureFourthLevel" code:1 userInfo:nil];
    NSError *posix = [NSError errorWithDomain:NSPOSIXErrorDomain code:13 userInfo:@{NSUnderlyingErrorKey:deep}];
    NSError *storage = [NSError errorWithDomain:NSCocoaErrorDomain code:513 userInfo:@{
        NSFilePathErrorKey:@"/private/fixture/avatar", NSUnderlyingErrorKey:posix}];
    NSError *imageError = [NSError errorWithDomain:@"IntentsErrorDomain" code:6002 userInfo:@{
        NSLocalizedDescriptionKey:@"fixture description", NSUnderlyingErrorKey:storage, @"/private/fixture/key":@1}];
    NSString *chain = IKImageErrorChain(imageError);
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
               @"storageServiceIdentifier=com.fixture.images storageServiceIdentifier.len=18 proxyIdentifier.len=16"],
          "log the service name and proxy length without the URL, proxy value or other query values");
    check([IKValueShape(proxy) isEqual:@"url.scheme=intents-remote-image-proxy"],
          "the notification structure log also omits the proxy path and query");
    NSURL *nonService = [NSURL URLWithString:@"intents-remote-image-proxy:?storageServiceIdentifier=%2Fprivate%2Ffixture"];
    check([IKProxyQueryDetails(nonService) isEqual:@"queryKeys=[storageServiceIdentifier] "
               @"storageServiceIdentifier=- storageServiceIdentifier.len=16 proxyIdentifier.len=-"],
          "log only the length of a value that does not look like a service name");
    NSURL *repeated = [NSURL URLWithString:@"intents-remote-image-proxy:?storageServiceIdentifier=com.fixture.images"
        @"&storageServiceIdentifier=com.other.images&proxyIdentifier"];
    check([IKProxyQueryDetails(repeated) isEqual:@"queryKeys=[proxyIdentifier,storageServiceIdentifier] "
               @"storageServiceIdentifier=- storageServiceIdentifier.len=18 proxyIdentifier.len=0"],
          "omit ambiguous service names and distinguish an empty identifier from an absent one");
    check([IKProxyQueryDetails([NSURL URLWithString:@"https://fixture/?storageServiceIdentifier=com.fixture.images"])
          isEqual:@"queryKeys=[]"], "only diagnose the system image proxy scheme");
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
    FixtureBulletin *withAvatar = bulletin(nil, payload);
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
    knownService.fixtureImage = inlineImage;
    if ([NSClassFromString(@"INImageServiceConnection") respondsToSelector:NSSelectorFromString(@"sharedConnection")]) {
        __block UIImage *resolved = nil;
        __block NSString *route = nil;
        IKResolveNotificationImage(knownService, nil, nil, ^(UIImage *image, NSString *stage) {
            resolved = image;
            route = stage;
        });
        waitFor(^BOOL{ return resolved != nil; }, "retrieve the delivered proxy using the service after a storage failure");
        check(resolved == inlineImage && [route isEqual:@"serviceData"] && knownService.serviceCalls == 1,
              "use the verified Intents service once and identify the resulting image source");
    }
    FixtureProxyImage *unknownService = class_createInstance(FixtureProxyImage.class, 0);
    unknownService.fixtureService = @"com.fixture.otherImageService";
    IKResolveNotificationImage(unknownService, nil, nil, ^(UIImage *image, NSString *stage) {
        check(NO, "an unsupported service cannot produce an image");
    });
    waitFor(^BOOL{
        NSString *currentLog = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
        return [currentLog containsString:@"resolve=error domain=IntentsErrorDomain code=6002"];
    }, "retain the default failure for an unknown service");
    check(unknownService.serviceCalls == 0, "do not open a service named by an unrecognized identifier");

    printf("Notification payload images: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
