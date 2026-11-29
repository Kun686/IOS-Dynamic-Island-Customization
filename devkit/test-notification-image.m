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

static NSUInteger checks, presentations, acceptedUpdates, rejectedUpdates;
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
- (BOOL)isCurrentNotificationToken:(NSUInteger)token { return token != 0 && token == presentations; }
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)isSender {
    presentedImage = avatar;
    presentedAsSender = isSender;
    return ++presentations;
}
- (BOOL)updateNotificationImage:(UIImage *)image isSender:(BOOL)isSender token:(NSUInteger)token {
    if (token != presentations) {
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

    [notifications handleBulletin:withAvatar feed:1 fresh:YES];
    [notifications handleBulletin:bulletin(content, nil) feed:1 fresh:YES];
    waitFor(^BOOL{ return rejectedUpdates == 1; }, "a sender image callback for a replaced notification is rejected");
    check(presentedImage.size.width == 160 && !presentedAsSender, "a late avatar leaves the newer notification image intact");

    [IKPrefs shared].wechatAutoAvatar = NO;
    [notifications handleBulletin:withAvatar feed:1 fresh:YES];
    waitFor(^BOOL{ return presentations == 5; }, "a notification is still presented with auto-avatar disabled");
    NSString *log = [NSString stringWithContentsOfFile:logFile encoding:NSUTF8StringEncoding error:nil];
    check(!presentedAsSender && acceptedUpdates == 1 && [log containsString:@"payload=intentParameter"] &&
          [[log componentsSeparatedByString:@"payload=intentParameter"] count] == 3,
          "the switch skips the request and the diagnostic records only the source");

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
    check([log containsString:@"callback=modify app=com.tencent.xin feed=- matched=1 eligible=1 sender=0 intent=- attachments=1"] &&
          [log containsString:@"callback=modifyForFeed app=com.tencent.xin feed=32 matched=1 eligible=1 sender=1 intent=intentParameter attachments=0"] &&
          [log containsString:@"callback=modify app=com.tencent.xin feed=- matched=0 eligible=0 sender=0 intent=- attachments=1"] &&
          [log containsString:@"callback=modifyForFeed app=com.tencent.xin feed=32 matched=1 eligible=1 sender=0 intent=- attachments=0"] &&
          ![log containsString:current.bulletinID] && ![log containsString:current.message],
          "both callbacks log matching and payload presence without notification identifiers or bodies");
    printf("Notification payload images: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
