#import "IKController.h"
#import "HarnessStubs.h"
#import "IKPrefs.h"
#import "IKIslandView.h"
#import "IKForegroundCopy.h"
#import <objc/runtime.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;

// Exercise the shipping plist reader and controller against a local fixture.
static NSString *fixtureDirectory;
#undef IKDataDir
#undef IKPrefsPath
#define IKDataDir fixtureDirectory
#define IKPrefsPath [fixtureDirectory stringByAppendingPathComponent:@"appearance.plist"]
#import "../sources/IKPrefs.m"

@interface IKController (TapFixture)
- (void)previewBeadCopy:(uint64_t)challenge;
- (void)tapBeads;
- (uint64_t)currentCopyChallenge;
- (NSURL *)foregroundCopyDirectory;
- (NSString *)frontmostAppForCodeCopy;
- (BOOL)openAppForCodeCopy:(NSString *)bundle;
- (void)refreshLyricText;
- (CGRect)frameForState:(IKState)state musicOn:(BOOL)musicOn;
- (void)tapped:(UITapGestureRecognizer *)gesture;
- (void)dismissNotification;
- (void)longPressed:(UILongPressGestureRecognizer *)gesture;
- (void)pannedNotification:(UIPanGestureRecognizer *)gesture;
- (void)setNotificationPreviewForDuration:(NSTimeInterval)remaining;
- (void)expireNotification:(NSUInteger)token;
@end
@interface IKHeldPress : UILongPressGestureRecognizer
@end
@implementation IKHeldPress
- (UIGestureRecognizerState)state { return UIGestureRecognizerStateBegan; }
@end
@interface IKTestPan : UIPanGestureRecognizer
@property (nonatomic) UIGestureRecognizerState testState;
@property (nonatomic) CGPoint movement, speed;
@end
@implementation IKTestPan
- (UIGestureRecognizerState)state { return self.testState; }
- (CGPoint)translationInView:(UIView *)view { return self.movement; }
- (CGPoint)velocityInView:(UIView *)view { return self.speed; }
@end

@interface IKTestCodeTap : UITapGestureRecognizer
@property (nonatomic) CGPoint targetPoint;
@end
@implementation IKTestCodeTap
- (CGPoint)locationInView:(UIView *)view { return self.targetPoint; }
@end

// A process-local board lets the real tap handler exercise success and denial
// without altering the developer's general pasteboard.
@interface IKFixtureBoard : NSObject
@property (nonatomic) NSUInteger writes;
@property (nonatomic) NSInteger changeCount;
@property (nonatomic) BOOL denied;
@property (nonatomic) BOOL textOnly;
@property (nonatomic) BOOL throwOnWrite;
@property (nonatomic) BOOL hideTextType;
@property (nonatomic) NSUInteger submittedTypes;
@property (nonatomic, copy) NSDictionary *item, *options;
@end
@implementation IKFixtureBoard
- (void)setItems:(NSArray *)items options:(NSDictionary *)options {
    self.writes++;
    self.submittedTypes = [items.firstObject count];
    if (self.throwOnWrite) [NSException raise:NSInternalInconsistencyException format:@"fixture write denied"];
    if (self.denied) return;
    NSDictionary *item = items.firstObject;
    self.item = self.textOnly ? @{@"public.utf8-plain-text":item[@"public.utf8-plain-text"]} : item;
    self.options = options;
    self.changeCount++;
}
- (BOOL)hasStrings { return !self.hideTextType && self.item[@"public.utf8-plain-text"] != nil; }
@end
@interface IKFlyByStage (Fixture)
- (void)pumpAt:(CFTimeInterval)time;
@end

static NSUInteger checks;
static void check(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", message); exit(1); }
    checks++;
}

static void installSystemFrames(NSArray<NSValue *> *frames) {
    [HarnessHUD setSystemFrames:frames];
    double deadline = CACurrentMediaTime() + 1;
    while (![IKSystemIslandMonitor.shared.frames isEqual:frames] && CACurrentMediaTime() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, true);
    check([IKSystemIslandMonitor.shared.frames isEqual:frames], "system island monitor received fixture coordinates");
}

@interface IKCodeBeadsView (Replay)
- (void)renderAt:(CFTimeInterval)now;
- (void)tap:(UITapGestureRecognizer *)tap;
@end

static IKCodeBeadsView *beads(IKController *controller) { return [controller valueForKey:@"beads"]; }
static void returnBeads(IKController *controller) {
    IKCodeBeadsView *current = beads(controller);
    [current retract];
    [current renderAt:CACurrentMediaTime()+1];
}

// This second process has its own board. Its receipt is conditional on the
// exact synthetic text and both clipboard options reaching the writer.
static int runCopyRecipient(NSString *path, NSString *expected, BOOL expectedSample) {
    IKFixtureBoard *board = [IKFixtureBoard new];
    Method general = class_getClassMethod(UIPasteboard.class, @selector(generalPasteboard));
    method_setImplementation(general, imp_implementationWithBlock(^id(id sender) { return board; }));
    __block BOOL matched = NO;
    __attribute__((objc_precise_lifetime)) IKLocalSocketListener *listener =
        IKListenForCodeCopy([NSURL fileURLWithPath:path], ^NSUInteger{ return 1; }, ^BOOL(NSString *code, BOOL sample) {
            matched = sample == expectedSample && [IKWriteCodeText(code) isEqual:@"written"] &&
                [board.item[@"public.utf8-plain-text"] isEqual:expected] && board.writes == 1 && board.submittedTypes == 1 &&
                [board.options[UIPasteboardOptionLocalOnly] boolValue] &&
                fabs([board.options[UIPasteboardOptionExpirationDate] timeIntervalSinceNow] - 60) < 1;
            return matched;
        });
    double limit = CACurrentMediaTime() + 5;
    while (listener && !matched && CACurrentMediaTime() < limit)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    if (matched) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
    return matched ? 0 : 1;
}

static NSString *sendCopyFixture(NSURL *dir, NSString *(^provide)(void)) {
    __block NSString *outcome;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = IKSendCodeToForeground(dir, YES, provide);
        dispatch_async(dispatch_get_main_queue(), ^{ outcome = result; });
    });
    double deadline = CACurrentMediaTime() + 2;
    while (!outcome && CACurrentMediaTime() < deadline) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    return outcome;
}

static void verifyCopyGuards(void) {
    char path[] = "/tmp/ik-gate-XXXXXX";
    check(mkdtemp(path) != NULL, "create the copy guard fixture");
    NSURL *dir = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    __block NSUInteger activation = 0, reads = 0, writes = 0;
    __block BOOL allow = NO;
    __attribute__((objc_precise_lifetime)) IKLocalSocketListener *listener = IKListenForCodeCopy(dir, ^NSUInteger{ return activation; }, ^BOOL(NSString *code, BOOL sample) {
        writes++;
        return allow && sample && [code isEqual:@"0aB7C2"];
    });
    check(listener != nil, "start the foreground gate fixture");
    NSString *(^provide)(void) = ^{ ++reads; return @"0aB7C2"; };
    check([sendCopyFixture(dir, provide) isEqual:@"waiting"] && !reads && !writes,
          "an inactive app gets neither live text nor a pasteboard write");
    activation++;
    check([sendCopyFixture(dir, ^{ ++activation; return provide(); }) isEqual:@"foregroundDenied"] && !writes,
          "a background and foreground transition during transfer invalidates the prepared write");
    check([sendCopyFixture(dir, ^NSString *{ return nil; }) isEqual:@"foregroundCancelled"] && !writes,
          "a withdrawn delivery never writes");
    check([sendCopyFixture(dir, ^{ return @"123/456"; }) isEqual:@"foregroundCancelled"] && !writes,
          "a malformed payload cannot become a clipboard item");
    check([sendCopyFixture(dir, provide) isEqual:@"foregroundDenied"] && writes == 1,
          "a foreground writer's denial stays visible to the HUD");
    allow = YES;
    check([sendCopyFixture(dir, provide) isEqual:@"foregroundWritten"] && writes == 2,
          "a confirmed foreground receipt preserves case and the leading zero");
    check(!IKBeadSampleAllowsForeground(1234) && IKBeadSampleAllowsForeground(IKBeadForegroundSampleFlag | 1234) &&
          IKBeadMatchesSample(IKBeadForegroundSampleFlag | 1234, @"00001234") &&
          !IKBeadMatchesSample(IKBeadForegroundSampleFlag, @"00000000"),
          "foreground challenges use the exact sample and a distinct attestation route");
    listener = nil;
    [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
}

static void verifyCopyRecipientIdentity(void) {
    char path[] = "/tmp/ik-peer-XXXXXX";
    check(mkdtemp(path) != NULL, "create the untrusted peer fixture");
    NSURL *dir = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:YES relativeToURL:nil];
    NSURL *node = [dir URLByAppendingPathComponent:@"ls"];
    // An unrelated executable owns a well-formed socket under the same uid.
    char *args[] = {"/usr/bin/python3", "-c",
        "import socket,sys\ns=socket.socket(socket.AF_UNIX); s.settimeout(4); s.bind(sys.argv[1]); s.listen(1)\n"
        "p,_=s.accept(); p.settimeout(2); sys.exit(0 if p.recv(1)==b'' else 1)",
        (char *)node.fileSystemRepresentation, NULL};
    pid_t child;
    check(posix_spawn(&child, args[0], NULL, NULL, args, environ) == 0, "launch the unrelated recipient");
    double deadline = CACurrentMediaTime() + 2;
    while (access(node.fileSystemRepresentation, F_OK) && CACurrentMediaTime() < deadline)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    __block BOOL requested = NO;
    NSString *outcome = sendCopyFixture(dir, ^{ requested = YES; return @"040404"; });
    int status = -1;
    waitpid(child, &status, 0);
    [NSFileManager.defaultManager removeItemAtURL:dir error:nil];
    check([outcome isEqual:@"foregroundPeer"] && !requested && WIFEXITED(status) && WEXITSTATUS(status) == 0,
          "the sender refuses another executable before requesting or sending any code");
    puts("Foreground guards: unrelated receiver got zero bytes; inactive, cancelled and denied writes passed");
}

static void verifyOneTapForeground(IKController *controller, NSString *expected, BOOL sample,
                                   NSString *origin, NSString *afterOpen, NSArray<NSString *> *expectedOpens) {
    char folder[] = "/tmp/ik-copy-XXXXXX";
    check(mkdtemp(folder) != NULL, "create a short private socket directory");
    NSURL *directory = [NSURL fileURLWithFileSystemRepresentation:folder isDirectory:YES relativeToURL:nil];
    Method open = class_getInstanceMethod(IKController.class, @selector(openAppForCodeCopy:));
    Method frontmost = class_getInstanceMethod(IKController.class, @selector(frontmostAppForCodeCopy));
    Method resolve = class_getInstanceMethod(IKController.class, @selector(foregroundCopyDirectory));
    __block pid_t child = -1;
    NSMutableArray *opens = [NSMutableArray array];
    NSString *owner = NSBundle.mainBundle.bundleIdentifier;
    __block NSString *foreground = origin;
    BOOL (^startRecipient)(void) = ^BOOL{
        char exe[4 * MAXPATHLEN];
        if (proc_pidpath(getpid(), exe, sizeof(exe)) <= 0) return NO;
        char *args[] = {exe, "--copy-recipient", (char *)directory.fileSystemRepresentation, (char *)expected.UTF8String,
                        sample ? "sample" : "live", NULL};
        return posix_spawn(&child, exe, NULL, NULL, args, environ) == 0;
    };
    IMP launch = imp_implementationWithBlock(^BOOL(id sender, NSString *bundle) {
        [opens addObject:bundle];
        if ([bundle isEqual:owner]) {
            foreground = afterOpen;
            return child < 0 && startRecipient();
        }
        foreground = bundle;
        return YES;
    });
    IMP active = imp_implementationWithBlock(^id(id sender) { return foreground; });
    IMP location = imp_implementationWithBlock(^id(id sender) { return directory; });
    IMP oldOpen = method_setImplementation(open, launch), oldDirectory = method_setImplementation(resolve, location);
    IMP oldActive = method_setImplementation(frontmost, active);
    if ([origin isEqual:owner]) check(startRecipient(), "the settings page already has an active writer");
    check([beads(controller) accessibilityActivate], "first tap accepts the delivery");
    check([beads(controller).accessibilityHint isEqual:@"正在前台复制"] && ![beads(controller) accessibilityActivate],
          "the first tap starts the handoff; repeated taps during transfer do not repeat it");
    int status = -1;
    double limit = CACurrentMediaTime() + 7;
    BOOL received = NO;
    do {
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
        received |= [beads(controller).accessibilityLabel isEqual:sample ? @"请回设置粘贴" : @"前台已写入"];
        if (child > 0 && waitpid(child, &status, WNOHANG) == child) child = -1;
    } while ((!received || child > 0) && CACurrentMediaTime() < limit);
    if (child > 0) { kill(child, SIGKILL); waitpid(child, &status, 0); }
    method_setImplementation(open, oldOpen);
    method_setImplementation(frontmost, oldActive);
    method_setImplementation(resolve, oldDirectory);
    imp_removeBlock(launch); imp_removeBlock(active); imp_removeBlock(location);
    [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    check(received && WIFEXITED(status) && WEXITSTATUS(status) == 0,
          "one tap copies the exact text once in the authorized separate writer");
    check([opens isEqualToArray:expectedOpens], "only a successful live handoff still in settings returns to the known original app");
}

static BOOL settlesTo(IKIslandView *island, IKState state) {
    double limit = CACurrentMediaTime() + 1.2;
    while (island.state != state && CACurrentMediaTime() < limit)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.01, false);
    return island.state == state;
}

static void verifyCodeNotifications(IKController *controller, IKIslandView *island, UIImage *icon) {
    NSString *sms = @"com.apple.MobileSMS", *mail = @"com.apple.mobilemail";
    NSMutableDictionary *settings = [@{@"notifApps":@[sms, mail, @"example.chat"], @"landscapeFly":@YES,
        @"beadCopyVerifiedEnvironment":[@"previous-build/" stringByAppendingString:UIDevice.currentDevice.systemVersion]} mutableCopy];
    check([settings writeToFile:IKPrefsPath atomically:YES], "prepare the previous build's copy settings");
    [IKPrefs.shared reload];
    check(IKPrefs.shared.beadTapCopy && !IKPrefs.shared.beadCopyVerified,
          "an old build's verification does not change the default tap choice or attest to this build");
    NSUInteger (^deliver)(NSString *, NSString *, NSString *, NSString *) =
        ^NSUInteger(NSString *bundle, NSString *title, NSString *subject, NSString *body) {
            return [controller showNotificationWithBundle:bundle appName:@"App" title:title subtitle:subject message:body avatar:icon
                                             avatarIsSender:NO awaitingPortrait:NO bulletinID:nil];
        };
    NSArray<NSString *> *reviewTemplates = @[
        @"验证码：482913，5分钟内有效",
        @"482913为您的登录验证码，请于5分钟内填写",
        @"482913为你的验证码"
    ];
    NSUInteger matched = 0;
    for (NSString *body in reviewTemplates) {
        check(deliver(sms, @"服务通知", nil, body) != 0, "deliver the SMS template to the portrait island");
        if ([beads(controller).code isEqual:@"482913"]) matched++;
        returnBeads(controller);
    }
    printf("Review SMS templates: %lu/%lu matched\n", (unsigned long)matched, (unsigned long)reviewTemplates.count);
    check(matched == reviewTemplates.count, "all three reported SMS templates display their exact code");
    NSArray *samples = @[
        @[sms, @"服务通知", @"", @"订单 765432，验证码为【０１２４８６】，5 分钟有效。", @"012486"],
        @[sms, @"通信服务", @"", @"【通信服务】短信验证码：００４８２１，３００秒内有效，请勿转告。", @"004821"],
        @[sms, @"银行服务", @"", @"【银行服务】尾号4321的卡，003715为您本次交易的动态验证码，请勿告知他人。", @"003715"],
        @[sms, @"云服务", @"", @"【云服务】本次登录验证码为A2b7C8,10分钟内有效。", @"A2b7C8"],
        @[sms, @"服务通知", @"", @"验证码：482913，1200秒内有效。", @"482913"],
        @[sms, @"用户服务", @"", @"004812是你的短信验证码。", @"004812"],
        @[sms, @"服务通知", @"", @"交易编号3201，004812为你的短信验证码。", @"004812"],
        @[sms, @"用戶服務", @"", @"074810 為您的登入驗證碼。", @"074810"],
        @[mail, @"发件人", @"Your sign-in code", @"aB07c2", @"aB07c2"],
        @[mail, @"发件人", @"Verification code: 0057", @"Please enter it in the app.", @"0057"],
        @[sms, @"通知", @"", @"G-012345 is your Google verification code.", @"012345"],
        @[mail, @"发件人", @"", @"OTP: 123-456", @"123456"],
        @[sms, @"通知", @"", @"订单号 123456，金额 1000 元", @""],
        @[sms, @"通知", @"", @"验证码：1234567890", @""],
        @[sms, @"通知", @"", @"验证码：2026-12-09", @""],
        @[sms, @"通知", @"", @"验证码：2026/12/09", @""],
        @[sms, @"通知", @"", @"验证码：4829.13元", @""],
        @[sms, @"通知", @"", @"验证码：12,345.67元", @""],
        @[sms, @"通知", @"", @"款项12,345,678.90元，请登录核对订单号482913。", @""],
        @[sms, @"通知", @"", @"4829.001234为你的登录验证码", @""],
        @[sms, @"通知", @"", @"验证码：482913，751004", @""],
        @[sms, @"通知", @"", @"验证码：012486、012486。", @"012486"],
        @[sms, @"通知", @"", @"验证码：012486，012486，aB07C2。", @""],
        @[sms, @"通知", @"", @"验证码：482913，5分钟内有效。751004为您的短信验证码。", @""],
        @[sms, @"通知", @"", @"验证码：••••", @""],
        @[sms, @"通知", @"", @"验证码：1234••", @""],
        @[sms, @"通知", @"", @"验证码：123456，验证码：654321", @""],
        @[@"example.chat", @"聊天", @"", @"验证码：012345", @""],
    ];
    for (NSArray *sample in samples) {
        check(deliver(sample[0], sample[1], sample[2], sample[3]) != 0, "deliver a notification from an enabled app");
        check([(beads(controller).code ?: @"") isEqual:sample[4]], "only an unambiguous selected preview gets beads");
        if ([sample[4] length]) {
            check(![controller valueForKey:@"liveNotification"], "one code has one presentation");
            returnBeads(controller);
        } else {
            check([[island valueForKeyPath:@"row2.baseLabel.text"] isEqual:sample[3]], "ordinary previews retain the body");
            [controller dismissNotification];
        }
    }
    check(!deliver(@"com.google.Gmail", @"验证码", nil, @"012345"), "an unselected mail app is excluded");
    IKPrefs *prefs = IKPrefs.shared;
    prefs.notifEnabled = NO;
    prefs.beadStay = 0;
    [IKMusicCenter.shared h_setTitle:@"Demo" artist:@"Artist" album:@"Album" duration:180 playing:YES];
    [controller setValue:@0 forKey:@"currentStyle"];
    [controller refresh];
    check(island.state == IKStateLyric, "song starts with lyrics");
    check(!deliver(sms, @"A", nil, @"普通短信"), "ordinary SMS respects its own switch");
    NSUInteger first = deliver(sms, @"A", nil, @"验证码 001111");
    IKCodeBeadsView *old = beads(controller);
    check(first && island.state == IKStateMusicCompact && old.hidden, "music starts compacting before the first drop");
    [old renderAt:CACurrentMediaTime()+0.8];
    [old renderAt:CACurrentMediaTime()+60];
    UIView *pearl = [[old valueForKey:@"pearls"] firstObject];
    UIView *root = [controller valueForKey:@"container"];
    CGPoint hit = [old convertPoint:pearl.center toView:root];
    check([controller touchTargetAtPoint:hit fromView:root] == old &&
          ![controller touchTargetAtPoint:CGPointMake(3, 350) fromView:root], "until-tap hit follows only the visible beads");
    CGPoint middle = [old convertPoint:CGPointMake(CGRectGetMidX(old.bounds), pearl.center.y) toView:root];
    check([controller touchTargetAtPoint:middle fromView:root] == old, "a tap in the 3+3 reading gap hits the code");
    NSUInteger second = deliver(mail, @"B", @"验证码 002222", @"");
    NSUInteger newest = deliver(sms, @"C", nil, @"验证码 003333");
    check(second && newest && ![controller isCurrentNotificationToken:second] &&
          [beads(controller).code isEqual:@"001111"], "latest delivery waits while old beads return");
    [old renderAt:CACurrentMediaTime()+2];
    check(!old.code && [beads(controller).code isEqual:@"003333"] && ![controller isCurrentNotificationToken:first],
          "return finishes before new digits appear");
    [controller previewBeadCopy:2468];
    check([beads(controller).code isEqual:@"003333"] && ![controller valueForKey:@"pendingBeads"], "test cannot replace a live code");
    prefs.notifEnabled = YES;
    NSUInteger plain = deliver(sms, @"普通消息", nil, @"通知正文");
    check(plain && settlesTo(island, IKStateNotif) && beads(controller), "ordinary notification coexists with the string");
    [controller dismissNotification];
    check(settlesTo(island, IKStateMusicCompact), "music stays compact until beads finish");
    returnBeads(controller);
    check(island.state == IKStateLyric, "restore the live music style after return");
    [controller previewBeadCopy:0];
    check(!beads(controller), "an absent sample challenge cannot present a test");
    [controller previewBeadCopy:2468];
    check([beads(controller).code isEqual:@"00002468"], "clipboard test shows this request's synthetic code");
    NSUInteger queued = deliver(sms, @"Sample", nil, @"验证码 000321");
    [controller previewBeadCopy:3579];
    [beads(controller) renderAt:CACurrentMediaTime()+2];
    check([controller isCurrentNotificationToken:queued] && [beads(controller).code isEqual:@"000321"],
          "another settings request cannot overtake a real code in the queue");
    IKFixtureBoard *board = [IKFixtureBoard new];
    board.textOnly = YES;
    Method general = class_getClassMethod(UIPasteboard.class, @selector(generalPasteboard));
    __block BOOL unavailable = NO;
    IMP fake = imp_implementationWithBlock(^id(id sender) { return unavailable ? nil : board; });
    IMP original = method_setImplementation(general, fake);
    Method nonceReader = class_getInstanceMethod(IKController.class, @selector(currentCopyChallenge));
    __block uint64_t nonce = IKBeadForegroundSampleFlag | 2468;
    IMP readNonce = imp_implementationWithBlock(^uint64_t(id sender) { return nonce; });
    IMP originalNonce = method_setImplementation(nonceReader, readNonce);
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    NSString *owner = NSBundle.mainBundle.bundleIdentifier, *editor = @"example.editor";
    verifyOneTapForeground(controller, @"000321", NO, editor, owner, @[owner, editor]);
    returnBeads(controller);
    [controller previewBeadCopy:nonce];
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"00002468", YES, owner, owner, @[]);
    check(!board.writes, "unverified sample and live deliveries bypass the HUD writer");
    returnBeads(controller);
    NSString *environment = IKBeadCopyEnvironment();
    check(environment.length > 0, "harness supplies the same bundle and OS metadata as the settings reader");
    settings[@"beadCopyVerifiedEnvironment"] = environment;
    check([settings writeToFile:IKPrefsPath atomically:YES], "save settings confirmation for this build");
    [prefs reload];
    check(prefs.beadCopyVerified && prefs.beadTapCopy, "HUD loads the current verification independently of the switch");
    board.denied = YES;
    prefs.codeStyle = 1;
    deliver(mail, @"D", nil, @"验证码 004444");
    check(beads(controller).style == IKCodeDisplayStyleReel, "the live HUD instantiates the selected reel style");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"004444", NO, editor, @"example.new-foreground", @[owner]);
    returnBeads(controller);
    [controller previewBeadCopy:nonce];
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"00002468", YES, owner, owner, @[]);
    check(board.writes == 2, "a verified writer's denial falls through on that same tap for live and sample");
    returnBeads(controller);
    settings[@"beadCopyInForeground"] = @YES;
    check([settings writeToFile:IKPrefsPath atomically:YES], "save one-tap foreground copy");
    [prefs reload];
    deliver(mail, @"D", nil, @"验证码 004444");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"004444", NO, nil, owner, @[owner]);
    returnBeads(controller);
    deliver(mail, @"D", nil, @"验证码 004444");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"004444", NO, @"com.apple.springboard", owner, @[owner]);
    returnBeads(controller);
    deliver(mail, @"D", nil, @"验证码 004444");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    verifyOneTapForeground(controller, @"004444", NO, owner, owner, @[]);
    puts("Foreground return: original app once; sample, switched app, unknown origin, Home and already-active settings passed");
    check(board.writes == 2, "foreground preference bypasses the denied HUD writer from the first tap");
    returnBeads(controller);
    settings[@"beadCopyInForeground"] = @NO;
    check([settings writeToFile:IKPrefsPath atomically:YES], "reopen direct copy settings");
    [prefs reload];
    board.denied = NO;
    deliver(mail, @"D", nil, @"验证码 004444");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    [beads(controller) accessibilityActivate];
    check(board.writes == 3 && board.submittedTypes == 1 && [board.options[UIPasteboardOptionLocalOnly] boolValue] &&
          fabs([board.options[UIPasteboardOptionExpirationDate] timeIntervalSinceNow] - 60) < 1 && [board.item[@"public.utf8-plain-text"] isEqual:@"004444"] &&
          [beads(controller).accessibilityLabel isEqual:@"已复制"], "a verified direct writer keeps its single-tap receipt");
    returnBeads(controller);
    settings[@"beadTapCopy"] = @NO;
    check([settings writeToFile:IKPrefsPath atomically:YES], "save a copy opt-out on a verified build");
    [prefs reload];
    check(!prefs.beadTapCopy && prefs.beadCopyVerified, "an existing verification cannot re-enable copy");
    for (NSInteger style = IKCodeDisplayStyleBeads; style <= IKCodeDisplayStylePennants; style++) {
        settings[@"codeStyle"] = @(style);
        settings[@"codePlacement"] = @(style%3);
        check([settings writeToFile:IKPrefsPath atomically:YES], "save the selected code style");
        [prefs reload];
        deliver(sms, @"D", nil, @"验证码 004444");
        check(beads(controller) && beads(controller).style == style && beads(controller).placement == style%3, "live notifications use the persisted style and placement");
        [beads(controller) renderAt:CACurrentMediaTime()+0.8];
        [beads(controller) accessibilityActivate];
        [beads(controller) renderAt:CACurrentMediaTime()+2];
        check(board.writes == 3 && !beads(controller), "copy opt-out dismisses on tap without writing");
    }
    prefs.codeStyle = IKCodeDisplayStyleRabbit;
    deliver(sms, @"E", nil, @"验证码 0aB345");
    IKCodeBeadsView *rabbit = beads(controller);
    [rabbit renderAt:CACurrentMediaTime()+0.8];
    [rabbit renderAt:CACurrentMediaTime()+0.98];
    prefs.codeStyle = IKCodeDisplayStyleRibbon;
    deliver(mail, @"F", nil, @"验证码 0C4567");
    [rabbit renderAt:CACurrentMediaTime()+2];
    check(rabbit.code == nil && beads(controller).style == IKCodeDisplayStyleRibbon &&
          [beads(controller).code isEqual:@"0C4567"] && ![rabbit accessibilityActivate],
          "a replacement drops the old character and tap handler before revealing the new code");
    returnBeads(controller);
    nonce = 3579;
    [controller previewBeadCopy:3579];
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    [beads(controller) accessibilityActivate];
    NSString *pasted = board.item[@"public.utf8-plain-text"];
    check(board.writes == 4 && [beads(controller).accessibilityLabel isEqual:@"请回设置粘贴"] && !prefs.beadTapCopy &&
          IKBeadMatchesSample(3579, pasted) && !IKBeadMatchesSample(2468, pasted) && !IKBeadMatchesSample(0, nil),
          "only the current sample's exact pasted text passes; testing leaves real-code copying off");
    returnBeads(controller);
    [controller previewBeadCopy:nonce];
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    ++nonce;
    [beads(controller) accessibilityActivate];
    check(board.writes == 4 && !beads(controller).isAccessibilityElement, "a superseded probe cannot write");
    returnBeads(controller);
    board.denied = YES;
    [controller previewBeadCopy:nonce];
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    [beads(controller) accessibilityActivate];
    check(board.writes == 5 && [beads(controller).accessibilityHint containsString:@"未确认写入"],
          "a background-only test reports its own failure without silently verifying the foreground writer");
    board.denied = NO;
    returnBeads(controller);
    prefs.beadTapCopy = YES;
    Method openApp = class_getInstanceMethod(IKController.class, @selector(openAppForCodeCopy:));
    Method frontmost = class_getInstanceMethod(IKController.class, @selector(frontmostAppForCodeCopy));
    IMP previous = imp_implementationWithBlock(^id(id sender) { return editor; });
    IMP originalFrontmost = method_setImplementation(frontmost, previous);
    IMP refused = imp_implementationWithBlock(^BOOL(id sender, NSString *bundle) { return NO; });
    IMP originalOpen = method_setImplementation(openApp, refused);
    deliver(mail, @"C", nil, @"验证码 003333");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    unavailable = YES;
    [controller tapBeads];
    check(board.writes == 5 && [beads(controller).accessibilityHint containsString:@"灵动岛未打开"],
          "a failed foreground launch preserves the number and a retry");
    __block NSUInteger launches = 0;
    beads(controller).onOpenSource = ^BOOL{ launches++; return YES; };
    IKTestCodeTap *tap = [IKTestCodeTap new];
    UILabel *issue = [beads(controller) valueForKey:@"failure"];
    tap.targetPoint = CGPointMake(CGRectGetMaxX(issue.frame)-10, issue.center.y);
    [beads(controller) tap:tap];
    check(launches == 1 && board.writes == 5, "the source action does not submit a copy");
    unavailable = NO;
    board.throwOnWrite = YES;
    returnBeads(controller);
    deliver(mail, @"C", nil, @"验证码 003333");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    [controller tapBeads];
    check(board.writes == 6 && [beads(controller).code isEqual:@"003333"], "a write exception preserves the code for retry");
    board.throwOnWrite = NO;
    board.hideTextType = YES;
    returnBeads(controller);
    deliver(mail, @"C", nil, @"验证码 003333");
    [beads(controller) renderAt:CACurrentMediaTime()+0.8];
    [controller tapBeads];
    check(board.writes == 7 && [beads(controller).accessibilityHint containsString:@"灵动岛未打开"],
          "a changed generation without public text attempts a handoff and never claims success");
    deliver(sms, @"D", nil, @"验证码 004444");
    [controller setPreviewScreenLocked:YES];
    [controller tapBeads];
    method_setImplementation(openApp, originalOpen); imp_removeBlock(refused);
    method_setImplementation(frontmost, originalFrontmost); imp_removeBlock(previous);
    method_setImplementation(nonceReader, originalNonce); imp_removeBlock(readNonce);
    check(board.writes == 7, "late tap after locking cannot write");
    method_setImplementation(general, original);
    imp_removeBlock(fake);
    check(!beads(controller) && !deliver(sms, @"D", nil, @"验证码 004444"), "locking clears and suppresses codes");
    [controller setPreviewScreenLocked:NO];
    check(!beads(controller), "unlock does not replay a code");
    controller.orientation = UIInterfaceOrientationLandscapeRight;
    controller.suspended = YES;
    prefs.landscapeFly = NO;
    NSUInteger landscape = deliver(sms, @"E", nil, @"验证码 005555");
    check(landscape && beads(controller).islandBottom == 0 && beads(controller).bounds.size.width > 500,
          "landscape beads drop from the top with regular flights off");
    prefs.landscapeFly = YES;
    NSUInteger flight = deliver(sms, @"普通", nil, @"横幅");
    IKFlyByStage *stage = [controller valueForKey:@"flyStage"];
    check(flight >= IKFlyTokenBase && stage.topInset >= 60, "landscape flights pass below the beads");
    deliver(sms, @"F", nil, @"验证码 006666");
    [controller setValue:@YES forKey:@"screenRecording"];
    [controller refresh];
    check(!beads(controller) && ![controller valueForKey:@"pendingBeads"] && !stage.topInset &&
          !deliver(mail, @"G", nil, @"验证码 007777"), "capture clears both strings and suppresses a new code");
    prefs.beadHideCaptured = NO;
    check(deliver(sms, @"H", nil, @"验证码 008888") && beads(controller), "user may opt to display during capture");
    [controller setPreviewScreenLocked:YES];
    check(!beads(controller), "lock always clears even when capture hiding is off");
    [controller setPreviewScreenLocked:NO];
    controller.orientation = UIInterfaceOrientationPortrait;
    controller.suspended = NO;
    [controller setValue:@NO forKey:@"screenRecording"];
    prefs.beadSources = [NSSet setWithObject:sms.lowercaseString];
    check(deliver(mail, @"Mail", nil, @"验证码 001234") && !beads(controller), "disabled mail source uses the ordinary route");
    [controller dismissNotification];
    NSString *events = [NSString stringWithContentsOfFile:[IKDataDir stringByAppendingPathComponent:@"island.log"]
                                                 encoding:NSUTF8StringEncoding error:nil];
    check(events.length && ![events containsString:@"003333"] && ![events containsString:@"000321"] &&
          ![events containsString:@"00003579"] && [events containsString:@"code copy kind=live result=unchanged"] &&
          [events containsString:@"code copy kind=live result=exception"] && [events containsString:@"code copy kind=live result=unavailable"] &&
          [events containsString:@"code copy kind=live result=noText"] &&
          [events containsString:@"code copy kind=sample result=written"], "copy diagnostic records fixed stages without digits");
    puts("Code HUD: public-text-only board, 13 live styles, one-tap foreground for sample and live, same-tap fallback, opt-out, denied write and retry, source action, sample, capture and lock passed");
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 5 && !strcmp(argv[1], "--copy-recipient"))
        return runCopyRecipient([NSString stringWithUTF8String:argv[2]], [NSString stringWithUTF8String:argv[3]], !strcmp(argv[4], "sample"));
    if (argc != 2) return 2;
    verifyCopyGuards();
    verifyCopyRecipientIdentity();
    fixtureDirectory = [NSString stringWithUTF8String:argv[1]];
    NSDictionary *legacy = @{@"landscapeFlyStyle":@4, @"notifApps":@[@"example.chat"]};
    check([legacy writeToFile:IKPrefsPath atomically:YES], "prepare an old preference file");
    IKPrefs *prefs = IKPrefs.shared;
    check(prefs.landscapeGlassTintPercent == 55 && prefs.glassTintPercent == 3, "default static banner is darker than the island");
    check(prefs.backlightRadius == 32, "default radius for older settings");
    check(!prefs.liquidGlass && prefs.landscapeFlyOpacity == 100 && prefs.landscapeFlyStyle == 4,
          "load classic defaults and preserve the saved random selection");

    IKGlassOptics migrated = IKDefaultGlassOptics();
    migrated.edgeWidth = 13;
    [@{@"glassRefractionWidth":@13} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    check(IKEqualGlassOptics(prefs.glassOptics, migrated), "HUD migrates legacy width alone");
    for (NSNumber *value in @[@(-100), @100, @(NAN)]) {
        IKGlassOptics expected = !isfinite(value.doubleValue) ? IKDefaultGlassOptics() :
            value.doubleValue < 0 ? IKMinimumGlassOptics() : IKMaximumGlassOptics();
        [@{@"glassThickness":value, @"glassRefractionWidth":value, @"glassDispersion":value,
           @"glassStrength":value, @"glassRefractiveIndex":value} writeToFile:IKPrefsPath atomically:YES];
        [prefs reload];
        check(IKEqualGlassOptics(prefs.glassOptics, expected), "HUD validates every field of malformed preferences");
    }

    NSDictionary *edited = @{@"landscapeFlyStyle":@5, @"landscapeFlyOpacity":@35, @"liquidGlass":@YES, @"backlightRadius":@44,
                             @"glassThickness":@12, @"glassRefractiveIndex":@1.47, @"glassStrength":@1.5, @"glassDispersion":@0.4, @"glassTintPercent":@38, @"landscapeGlassTintPercent":@22, @"glassRefractionWidth":@9.5, @"notifApps":@[@"example.chat", @"com.apple.MobileSMS"]};
    check([edited writeToFile:IKPrefsPath atomically:YES], "save the selected appearance");
    [prefs reload];
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 932)];
    IKController *controller = IKController.shared;
    [controller setPreviewScreenLocked:YES];
    [controller attachToContainerView:root];
    check(![controller shouldTakeBundle:@"com.apple.MobileSMS"] &&
          ![controller showNotificationWithBundle:@"com.apple.MobileSMS" appName:@"信息" title:@"服务通知"
                                          message:@"验证码：482913，5分钟内有效" avatar:nil],
          "a HUD attached while locked rejects even a selected SMS source");
    [controller setPreviewScreenLocked:NO];
    check([controller shouldTakeBundle:@"com.apple.MobileSMS"] && ![controller valueForKey:@"liveNotification"],
          "unlock admits new deliveries without replaying the one received at startup");
    check([[controller valueForKey:@"island"] liquidGlass], "apply the selected island theme");
    check([[controller valueForKey:@"island"] backlightRadius] == 44, "apply the persisted halo size to the live island");
    IKGlassSurface *islandGlass = [[controller valueForKey:@"island"] glassSurface];
    check(islandGlass.tintPercent == 38 && islandGlass.refractionWidth == 9.5, "apply the stored tint and refraction width to the active material");
    check(islandGlass.optics.thickness == 12 && islandGlass.optics.refractiveIndex == 1.47 &&
          islandGlass.optics.strength == 1.5 && islandGlass.optics.dispersion == 0.4, "settings reach the active HUD surface");
    controller.orientation = UIInterfaceOrientationLandscapeRight;
    NSUInteger token = [controller showNotificationWithBundle:@"example.chat" appName:@"App" title:@"Sender"
                                                    message:@"Message" avatar:[UIImage new]];
    IKFlyByStage *stage = [controller valueForKey:@"flyStage"];
    IKFlyByItem *item = [[stage valueForKey:@"items"] firstObject];
    check(item.live && item.token == token && item.style == IKFlyStyleEcho, "launch the requested sound waves");
    check([[item valueForKey:@"glassSurface"] tintPercent] == 22, "the banner inherits its independent tint");
    check(stage.liquidGlass && fabs(stage.alpha - 0.35) < 0.001 && !stage.userInteractionEnabled,
          "apply the stage opacity and material while passing touches through");

    check([@{@"liquidGlass":@NO, @"landscapeFlyOpacity":@80} writeToFile:IKPrefsPath atomically:YES],
          "save a change while the notification is flying");
    [prefs reload];
    [controller refresh];
    check(!stage.liquidGlass && fabs(stage.alpha - 0.80) < 0.001 && item.live && item.token == token,
          "update the existing banner without replacing it");
    controller.orientation = UIInterfaceOrientationPortrait;
    [controller refresh];
    check(!item.live && ![[controller valueForKey:@"island"] liquidGlass],
          "clear the banner on rotation and restore the classic island");
    UIImage *appIcon = [UIImage systemImageNamed:@"app.fill"];
    UIImage *portrait = [UIImage systemImageNamed:@"person.crop.circle.fill"];
    check(appIcon && portrait, "create distinct local images");
    for (NSNumber *orientation in @[@(UIInterfaceOrientationLandscapeLeft), @(UIInterfaceOrientationLandscapeRight)]) {
        controller.orientation = (UIInterfaceOrientation)orientation.integerValue;
        NSUInteger (^present)(void) = ^NSUInteger{
            return [controller showNotificationWithBundle:@"com.tencent.xin" appName:@"Chat" title:@"Sender"
                                                  message:@"Message" avatar:appIcon avatarIsSender:NO awaitingPortrait:YES];
        };
        NSUInteger first = present();
        IKFlyByItem *waiting = [[stage valueForKey:@"waiting"] firstObject];
        check(waiting.token == first && waiting.pending && [controller isCurrentNotificationToken:first],
              "landscape creates an addressable item before the portrait arrives");
        check([controller updateNotificationImage:portrait isSender:YES token:first] && !waiting.pending &&
              [waiting.layer animationForKey:@"ik.fly"], "a portrait releases the same banner into a free lane");
        UIImageView *icon = [waiting valueForKey:@"iconView"];
        check(icon.image == portrait && CGRectGetWidth(icon.bounds) > 0 &&
              icon.layer.cornerRadius == CGRectGetWidth(icon.bounds) / 2, "launch with a circular sender portrait");

        NSUInteger second = present();
        IKFlyByItem *later = [[stage valueForKey:@"waiting"] firstObject];
        double deadline = [[later valueForKey:@"portraitDeadline"] doubleValue];
        check(later.token == second && deadline > CACurrentMediaTime() && deadline <= CACurrentMediaTime() + 0.45,
              "each authorized link has a bounded wait");
        [stage pumpAt:deadline - 0.01];
        check(later.pending, "an early pump keeps the item queued");
        [stage pumpAt:deadline + 0.01];
        UIImageView *secondIcon = [later valueForKey:@"iconView"];
        check(!later.pending && later.live && secondIcon.image == appIcon, "timeout flies with the app icon");
        double end = [[later valueForKey:@"endsAt"] doubleValue];
        check([controller updateNotificationImage:portrait isSender:YES token:second] &&
              secondIcon.image == portrait && [[later valueForKey:@"endsAt"] doubleValue] == end &&
              icon.image == portrait, "late image changes only its own banner without restarting the flight");

        NSUInteger cancelled = present();
        controller.orientation = UIInterfaceOrientationPortrait;
        check(![controller updateNotificationImage:portrait isSender:YES token:cancelled] &&
              ![controller isCurrentNotificationToken:second], "rotation cancels pending and flying portrait targets");
    }
    check([@{@"landscapeFly":@NO, @"notifApps":@[@"example.chat"]} writeToFile:IKPrefsPath atomically:YES],
          "set up landscape opt-out");
    [prefs reload];
    controller.orientation = UIInterfaceOrientationLandscapeLeft;
    controller.suspended = YES; // HUDRootViewController applies both values when rotating.
    check(![controller shouldTakeBundle:@"example.chat"], "ordinary notifications are not intercepted when landscape fly is off");
    controller.suspended = NO;
    NSUInteger direct = [controller showNotificationWithBundle:@"example.chat" appName:@"A" title:@"T" message:@"M" avatar:portrait];
    check(direct < IKFlyTokenBase && [controller isCurrentNotificationToken:direct], "direct island presentations preserve the actual route in the token");
    [controller dismissNotification];
    controller.orientation = UIInterfaceOrientationPortrait;
    check([@{@"liquidGlass":@YES, @"defaultMusicView":@0, @"placement":@0,
             @"lyricBaseColorMode":@2, @"lyricBaseColor":@"#EC9842", @"lyricFontStyle":@2,
             @"artistColorMode":@2, @"artistColor":@"#3899AB"} writeToFile:IKPrefsPath atomically:YES],
          "prepare the music style cycle");
    [prefs reload];
    [IKMusicCenter.shared h_setTitle:@"Fixture" artist:@"Artist" album:@"Album" duration:185 playing:YES];
    [controller refresh];
    IKIslandView *island = [controller valueForKey:@"island"];
    UIPanGestureRecognizer *pan = nil;
    for (UIGestureRecognizer *recognizer in island.gestureRecognizers)
        if ([recognizer isKindOfClass:UIPanGestureRecognizer.class]) pan = (id)recognizer;
    UITouch *touch = [UITouch new];
    check(pan.minimumNumberOfTouches == 1 && pan.maximumNumberOfTouches == 1 &&
          ![pan.delegate gestureRecognizer:pan shouldReceiveTouch:touch], "notification drag takes one finger and declines music touches");
    IKTestPan *event = [IKTestPan new];
    BOOL (^touchDown)(void) = ^{ return [pan.delegate gestureRecognizer:pan shouldReceiveTouch:touch]; };
    void (^drag)(UIGestureRecognizerState, CGFloat, CGFloat) = ^(UIGestureRecognizerState state, CGFloat y, CGFloat vy) {
        event.testState = state;
        event.movement = CGPointMake(0, y);
        event.speed = CGPointMake(0, vy);
        [controller pannedNotification:event];
    };
    void (^settle)(void) = ^{
        UIViewPropertyAnimator *animator = [controller valueForKey:@"notificationAnimator"];
        if (animator.state == UIViewAnimatingStateActive) {
            [animator stopAnimation:NO];
            [animator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
        }
    };
    check(island.state == IKStateLyric, "start playback in lyrics view");
    check(island.lyricFontStyle == 2 && prefs.lyricBaseColorMode == 2 && [island.lyricBaseColor isEqual:prefs.lyricBaseColor],
          "persisted unsung color and face reach the shipping controller");
    // Drive the production controller and read the actual highlighter at a fixed playhead.
    [IKMusicCenter.shared setValue:@NO forKey:@"isPlaying"]; // harness clock is 60 when paused
    // The first appearance is animated; measure at the normal expanded geometry.
    [island cancelGlassMorph];
    island.frame = CGRectMake(35, 8, 360, 96);
    [island endFollowingShell];
    [island layoutIfNeeded];
    island.lyricColor = UIColor.systemGreenColor;
    island.lyricEffect = 1;
    island.lyricLines = 2;
    [controller refreshLyricText];
    check([[[island valueForKey:@"row1"] valueForKey:@"text"] isEqual:@"Fixture"] &&
          [[[island valueForKey:@"row2"] valueForKey:@"text"] isEqual:@"Artist"],
          "instrumental track shows both title and artist before the first lyric");
    check([island.artistColor isEqual:prefs.artistColor] && [[island valueForKeyPath:@"row2.baseLabel.textColor"] isEqual:prefs.artistColor],
          "custom singer ink reaches the actual two-line metadata");
    for (NSNumber *lines in @[@1, @2]) {
        island.lyricLines = lines.integerValue;
        id row = [island valueForKey:lines.integerValue == 1 ? @"row1" : @"row2"];
        [IKMusicCenter.shared setValue:nil forKey:@"reportedLyricCue"];
        [IKMusicCenter.shared setValue:@NO forKey:@"inBriefLyricGap"];
        [controller refreshLyricText];
        check([[row valueForKey:@"text"] isEqual:lines.integerValue == 1 ? @"Fixture · Artist" : @"Artist"] &&
              ![[row valueForKey:@"fill"] boolValue], "track metadata is visible and has no lyric fill");
        if (lines.integerValue == 1) {
            NSAttributedString *label = [island valueForKeyPath:@"row1.baseLabel.attributedText"];
            check([[label attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:island.titleColor] &&
                  [[label attribute:NSForegroundColorAttributeName atIndex:label.length-1 effectiveRange:NULL] isEqual:prefs.artistColor],
                  "a single metadata row assigns separate title and singer inks");
        }
        [IKMusicCenter.shared setValue:@{@"text":@"下一句", @"start":@60, @"duration":@4} forKey:@"reportedLyricCue"];
        [controller refreshLyricText];
        [island layoutIfNeeded];
        if (lines.integerValue == 2) {
            NSAttributedString *label = [island valueForKeyPath:@"row1.baseLabel.attributedText"];
            check([label.string isEqual:@"Fixture · Artist"] &&
                  [[label attribute:NSForegroundColorAttributeName atIndex:label.length-1 effectiveRange:NULL] isEqual:prefs.artistColor],
                  "timed and reported lyrics show the singer in the existing heading");
        }
        [row layoutIfNeeded];
        CALayer *mask = [row valueForKey:@"fillMask"];
        if (!mask || mask.transform.m11 >= 0.02) NSLog(@"fill at onset: rows=%@ frame=%@ duration=%@ width=%@ scale=%.3f",
            lines, NSStringFromCGRect([row frame]), [row valueForKey:@"duration"], [row valueForKey:@"textWidth"], mask.transform.m11);
        check([[row valueForKey:@"text"] isEqual:@"下一句"] && mask && mask.transform.m11 < 0.02,
              "new current-only lyric starts unfilled through the controller");
        [IKMusicCenter.shared setValue:@{@"text":@"下一句", @"start":@58, @"duration":@4} forKey:@"reportedLyricCue"];
        [controller refreshLyricText];
        check(fabs(mask.transform.m11 - 0.5) < 0.02, "halfway through an estimated line the mask covers half its width");
        [IKMusicCenter.shared setValue:nil forKey:@"reportedLyricCue"];
        [IKMusicCenter.shared setValue:@YES forKey:@"inBriefLyricGap"];
        [controller refreshLyricText];
        check([[row valueForKey:@"text"] isEqual:lines.integerValue == 1 ? @"Fixture · Artist" : @"Artist"],
              "when neither a timed, upcoming nor held cue exists the island displays track metadata");
    }
    [IKMusicCenter.shared setValue:@NO forKey:@"inBriefLyricGap"];
    [IKMusicCenter.shared setValue:@YES forKey:@"isPlaying"];
    island.frame = CGRectMake(60, 45, 240, 54);
    island.alpha = 1;
    [island layoutIfNeeded];
    for (NSValue *v in @[[NSValue valueWithCGPoint:CGPointMake(180, 72)], [NSValue valueWithCGPoint:CGPointMake(58, 72)],
                          [NSValue valueWithCGPoint:CGPointMake(301, 72)], [NSValue valueWithCGPoint:CGPointMake(180, 44)]]) {
        check([controller touchTargetAtPoint:v.CGPointValue fromView:root] == island, "visible glass and finger margin target the gesture owner");
    }
    check(![controller touchTargetAtPoint:CGPointMake(25, 80) fromView:root], "outside the visible shell passes through");
    for (NSNumber *expected in @[@(IKStateLyricHang), @(IKStateMusicCompact), @(IKStateLyric)]) {
        [controller tapped:nil];
        if (expected.integerValue == IKStateLyricHang) {
            [island layoutIfNeeded];
            UIView *row = [island valueForKey:@"row1"];
            check(!row.hidden && [[row valueForKey:@"text"] isEqual:@"Fixture · Artist"],
                  "hanging lyrics display the track on their visible row during an instrumental");
        }
        check(island.state == expected.integerValue && [[controller valueForKey:@"shownState"] integerValue] == island.state &&
              CGRectEqualToRect([[island valueForKey:@"dropTarget"] CGRectValue], [[controller valueForKey:@"targetFrame"] CGRectValue]) &&
              ([[island valueForKey:@"dropMoving"] boolValue] || CGRectEqualToRect(island.frame, [[controller valueForKey:@"targetFrame"] CGRectValue])),
              "tap handler selects the droplet transition across all three music styles");
    }
    [controller showNotificationWithBundle:@"example.chat" appName:@"App" title:@"Sender" message:@"Message" avatar:portrait];
    check(![[island valueForKey:@"dropMoving"] boolValue], "notification preempts an active music morph");
    installSystemFrames(@[]);
    check([@{@"liquidGlass":@YES, @"placement":@1, @"cutoutWidth":@132, @"cutoutHeight":@38,
             @"coverOffsetY":@2, @"coverExtraWidth":@80} writeToFile:IKPrefsPath atomically:YES], "configure a calibrated cutout");
    [prefs reload];
    [controller refresh];
    CGRect calibrated = CGRectMake((root.bounds.size.width - 132) / 2, prefs.islandTop + 2, 132, 38);
    check(island.coversCutout && CGRectEqualToRect(island.nativeIslandFrame, calibrated),
          "missing system coordinates use the physical cutout without the wider cover margin");
    check(!island.hasNativeActivity, "missing activity data never paints the physical cutout");
    NSDictionary *layouts = @{@"lyric":@{@"x":@7, @"y":@60, @"width":@(-24), @"height":@19},
                              @"hang":@{@"x":@(-4), @"height":@5}, @"compact":@{@"y":@12},
                              @"notification":@{@"x":@(-3), @"width":@30}};
    installSystemFrames(@[[NSValue valueWithCGRect:calibrated]]);
    for (NSNumber *placement in @[@0, @1]) {
        NSMutableDictionary *settings = [@{@"liquidGlass":@YES, @"placement":placement} mutableCopy];
        [settings writeToFile:IKPrefsPath atomically:YES]; [prefs reload];
        NSArray *states = @[@(IKStateLyric), @(IKStateLyricHang), @(IKStateMusicCompact), @(IKStateNotif), @(IKStateRecord)];
        NSMutableArray *bases = [NSMutableArray array];
        for (NSNumber *state in states)
            [bases addObject:[NSValue valueWithCGRect:[controller frameForState:state.integerValue musicOn:YES]]];
        settings[@"capsuleLayouts"] = layouts;
        [settings writeToFile:IKPrefsPath atomically:YES]; [prefs reload];
        CGFloat dx[] = {7, -4, 0, -3, 0}, dy[] = {60, 0, 12, 0, 0};
        CGFloat dw[] = {-24, 0, 0, 30, 0}, dh[] = {19, 5, 0, 0, 0};
        for (NSUInteger i = 0; i < states.count; i++) {
            CGRect base = [bases[i] CGRectValue], f = [controller frameForState:[states[i] integerValue] musicOn:YES];
            CGRect expected = CGRectMake(CGRectGetMidX(base) + dx[i] - (base.size.width + dw[i]) / 2,
                                         base.origin.y + dy[i], base.size.width + dw[i], base.size.height + dh[i]);
            BOOL matches = fabs(f.origin.x - expected.origin.x) < 0.001 && fabs(f.origin.y - expected.origin.y) < 0.001 &&
                           fabs(f.size.width - expected.size.width) < 0.001 && fabs(f.size.height - expected.size.height) < 0.001;
            if (!matches) NSLog(@"placement %@ state %@ expected %@ received %@", placement, states[i],
                                NSStringFromCGRect(expected), NSStringFromCGRect(f));
            check(matches, "each portrait style applies its own size and position in both placements");
        }
    }
    NSArray *keys = @[@"lyric", @"hang", @"compact", @"notification"];
    NSArray *states = @[@(IKStateLyric), @(IKStateLyricHang), @(IKStateMusicCompact), @(IKStateNotif)];
    for (NSUInteger i = 0; i < keys.count; i++) {
        NSMutableDictionary *settings = [@{@"placement":@0} mutableCopy];
        [settings writeToFile:IKPrefsPath atomically:YES]; [prefs reload];
        CGRect base = [controller frameForState:[states[i] integerValue] musicOn:YES];
        for (NSString *edge in @[@"top", @"bottom", @"left", @"right"]) {
            settings[@"capsuleLayouts"] = @{keys[i]:@{edge:@8}};
            [settings writeToFile:IKPrefsPath atomically:YES]; [prefs reload];
            CGRect f = [controller frameForState:[states[i] integerValue] musicOn:YES];
            check(CGRectGetMinX(f) == CGRectGetMinX(base) - ([edge isEqual:@"left"] ? 8 : 0) &&
                  CGRectGetMaxX(f) == CGRectGetMaxX(base) + ([edge isEqual:@"right"] ? 8 : 0) &&
                  CGRectGetMinY(f) == CGRectGetMinY(base) - ([edge isEqual:@"top"] ? 8 : 0) &&
                  CGRectGetMaxY(f) == CGRectGetMaxY(base) + ([edge isEqual:@"bottom"] ? 8 : 0),
                  "one edge moves and the other three stay fixed");
        }
    }
    [@{@"placement":@0, @"capsuleLayouts":@{@"compact":@{@"left":@(-80)}, @"lyric":@{@"right":@80}}} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    CGRect small = [controller frameForState:IKStateMusicCompact musicOn:YES];
    CGRect wide = [controller frameForState:IKStateLyric musicOn:YES];
    check(small.size.width == 64 && CGRectGetMaxX(small) == (root.bounds.size.width + 84) / 2,
          "a left-edge shrink reaching minimum width preserves the right edge");
    check(CGRectGetMinX(wide) == (root.bounds.size.width - 360) / 2 && CGRectGetMaxX(wide) == root.bounds.size.width,
          "a right-edge expansion stops at the screen without moving the left edge");
    CGRect native = CGRectMake(100, prefs.islandTop, 230, prefs.cutoutHeight);
    installSystemFrames(@[[NSValue valueWithCGRect:native]]);
    [@{@"placement":@1, @"capsuleLayouts":@{@"compact":@{@"left":@(-72), @"right":@(-72), @"x":@65}}} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    CGRect covered = [controller frameForState:IKStateMusicCompact musicOn:YES];
    check(CGRectGetMinX(covered) <= CGRectGetMinX(native) && CGRectGetMaxX(covered) >= CGRectGetMaxX(native),
          "narrowing or shifting a fitted compact capsule preserves both native edges");
    [@{@"placement":@1, @"capsuleLayouts":@{@"notification":@{@"x":@120, @"y":@120, @"left":@(-80), @"right":@(-80)}}}
        writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    CGRect shifted = [controller frameForState:IKStateNotif musicOn:YES];
    check(CGRectContainsRect(shifted, native) && CGRectGetMaxY(shifted) >= CGRectGetMaxY(native) + 51,
          "a shifted and narrowed notification still covers the island and fits both text rows");
    for (NSNumber *y in @[@(-120), @0, @120]) {
        [@{@"placement":@1, @"capsuleLayouts":@{@"notification":@{@"top":@(-80), @"bottom":@(-80), @"y":y}}}
            writeToFile:IKPrefsPath atomically:YES];
        [prefs reload];
        CGRect f = [controller frameForState:IKStateNotif musicOn:NO];
        check(CGRectContainsRect(f, native) && CGRectGetMaxY(f) >= CGRectGetMaxY(native) + 51,
              "both travel limits keep the covered notification and its two lines on screen");
    }
    // Force the automatic layout above the viewport; even the first edit uses the same clamp.
    CGRect start = CGRectZero;
    for (NSNumber *dx in @[@0, @1]) {
        [@{@"placement":@1, @"coverExtraHeight":@16, @"islandTop":@4,
           @"capsuleLayouts":@{@"notification":@{@"x":dx}}} writeToFile:IKPrefsPath atomically:YES];
        [prefs reload];
        CGRect f = [controller frameForState:IKStateNotif musicOn:NO];
        check(CGRectGetMinY(f) == 0, "cover uses the viewport at zero adjustment and at first edit");
        if (dx.intValue == 0) start = f;
        else check(fabs(f.origin.x - start.origin.x) <= 1 && CGSizeEqualToSize(f.size, start.size), "first 1pt move is continuous");
    }
    [@{@"placement":@0, @"capsuleLayouts":@{@"notification":@{@"top":@(-80), @"bottom":@(-80), @"left":@(-80), @"right":@(-80)}}}
        writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    CGRect shrunk = [controller frameForState:IKStateNotif musicOn:YES];
    check(shrunk.size.width == 200 && shrunk.size.height == 44, "minimum HUD notification below the island");
    [@{@"notifApps":@[@"example.chat"]} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Dismissed" message:@"Body" avatar:portrait
                           avatarIsSender:YES awaitingPortrait:NO bulletinID:@"dismissed"];
    [controller dismissNotification];
    NSInteger originalState = [[controller valueForKey:@"shownState"] integerValue];
    NSUInteger firstSwipe = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"A" message:@"First" avatar:portrait];
    check(touchDown(), "first live delivery accepts a touch");
    event.speed = CGPointMake(160, -20);
    check(![pan.delegate gestureRecognizerShouldBegin:event], "sideways movement does not begin dismissal");
    event.speed = CGPointMake(0, 120);
    check(![pan.delegate gestureRecognizerShouldBegin:event], "downward movement does not begin dismissal");
    event.speed = CGPointMake(8, -80);
    check([pan.delegate gestureRecognizerShouldBegin:event], "predominantly upward movement begins dismissal");
    event.movement = CGPointMake(0, -9);
    event.speed = CGPointZero;
    check([pan.delegate gestureRecognizerShouldBegin:event], "a slow upward drag can begin even at zero instantaneous speed");
    UIView *host = island.superview;
    drag(UIGestureRecognizerStateBegan, -3, -60);
    drag(UIGestureRecognizerStateChanged, -12, -60);
    check(fabs(host.transform.ty + 12) < 0.01 && host.alpha < 1 &&
          [[controller valueForKey:@"miniHolder"] superview] == host, "the capsule and satellite follow the same finger displacement");
    NSUInteger replacement = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"B" message:@"Second" avatar:portrait];
    drag(UIGestureRecognizerStateEnded, -45, -400);
    [controller expireNotification:firstSwipe];
    check([controller isCurrentNotificationToken:replacement] && host.transform.ty == 0 && host.alpha == 1,
          "replacement presents at rest and ignores the prior gesture and timeout");
    check(touchDown(), "replacement accepts its own gesture");
    drag(UIGestureRecognizerStateBegan, -3, -80);
    drag(UIGestureRecognizerStateEnded, -8, -15);
    check([controller isCurrentNotificationToken:replacement] && touchDown(), "a short release returns and allows a second touch");
    settle();
    check(host.transform.ty == 0 && host.alpha == 1 && [pan.delegate gestureRecognizerShouldBegin:event],
          "a return finishing between the second touch-down and recognition keeps that gesture armed");
    drag(UIGestureRecognizerStateBegan, -3, -90);
    drag(UIGestureRecognizerStateChanged, -20, -90);
    drag(UIGestureRecognizerStateCancelled, -20, -90);
    settle();
    check([controller isCurrentNotificationToken:replacement] && host.transform.ty == 0, "cancellation springs to rest");
    touchDown();
    drag(UIGestureRecognizerStateBegan, -5, -90);
    controller.orientation = UIInterfaceOrientationLandscapeLeft;
    drag(UIGestureRecognizerStateEnded, -40, -400);
    check([controller isCurrentNotificationToken:replacement] && !touchDown() && host.transform.ty == 0,
          "rotation cancels the drag and denies new landscape drags");
    controller.orientation = UIInterfaceOrientationPortrait;
    touchDown();
    drag(UIGestureRecognizerStateBegan, -4, -100);
    drag(UIGestureRecognizerStateEnded, -8, -400);
    settle();
    check(![controller isCurrentNotificationToken:replacement] && ![controller updateNotificationImage:portrait isSender:YES token:replacement] &&
          [[controller valueForKey:@"shownState"] integerValue] == originalState, "upward dismissal restores the prior state and rejects late images");
    for (NSNumber *expire in @[@NO, @YES]) {
        NSUInteger delivery = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"C" message:@"Third" avatar:portrait];
        touchDown();
        drag(UIGestureRecognizerStateBegan, -4, -50);
        if (expire.boolValue) {
            [controller expireNotification:delivery];
            check([controller isCurrentNotificationToken:delivery], "expiry during a drag waits for release");
        }
        drag(UIGestureRecognizerStateEnded, expire.boolValue ? -4 : -38, 0);
        settle();
        check(![controller isCurrentNotificationToken:delivery] && host.transform.ty == 0 && host.alpha == 1,
              "both a slow long drag and releasing an expired banner restore playback");
    }
    [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"D" message:@"Leaving" avatar:portrait];
    touchDown();
    drag(UIGestureRecognizerStateBegan, -4, -80);
    drag(UIGestureRecognizerStateEnded, -35, -300);
    UIViewPropertyAnimator *leaving = [controller valueForKey:@"notificationAnimator"];
    check(leaving != nil && !touchDown(), "a committed dismissal is in flight and ignores a second gesture");
    NSUInteger arrived = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"E" message:@"Incoming" avatar:portrait];
    check(leaving.state != UIViewAnimatingStateActive && [controller isCurrentNotificationToken:arrived] &&
          host.transform.ty == 0 && host.alpha == 1, "an arriving banner cancels the old exit and appears at its own resting position");
    [controller dismissNotification];
    [controller setNotificationPreviewForDuration:8];
    check([[controller valueForKey:@"shownState"] integerValue] == IKStateNotif &&
          [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"测试消息"],
          "enabling the live preview presents a test notification on the HUD");
    NSTimer *beforeRenewal = [controller valueForKey:@"notificationPreviewLease"];
    [controller setNotificationPreviewForDuration:7];
    check(beforeRenewal == [controller valueForKey:@"notificationPreviewLease"] && beforeRenewal.fireDate.timeIntervalSinceNow > 6,
          "a live preview renewal only extends its existing timer");
    UIImage *sampleImage = [island valueForKeyPath:@"iconView.image"];
    check(sampleImage != nil, "test sender has a visible image");
    for (NSNumber *placement in @[@0, @1]) {
        for (NSNumber *side in @[@0, @12]) {
            [@{@"placement":placement, @"notifApps":@[@"example.chat"], @"capsuleLayouts":@{@"notification":@{@"right":side, @"bottom":@20, @"y":@8}}}
                writeToFile:IKPrefsPath atomically:YES];
            [prefs reload];
            [controller refresh];
            check([[controller valueForKey:@"shownState"] integerValue] == IKStateNotif &&
                  CGRectEqualToRect([[controller valueForKey:@"targetFrame"] CGRectValue], [controller frameForState:IKStateNotif musicOn:YES]) &&
                  [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"测试消息"] &&
                  [[island valueForKeyPath:@"row2.baseLabel.text"] isEqual:@"拖动滑杆，查看通知的位置和大小。"] && [island valueForKeyPath:@"iconView.image"] == sampleImage,
                  "slider changes resize the notification in the attached HUD");
        }
    }
    CGRect editedFrame = [[controller valueForKey:@"targetFrame"] CGRectValue];
    CGRect actualFrame = island.frame;
    BOOL atTarget = fabs(actualFrame.origin.x - editedFrame.origin.x) < 0.001 && fabs(actualFrame.origin.y - editedFrame.origin.y) < 0.001 &&
        fabs(actualFrame.size.width - editedFrame.size.width) < 0.001 && fabs(actualFrame.size.height - editedFrame.size.height) < 0.001;
    if (!atTarget) NSLog(@"edited %@ actual %@", NSStringFromCGRect(editedFrame), NSStringFromCGRect(actualFrame));
    check(atTarget, "the actual HUD frame settles to subpixel precision while editing");
    check(![controller touchTargetAtPoint:island.center fromView:root], "pass preview touches to the editor below");
    check(!touchDown(), "the editor sample ignores notification drags");
    NSUInteger actual = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Actual"
                                                        message:@"Delivered" avatar:portrait avatarIsSender:YES awaitingPortrait:NO bulletinID:@"second"];
    [controller setNotificationPreviewForDuration:8];
    check([controller isCurrentNotificationToken:actual] && [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"Actual"],
          "a real notification owns its content and token during preview");
    check([controller touchTargetAtPoint:island.center fromView:root] == island,
          "live delivery remains tappable and long-pressable in the editor");
    [controller expireNotification:actual];
    check([[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"测试消息"] &&
          ![controller updateNotificationImage:portrait isSender:YES token:actual] &&
          [island valueForKeyPath:@"iconView.image"] == sampleImage, "test sample resumes with its own icon, ignoring late delivery images");
    [[controller valueForKey:@"notificationPreviewLease"] fire];
    check([[controller valueForKey:@"shownState"] integerValue] == originalState, "an expired editor restores playback");
    [@{@"notifApps":@[], @"notif":@NO} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    [controller setNotificationPreviewForDuration:8];
    check([[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"测试消息"] && island.state == IKStateNotif,
          "editing needs no authorized application or recent message");
    [controller setPreviewScreenLocked:YES]; [controller setNotificationPreviewForDuration:8]; [controller setPreviewScreenLocked:NO];
    check([[controller valueForKey:@"shownState"] integerValue] == originalState, "locking revokes the editor lease");
    [controller setNotificationPreviewForDuration:8];
    NSUInteger live = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Live" message:@"Actual message" avatar:portrait
                                              avatarIsSender:YES awaitingPortrait:NO bulletinID:@"live"];
    [controller setNotificationPreviewForDuration:0];
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"other" fromSingleFeed:NO];
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"live" fromSingleFeed:YES];
    check([controller isCurrentNotificationToken:live], "leaving editor or a feed leaves the live delivery intact");
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"live" fromSingleFeed:NO];
    check(![controller isCurrentNotificationToken:live] && [[controller valueForKey:@"shownState"] integerValue] == originalState,
          "withdraw the matching live delivery");
    verifyCodeNotifications(controller, island, portrait);
    printf("HUD appearance integration: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
