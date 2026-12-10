#import "IKController.h"
#import "IKIslandView.h"
#import "IKCoverLayout.h"
#import "IKPrefs.h"
#import "IKMusicCenter.h"
#import "IKNotificationSource.h"
#import "IKForegroundCopy.h"
#import <objc/message.h>
#include <dlfcn.h>

#pragma mark - 系统岛的实际位置

// SpringBoardServices 里的私有类：把系统岛各部分此刻的位置推给观察者。
// 系统自己的辅助功能界面（AccessibilityUIService 的 AXUIDisplayManager）就是这样跟踪系统岛的。
// 连接需要权限 com.apple.springboard.system-component-layout-monitoring，没有的话 SpringBoard 会直接断开。
// iOS 16.6 和 18.7 的 SpringBoardServices 里都有下面这几个方法。
// （声明直接写在这里：Xcode 工程按文件引用找头文件，放进 headers/ 的新文件它找不到）
@protocol SBSSystemApertureLayoutMonitoring <NSObject>
// frames 里是 NSValue 包着的 CGRect，屏幕坐标（竖屏）。系统岛待机时只有一项，就是开孔那块
- (void)systemApertureLayoutDidChange:(NSArray *)frames;
@end

@interface SBSSystemApertureLayoutMonitor : NSObject
- (void)addObserver:(id<SBSSystemApertureLayoutMonitoring>)observer;
- (void)removeObserver:(id<SBSSystemApertureLayoutMonitoring>)observer;
- (void)invalidate;
@end

NSString *const IKSystemIslandDidChangeNotification = @"IKSystemIslandDidChangeNotification";

@interface IKSystemIslandMonitor () <SBSSystemApertureLayoutMonitoring>
@property (nonatomic, copy) NSArray<NSValue *> *frames;
@property (nonatomic, strong) SBSSystemApertureLayoutMonitor *monitor;
@end

@implementation IKSystemIslandMonitor

+ (instancetype)shared {
    static IKSystemIslandMonitor *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IKSystemIslandMonitor new]; });
    return s;
}

- (void)start {
    if (self.monitor) return;
    // 用类名取，不直接引用符号：系统里没有这个类时只是拿到 nil
    Class cls = NSClassFromString(@"SBSSystemApertureLayoutMonitor");
    if (!cls || ![cls instancesRespondToSelector:@selector(addObserver:)]) {
        [IKPrefs log:@"system island monitor: class unavailable, using worst-case widths"];
        return;
    }
    @try {
        self.monitor = [[cls alloc] init];
        [self.monitor addObserver:self];
        [IKPrefs log:@"system island monitor: started"];
    } @catch (NSException *e) {
        self.monitor = nil;
        [IKPrefs log:[NSString stringWithFormat:@"system island monitor: failed to start (%@)", e.name]];
    }
}

- (void)stop {
    if ([self.monitor respondsToSelector:@selector(removeObserver:)]) [self.monitor removeObserver:self];
    if ([self.monitor respondsToSelector:@selector(invalidate)]) [self.monitor invalidate];
    self.monitor = nil;
    self.frames = nil;
}

- (void)systemApertureLayoutDidChange:(NSArray *)frames {
    NSMutableArray<NSValue *> *rects = [NSMutableArray array];
    if ([frames isKindOfClass:[NSArray class]]) {
        for (id v in frames) {
            if (![v isKindOfClass:[NSValue class]]) continue;
            const char *type = [(NSValue *)v objCType];
            if (type && strcmp(type, @encode(CGRect)) == 0) [rects addObject:v];
        }
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.frames && [self.frames isEqualToArray:rects]) return;
        self.frames = rects;
        NSMutableString *line = [NSMutableString stringWithString:@"system island frames:"];
        for (NSValue *v in rects) [line appendFormat:@" %@", NSStringFromCGRect(v.CGRectValue)];
        [IKPrefs log:line];
        [[NSNotificationCenter defaultCenter] postNotificationName:IKSystemIslandDidChangeNotification object:self];
    });
}

@end

#pragma mark - 控制器

// Match only the preview delivered for a selected messaging or mail app.
static BOOL IKCodeNotificationSource(NSString *bundle) {
    return bundle.length && [IKBeadSourceIDs() containsObject:bundle.lowercaseString];
}

static NSString *IKCodeInPreview(NSString *title, NSString *subject, NSString *body) {
    static NSRegularExpression *pattern, *nextListedCode;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *cue = @"(?:(?:本次)?(?:(?:登录|登入|登錄|注册|註冊|短信|簡訊|动态|動態|交易|支付)的?){0,2}"
                         "(?:验证码|驗證碼|校验码|校驗碼|动态码|動態碼|动态口令|動態口令|登录码|登入碼)|"
                         "\\b(?:verification code|security code|login code|sign[- ]in code|authentication code|"
                         "one[- ]time (?:code|password|passcode|PIN)|confirmation code|Apple ID code|2FA code|your code|OTP(?: code)?)\\b)";
        // Width folding also turns ， into a comma. It can separate a code
        // from its expiry, even when the very next character is a digit.
        NSString *token = @"(?<![A-Za-z0-9*•●…-])(?<![0-9][./])(?:G-)?"
                           "([0-9]{3}[ -][0-9]{3}|(?=[A-Za-z0-9]{0,7}[0-9])[A-Za-z0-9]{4,8})"
                           "(?![A-Za-z0-9*•●…-]|[./][0-9])";
        NSString *introducesCue = @"(?:[是为為][您你]?的?\\h{0,4}|is\\h+(?:(?:your|the)\\h+)?(?:[A-Za-z]+\\h+){0,2})";
        NSString *expression = [NSString stringWithFormat:
            @"%@\\s{0,8}(?:为|是|為|is)?[\\s:：=【(\\[]{0,12}%@|%@\\h{0,8}%@%@", cue, token, token, introducesCue, cue];
        pattern = [NSRegularExpression regularExpressionWithPattern:expression options:NSRegularExpressionCaseInsensitive error:nil];
        // A second bare token in the same list shares the cue. A duration
        // such as "1200秒" has a unit after its number, not a list boundary.
        NSString *listItem = [NSString stringWithFormat:@"\\h*[,、]\\h*%@(?=\\h*(?:\\z|[\\r\\n,、.;!?。；！？]))", token];
        nextListedCode = [NSRegularExpression regularExpressionWithPattern:listItem options:NSRegularExpressionCaseInsensitive error:nil];
    });
    NSMutableArray *fields = [NSMutableArray array];
    for (NSString *field in @[title ?: @"", subject ?: @"", body ?: @""]) {
        if (!field.length) continue;
        // A preview is short. Skip unusually long fields instead of cutting a token in half.
        if (field.length <= 4096) [fields addObject:field];
    }
    NSString *preview = [[fields componentsJoinedByString:@"\n"] stringByFoldingWithOptions:NSWidthInsensitiveSearch locale:nil];
    NSString *code = nil;
    for (NSTextCheckingResult *match in [pattern matchesInString:preview options:0 range:NSMakeRange(0, preview.length)]) {
        NSRange range = [match rangeAtIndex:1];
        if (range.location == NSNotFound) range = [match rangeAtIndex:2];
        while (range.location != NSNotFound) {
            NSString *value = [preview substringWithRange:range];
            value = [[value componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" -"]] componentsJoinedByString:@""];
            if (code && ![code isEqual:value]) return nil;
            code = value;
            NSUInteger end = NSMaxRange(range);
            NSTextCheckingResult *next = [nextListedCode firstMatchInString:preview options:NSMatchingAnchored
                                                                     range:NSMakeRange(end, preview.length - end)];
            if (!next) break;
            range = [next rangeAtIndex:1];
        }
    }
    return code;
}

@interface IKPortraitDelivery : NSObject
@property (nonatomic, copy) NSString *bundle, *bulletinID, *appName, *title, *message;
@property (nonatomic, strong) UIImage *image;
@property (nonatomic) BOOL sender;
@property (nonatomic) NSUInteger token;
@end
@implementation IKPortraitDelivery
@end

static BOOL IKOpenNotificationApp(NSString *bundle) {
    if (!bundle.length) return NO;
    Class cls = NSClassFromString(@"LSApplicationWorkspace");
    SEL shared = NSSelectorFromString(@"defaultWorkspace"), open = NSSelectorFromString(@"openApplicationWithBundleID:");
    if (![cls respondsToSelector:shared]) return NO;
    id workspace = ((id (*)(id, SEL))objc_msgSend)(cls, shared);
    return [workspace respondsToSelector:open] && ((BOOL (*)(id, SEL, id))objc_msgSend)(workspace, open, bundle);
}

@interface IKBeadDelivery : NSObject
@property (nonatomic, copy) NSString *code, *bundle, *bulletinID;
@property (nonatomic, copy) NSString *returnBundle;
@property (nonatomic) NSUInteger token;
@property (nonatomic) BOOL copyTest;
@property (nonatomic) uint64_t challenge;
@property (nonatomic) BOOL foregroundOnTap, openingForCopy;
@end
@implementation IKBeadDelivery
- (BOOL)matchesBundle:(NSString *)bundle bulletin:(NSString *)identifier {
    return [self.bundle isEqual:bundle] && [self.bulletinID isEqual:identifier];
}
@end

@interface IKController () <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *container;
@property (nonatomic, strong) NSTimer *notificationPreviewLease;
@property (nonatomic, strong) IKPortraitDelivery *liveNotification, *testNotification;
@property (nonatomic, strong) IKCodeBeadsView *beads;
@property (nonatomic, strong) IKBeadDelivery *beadDelivery, *pendingBeads;
@property (nonatomic, strong) UIView *portraitHost;
@property (nonatomic, strong) UIViewPropertyAnimator *notificationAnimator;
@property (nonatomic) NSUInteger notificationTouchToken, notificationDragToken;
@property (nonatomic) CGFloat notificationDragOrigin;
@property (nonatomic) BOOL notificationExiting, notificationExpiryPending;
@property (nonatomic, weak) UIGestureRecognizer *feedbackPress;
@property (nonatomic, weak) IKPortraitDelivery *displayedNotification;
@property (nonatomic) BOOL previewScreenLocked;
@property (nonatomic) BOOL previewHasNotification;
@property (nonatomic, strong) IKIslandView *island;
@property (nonatomic, strong) IKCoverView *miniCover;   // 听歌时来通知：封面缩成旁边的小圆
@property (nonatomic, strong) UIView *miniHolder;
@property (nonatomic, strong) IKGlassSurface *miniGlass;

@property (nonatomic, readonly) BOOL notifActive;
@property (nonatomic) NSUInteger notifToken;
@property (nonatomic, strong) IKFlyByStage *flyStage;                             // 横屏时飞过屏幕的消息
@property (nonatomic, strong) NSMapTable<NSNumber *, IKFlyByItem *> *flyItems;    // 编号 → 还在飞的那一条（弱引用）
@property (nonatomic) NSUInteger flyCount;

// 放歌时此刻用哪种样式（和 IKPrefs.musicStyle 同一套取值：0 歌词态、2 悬挂歌词、1 紧凑态）。
// 点按按 歌词态 → 悬挂歌词 → 紧凑态 循环，长按反向；默认样式改了就重置成默认样式
@property (nonatomic) NSInteger currentStyle;
// 录屏时点一下岛：在这个时刻之前把位置让给系统岛，好让用户点系统自己的录屏指示去停止录屏
@property (nonatomic) CFAbsoluteTime yieldUntil;
@property (nonatomic) CFAbsoluteTime pauseGraceUntil;   // 暂停后再显示几秒
@property (nonatomic) BOOL wasPlaying;

@property (nonatomic, strong) NSTimer *lyricTimer;
@property (nonatomic, strong) UIImage *colorSourceImage; // 已经取过主色的封面
@property (nonatomic, strong) UIColor *artworkColor;
@property (nonatomic) IKState shownState;
@property (nonatomic) NSInteger configuredStyle;        // 上次按哪种默认播放样式重置过 currentStyle

// 录屏：UIScreen.captured 变化时提示，录屏期间在岛上显示红点和时长
@property (nonatomic) BOOL screenRecording;
@property (nonatomic) CFAbsoluteTime recordingStartedAt;
@property (nonatomic, strong) NSTimer *recordTimer;
@property (nonatomic, strong) NSTimer *capturePoll;

// 过渡动画演示：出现 → 停留 → 收起，之后回到正常状态
@property (nonatomic) BOOL demoActive;
@property (nonatomic) BOOL demoRetracting;
@property (nonatomic) NSUInteger demoToken;
@property (nonatomic) CFAbsoluteTime demoStartedAt;
@property (nonatomic) BOOL outlineShown;                 // 正在显示校准描边
@property (nonatomic) NSUInteger transitionToken;        // 每开始一次过渡加一，用来作废上一次过渡的收尾
@property (nonatomic) CGRect targetFrame;
@property (nonatomic) BOOL targetShowsMini;
@property (nonatomic) BOOL hideInFlight;                 // 正在收起，还没隐藏
@property (nonatomic) double renderedLyricShift;
- (void)musicChanged;
- (void)update;
- (void)updateIsland;
- (void)playTransitionDemo;
- (void)previewBeadCopy:(uint64_t)challenge;
- (void)refreshNotificationPreviewLease;
- (CGRect)occupiedIslandForCode;
@property (nonatomic) NSUInteger previewReadRevision;
@property (nonatomic) BOOL readingPreviewLease;
@end

static void IKPrefsChanged(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef i) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[IKPrefs shared] reload];
        IKController *ctl = [IKController shared];
        [ctl musicChanged];
    });
}

static void IKDemoRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef i) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[IKController shared] playTransitionDemo];
    });
}

static void IKBeadTestRequested(CFNotificationCenterRef c, void *o, CFStringRef n, const void *obj, CFDictionaryRef i) {
    dispatch_async(dispatch_get_main_queue(), ^{ [IKController.shared previewBeadCopy:IKBeadTestNonce()]; });
}

static void IKNotificationPreviewRequested(CFNotificationCenterRef center, void *observer, CFStringRef name,
                                           const void *object, CFDictionaryRef info) {
    dispatch_async(dispatch_get_main_queue(), ^{ [IKController.shared refreshNotificationPreviewLease]; });
}

@implementation IKController

+ (instancetype)shared {
    static IKController *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [IKController new]; });
    return s;
}

- (void)refreshNotificationPreviewLease {
    NSUInteger revision = ++self.previewReadRevision;
    if (self.readingPreviewLease) return;
    self.readingPreviewLease = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSString *file = [IKPrefsPath.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"com.islandkit.notification-preview.plist"];
        NSNumber *expiry = [NSDictionary dictionaryWithContentsOfFile:file][@"expires"];
        dispatch_block_t apply = dispatch_block_create(0, ^{
            if (self.previewReadRevision == revision) {
                double remaining = [expiry isKindOfClass:NSNumber.class] ? expiry.doubleValue - NSDate.date.timeIntervalSince1970 : 0;
                [self setNotificationPreviewForDuration:remaining];
            }
            self.readingPreviewLease = NO;
            if (self.previewReadRevision != revision) [self refreshNotificationPreviewLease];
        });
        dispatch_async(dispatch_get_main_queue(), apply);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            if (dispatch_block_wait(apply, DISPATCH_TIME_NOW) != 0) {
                [IKPrefs log:@"NotificationEditor process=hud stage=main.applyPreview mainWaitMs>=2000"];
            }
        });
    });
}

- (void)setNotificationPreviewForDuration:(NSTimeInterval)remaining {
    BOOL active = !self.previewScreenLocked && remaining > 0 && remaining <= IKNotificationPreviewLeaseSeconds;
    if (active && self.notificationPreviewLease.fireDate.timeIntervalSinceNow > 0) {
        self.notificationPreviewLease.fireDate = [NSDate dateWithTimeIntervalSinceNow:remaining];
        return;
    }
    [self.notificationPreviewLease invalidate];
    self.notificationPreviewLease = nil;
    if (active) {
        NSTimer *lease = [NSTimer timerWithTimeInterval:remaining repeats:NO block:^(NSTimer *timer) {
            if (timer == self.notificationPreviewLease) [self setNotificationPreviewForDuration:0];
        }];
        self.notificationPreviewLease = lease;
        [NSRunLoop.mainRunLoop addTimer:lease forMode:NSRunLoopCommonModes];
    }
    [self update];
}

- (void)setPreviewScreenLocked:(BOOL)locked {
    _previewScreenLocked = locked;
    if (locked) {
        [self.flyStage removeAllItems];
        [self clearBeads];
        [self setNotificationPreviewForDuration:0];
    } else [self update];
}

- (BOOL)notifActive { return self.liveNotification != nil; }

- (IKPortraitDelivery *)testNotification {
    if (!_testNotification) {
        _testNotification = [IKPortraitDelivery new];
        _testNotification.appName = @"信息";
        _testNotification.title = @"测试消息";
        _testNotification.message = @"拖动滑杆，查看通知的位置和大小。";
        _testNotification.image = [[UIImage systemImageNamed:@"person.crop.circle.fill"]
                                   imageWithTintColor:UIColor.systemGreenColor renderingMode:UIImageRenderingModeAlwaysOriginal];
        _testNotification.sender = YES;
    }
    return _testNotification;
}

- (void)attachToContainerView:(UIView *)container {
    if (self.island) return;
    self.container = container;

    // Keep interactive translation independent of the capsule's own resize/press animations.
    self.portraitHost = [[UIView alloc] initWithFrame:container.bounds];
    self.portraitHost.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [container addSubview:self.portraitHost];
    self.island = [IKIslandView new];
    self.island.alpha = 0;
    [self.portraitHost addSubview:self.island];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped:)];
    UILongPressGestureRecognizer *longPress = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)];
    longPress.minimumPressDuration = 0.45;
    longPress.allowableMovement = 18;
    [tap requireGestureRecognizerToFail:longPress];
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pannedNotification:)];
    pan.maximumNumberOfTouches = 1;
    pan.delegate = self;
    [tap requireGestureRecognizerToFail:pan];
    [self.island addGestureRecognizer:pan];
    [self.island addGestureRecognizer:tap];
    [self.island addGestureRecognizer:longPress];
    // 只用来跟踪“手指按下 / 抬起”，给按压反馈；和上面两个手势同时识别，互不影响
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(pressChanged:)];
    press.minimumPressDuration = 0;
    press.allowableMovement = 60;
    press.cancelsTouchesInView = NO;
    press.delegate = self;
    self.feedbackPress = press;
    [self.island addGestureRecognizer:press];

    self.miniHolder = [UIView new];
    self.miniHolder.backgroundColor = [UIColor blackColor];
    self.miniHolder.alpha = 0;
    self.miniHolder.userInteractionEnabled = NO;
    self.miniCover = [IKCoverView new];
    [self.miniHolder addSubview:self.miniCover];
    [self.portraitHost addSubview:self.miniHolder];

    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(glassMaterialChanged:) name:IKGlassMaterialDidChange object:nil];
    [nc addObserver:self selector:@selector(musicChanged) name:IKMusicDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(update) name:UIDeviceOrientationDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(update) name:IKSystemIslandDidChangeNotification object:nil];
    [nc addObserver:self selector:@selector(screenCaptureChanged) name:UIScreenCapturedDidChangeNotification object:nil];
    [[UIDevice currentDevice] beginGeneratingDeviceOrientationNotifications];
    // 悬浮进程不是普通前台应用，录屏状态的通知不一定送得到，再每 1.5 秒自己看一次
    self.capturePoll = [NSTimer scheduledTimerWithTimeInterval:1.5 target:self selector:@selector(screenCaptureChanged)
                                                       userInfo:nil repeats:YES];
    self.screenRecording = [UIScreen mainScreen].isCaptured;
    if (self.screenRecording) self.recordingStartedAt = CFAbsoluteTimeGetCurrent();
    [IKPrefs log:[NSString stringWithFormat:@"screenCaptured=%d (launch)", self.screenRecording]];

    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKPrefsChanged,
                                    CFSTR(IKPrefsChangedDarwin), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKDemoRequested,
                                    CFSTR(IKDemoTransitionDarwin), NULL,
                                    CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKBeadTestRequested,
                                    CFSTR(IKBeadCopyTestDarwin), NULL, CFNotificationSuspensionBehaviorDeliverImmediately);

    for (NSString *name in @[@"com.islandkit.preview/notification", @"com.islandkit.preview/end"]) {
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), NULL, IKNotificationPreviewRequested,
                                        (__bridge CFStringRef)name, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }

    [[IKMusicCenter shared] start];
    [[IKNotificationSource shared] start];
    [[IKSystemIslandMonitor shared] start];
    [self update];
    [self refreshNotificationPreviewLease];
}

#pragma mark 音乐

- (void)glassMaterialChanged:(NSNotification *)note {
    IKGlassSurface *surface = note.object;
    NSString *mode = surface.materialStatus;
    if (surface.superview != self.island || !mode) return;
    BOOL sampled = [mode isEqual:@"surfaceResample"] || [mode isEqual:@"thermalSurface"] || [mode isEqual:@"displacementConfigured"];
    [IKPrefs log:[NSString stringWithFormat:@"glass material=%@%@%@", mode,
                  surface.fallbackReason ? [@" reason=" stringByAppendingString:surface.fallbackReason] : @"",
                  sampled ? @" parameters=readback visual=unverified" : @""]];
}

- (void)musicChanged {
    IKMusicCenter *m = [IKMusicCenter shared];

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (self.wasPlaying && !m.isPlaying) {
        self.pauseGraceUntil = now + 8;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self update];
        });
    }
    self.wasPlaying = m.isPlaying;

    [self update];
}

- (void)refreshLyricText {
    IKMusicCenter *m = [IKMusicCenter shared];
    NSString *song = IKLyricString(m.recording[@"title"],512) ?: m.title;
    NSString *artist = m.recording ? IKLyricString(m.recording[@"artist"], 512) : m.artist;
    BOOL timed = m.lyricsBridgeActive && m.bridgeLyric.length;
    NSDictionary *cue = timed ? nil : m.reportedLyricCue;
    NSArray<NSString *> *following = [m contextBeforeLyric:NO];
    NSArray<NSString *> *previous = IKPrefs.shared.showPastLyrics ? [m contextBeforeLyric:YES] : nil;
    BOOL preview = !timed && !cue && m.nextLyricLineNumber && following.count && ![m.recording[@"live"] boolValue];
    if (preview) {
        [self.island setLyricContextBefore:previous after:[following subarrayWithRange:NSMakeRange(1, following.count - 1)]
                                lineNumber:m.nextLyricLineNumber playSession:m.lyricTimelineID];
        [self.island setUpcomingLyric:following.firstObject title:m.bridgeTitle ?: song artist:artist];
        return;
    }
    if (!timed && !cue) {
        [self.island setTitle:song subtitle:artist playing:m.isPlaying];
        return;
    }
    [self.island setLyricContextBefore:previous after:following lineNumber:m.lyricLineNumber playSession:m.lyricTimelineID];
    double rate = m.playbackSpeed;
    double speed = rate > 0 ? rate : 1;
    double duration = timed ? m.bridgeLyricDuration : [cue[@"duration"] doubleValue];
    double elapsed = timed ? m.bridgeLyricElapsed : MAX(0, m.currentElapsed - [cue[@"start"] doubleValue]);
    NSArray *sourceWords = timed ? m.bridgeLyricWords : nil;
    NSMutableArray *words = sourceWords.count ? [NSMutableArray arrayWithCapacity:sourceWords.count] : nil;
    for (NSDictionary *w in sourceWords) {
        [words addObject:@{@"start":@([w[@"start"] doubleValue] / speed), @"end":@([w[@"end"] doubleValue] / speed),
                           @"location":w[@"location"], @"length":w[@"length"]}];
    }
    [self.island setLyric:(timed ? m.bridgeLyric : cue[@"text"]) ?: @"" title:m.bridgeTitle ?: song artist:artist
                    words:words lineDuration:duration / speed elapsed:elapsed / speed playing:m.isPlaying && rate > 0];
}

// 从封面里取一个醒目的主色，用于歌词和进度环
- (UIColor *)dominantColorOfImage:(UIImage *)image {
    if (!image.CGImage) return nil;
    const int N = 24;
    uint8_t px[N * N * 4];
    memset(px, 0, sizeof(px));
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, N, N, 8, N * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextDrawImage(ctx, CGRectMake(0, 0, N, N), image.CGImage);
    CGContextRelease(ctx);

    // 按色相分 12 档，按“鲜艳程度 × 亮度”加权，取分数最高的一档
    double score[12] = {0}, sr[12] = {0}, sg[12] = {0}, sb[12] = {0};
    for (int i = 0; i < N * N; i++) {
        CGFloat r = px[i * 4] / 255.0, g = px[i * 4 + 1] / 255.0, b = px[i * 4 + 2] / 255.0;
        CGFloat hue, sat, bri, al;
        if (![[UIColor colorWithRed:r green:g blue:b alpha:1] getHue:&hue saturation:&sat brightness:&bri alpha:&al]) continue;
        if (bri < 0.2 || sat < 0.25) continue;
        int bin = MIN(11, (int)(hue * 12));
        double w = sat * bri;
        score[bin] += w; sr[bin] += r * w; sg[bin] += g * w; sb[bin] += b * w;
    }
    int best = -1;
    for (int i = 0; i < 12; i++) if (score[i] > 0 && (best < 0 || score[i] > score[best])) best = i;
    if (best < 0) return [UIColor whiteColor]; // 黑白封面
    UIColor *avg = [UIColor colorWithRed:sr[best] / score[best] green:sg[best] / score[best] blue:sb[best] / score[best] alpha:1];
    // 黑底上要看得清：亮度和饱和度设下限
    CGFloat hue, sat, bri, al;
    [avg getHue:&hue saturation:&sat brightness:&bri alpha:&al];
    return [UIColor colorWithHue:hue saturation:MIN(1, MAX(sat, 0.45)) brightness:MAX(bri, 0.9) alpha:1];
}

- (UIColor *)colorForMode:(NSInteger)mode custom:(UIColor *)custom {
    IKPrefs *p = [IKPrefs shared];
    if (mode == 1) return self.artworkColor ?: p.accent;
    if (mode == 2) return custom ?: p.accent;
    if (mode == 3) return [UIColor whiteColor];
    return p.accent;
}

// 每 0.25 秒：推进歌词，更新进度环
- (void)tick {
    IKMusicCenter *m = [IKMusicCenter shared];
    [m advanceLyricsBridge];
    if ((self.island.state == IKStateLyric || self.island.state == IKStateLyricHang) && !self.demoActive) [self refreshLyricText];
    if (m.duration > 0) self.island.progress = [m currentElapsed] / m.duration;
    [self recordPlaybackView];
}

- (void)setLyricTimerRunning:(BOOL)run {
    if (run && !self.lyricTimer) {
        self.lyricTimer = [NSTimer scheduledTimerWithTimeInterval:0.25 target:self
                                                         selector:@selector(tick) userInfo:nil repeats:YES];
    } else if (!run && self.lyricTimer) {
        [self.lyricTimer invalidate];
        self.lyricTimer = nil;
    }
}

#pragma mark 通知

- (BOOL)acceptsBeadPreview:(NSString *)bundle {
    IKPrefs *p = IKPrefs.shared;
    return p.beadsEnabled && IKCodeNotificationSource(bundle) && [p.beadSources containsObject:bundle.lowercaseString] &&
        ((!self.suspended && [self isPortrait]) || UIInterfaceOrientationIsLandscape(self.orientation));
}

- (BOOL)canDisplayBeads:(IKBeadDelivery *)delivery {
    IKPrefs *p = IKPrefs.shared;
    if (!delivery || !self.container || !p.enabled || self.previewScreenLocked ||
        (p.beadHideCaptured && (self.screenRecording || UIScreen.mainScreen.isCaptured))) return NO;
    if (delivery.copyTest) return YES;
    return [self acceptsBeadPreview:delivery.bundle];
}

- (void)clearBeads {
    self.pendingBeads = nil;
    self.beadDelivery = nil;
    [self.beads clear];
    self.beads = nil;
}

- (void)refreshBeadGeometry {
    BOOL landscape = UIInterfaceOrientationIsLandscape(self.orientation);
    CGFloat reserved = self.beads.style >= IKCodeDisplayStyleEnvelope || self.beads.placement == IKCodePlacementTopCorner ? 112 : 64;
    self.flyStage.topInset = self.beads && landscape ? reserved : 0;
    if (!self.beads) return;
    CGFloat bottom = landscape ? 0 : CGRectGetMaxY([self cutoutRect]);
    CGFloat outlet = 0;
    if (!landscape && self.shownState != IKStateHidden && CGRectGetMaxY(self.targetFrame) >= bottom) {
        bottom = CGRectGetMaxY(self.targetFrame);
        outlet = CGRectGetMidX(self.targetFrame);
    }
    self.beads.occupiedIsland = landscape ? CGRectZero : [self occupiedIslandForCode];
    self.beads.islandBottom = bottom;
    self.beads.islandCenterX = outlet;
    [self.beads layoutInContainer:self.container orientation:self.orientation];
    [self.container bringSubviewToFront:self.beads];
}

- (uint64_t)currentCopyChallenge { return IKBeadTestNonce(); }

- (BOOL)canForwardCode:(IKBeadDelivery *)delivery {
    return delivery && self.beadDelivery == delivery && !self.pendingBeads && [self canDisplayBeads:delivery] &&
        self.beads.isAccessibilityElement && !self.beads.hidden &&
        (delivery.copyTest ? delivery.challenge == [self currentCopyChallenge] : IKPrefs.shared.beadTapCopy);
}

- (NSURL *)foregroundCopyDirectory { return IKForegroundCopyDirectory; }

- (void)sendCodeWhenActive:(IKBeadDelivery *)delivery deadline:(double)deadline {
    if (![self canForwardCode:delivery]) {
        delivery.openingForCopy = NO;
        if (delivery && self.beadDelivery == delivery) [self.beads retract];
        return;
    }
    BOOL sample = delivery.copyTest;
    NSURL *directory = [self foregroundCopyDirectory];
    __weak IKBeadDelivery *weakDelivery = delivery;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *result = IKSendCodeToForeground(directory, sample, ^NSString *{
            IKBeadDelivery *current = weakDelivery;
            return [self canForwardCode:current] && NSProcessInfo.processInfo.systemUptime < deadline ? current.code : nil;
        });
        dispatch_async(dispatch_get_main_queue(), ^{
            IKBeadDelivery *current = weakDelivery;
            if (![self canForwardCode:current]) {
                current.openingForCopy = NO;
                if (current && self.beadDelivery == current) [self.beads retract];
                return;
            }
            if ([result isEqualToString:@"waiting"] && NSProcessInfo.processInfo.systemUptime < deadline) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    [self sendCodeWhenActive:weakDelivery deadline:deadline];
                });
                return;
            }
            current.openingForCopy = NO;
            NSString *outcome = [result isEqualToString:@"waiting"] ? @"foregroundTimeout" : result;
            [IKPrefs log:[NSString stringWithFormat:@"code copy kind=%@ result=%@", sample ? @"sample" : @"live", outcome]];
            NSString *returnBundle = current.returnBundle;
            current.returnBundle = nil;
            if ([outcome isEqualToString:@"foregroundWritten"]) {
                [self.beads showCopyReceipt:sample ? @"请回设置粘贴" : @"前台已写入"];
                if (!sample && returnBundle && [[self frontmostAppForCodeCopy] isEqual:NSBundle.mainBundle.bundleIdentifier])
                    [self openAppForCodeCopy:returnBundle];
            } else {
                [self.beads offerForegroundCopy:@"前台写入未确认"];
            }
        });
    });
}

- (NSString *)frontmostAppForCodeCopy {
    CFStringRef (*copyIdentifier)(void) = dlsym(RTLD_DEFAULT, "SBSCopyFrontmostApplicationDisplayIdentifier");
    NSString *bundle = copyIdentifier ? CFBridgingRelease(copyIdentifier()) : nil;
    return [bundle isKindOfClass:NSString.class] && bundle.length && bundle.length <= 255 ? bundle : nil;
}

- (BOOL)openAppForCodeCopy:(NSString *)bundle {
    return IKOpenNotificationApp(bundle);
}

- (void)beginForegroundCopy:(IKBeadDelivery *)delivery {
    if (delivery.openingForCopy || ![self canForwardCode:delivery]) return;
    delivery.foregroundOnTap = YES;
    delivery.openingForCopy = YES;
    // A settings sample is already over the active recipient.
    if (!delivery.copyTest) {
        NSString *owner = NSBundle.mainBundle.bundleIdentifier;
        NSString *previous = [self frontmostAppForCodeCopy];
        delivery.returnBundle = nil;
        if (![previous isEqual:owner]) {
            if (![self openAppForCodeCopy:owner]) {
                delivery.openingForCopy = NO;
                [IKPrefs log:@"code copy kind=live result=foregroundOpenFailed"];
                [self.beads offerForegroundCopy:@"灵动岛未打开"];
                return;
            }
            if (![previous.lowercaseString isEqual:@"com.apple.springboard"]) delivery.returnBundle = previous;
        }
    }
    [self.beads showCopyInProgress];
    [self sendCodeWhenActive:delivery deadline:NSProcessInfo.processInfo.systemUptime + 6];
}

- (void)tapBeads {
    IKBeadDelivery *delivery = self.beadDelivery;
    if (![self canDisplayBeads:delivery]) { [self clearBeads]; [self update]; return; }
    IKPrefs *p = IKPrefs.shared;
    BOOL test = delivery.copyTest;
    if (delivery.openingForCopy) return;
    if (test && delivery.challenge != [self currentCopyChallenge]) { [self.beads retract]; return; }
    if (p.beadHaptics) [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    if (!test && !p.beadTapCopy) {
        [IKPrefs log:@"code copy kind=live result=disabled"];
        [self.beads retract];
        return;
    }
    BOOL mayUseForeground = !test || IKBeadSampleAllowsForeground(delivery.challenge);
    if (delivery.foregroundOnTap || (mayUseForeground && IKBeadUsesForeground(p.beadCopyInForeground, p.beadCopyVerified))) {
        [self beginForegroundCopy:delivery];
        return;
    }
    NSString *result = IKWriteCodeText(delivery.code);
    [IKPrefs log:[NSString stringWithFormat:@"code copy kind=%@ result=%@", test ? @"sample" : @"live", result]];
    if (![result isEqual:@"written"]) {
        BOOL uncertain = [result isEqual:@"unchanged"] || [result isEqual:@"noText"];
        NSString *message = uncertain ? @"未确认写入" : @"复制失败";
        if (mayUseForeground) [self beginForegroundCopy:delivery];
        else [self.beads showCopyIssue:message];
    } else if (test) {
        [self.beads showCopyReceipt:@"请回设置粘贴"];
    } else {
        [self.beads showCopied];
    }
}

- (void)showBeadDelivery:(IKBeadDelivery *)delivery {
    if (![self canDisplayBeads:delivery]) return;
    if (self.beads) {
        self.pendingBeads = delivery;
        [self.beads retract];
        return;
    }
    IKPrefs *p = IKPrefs.shared;
    UIColor *tint = p.beadColorMode == 2 ? p.beadColor : p.beadColorMode == 1 ? [UIColor colorWithWhite:0.83 alpha:1] : p.accent;
    self.beadDelivery = delivery;
    self.beads = [[IKCodeBeadsView alloc] initWithCode:delivery.code tint:tint classic:!p.liquidGlass
        duration:delivery.copyTest ? 8 : p.beadStay reduceMotion:UIAccessibilityIsReduceMotionEnabled() style:p.codeStyle];
    self.beads.placement = IKCodePlacementForValue(p.codePlacement);
    self.beads.accessibilityHint = delivery.copyTest ? @"点按复制示例号码" : !p.beadTapCopy ? @"点按或向上轻扫收回" :
        (IKBeadUsesForeground(p.beadCopyInForeground, p.beadCopyVerified) ? @"点按打开灵动岛前台复制，向上轻扫收回" : @"点按复制，向上轻扫收回");
    __weak typeof(self) weak = self;
    if (self.shownState == IKStateLyric || self.shownState == IKStateLyricHang) {
        self.beads.canBegin = ^BOOL{
            IKController *owner = weak;
            if (owner.shownState != IKStateMusicCompact) return YES;
            CALayer *visible = owner.island.layer.presentationLayer ?: owner.island.layer;
            return CGRectGetMaxY(visible.frame) <= CGRectGetMaxY(owner.targetFrame) + 2;
        };
    }
    self.beads.onTap = ^{
        IKController *owner = weak;
        if (owner.beadDelivery == delivery) [owner tapBeads];
    };
    if (!delivery.copyTest) {
        self.beads.onOpenSource = ^BOOL{
            IKController *owner = weak;
            if (owner.beadDelivery != delivery || ![owner canDisplayBeads:delivery]) return NO;
            if (!IKOpenNotificationApp(delivery.bundle)) return NO;
            [owner.beads retract];
            return YES;
        };
    }
    self.beads.onEnd = ^{
        IKController *owner = weak;
        IKBeadDelivery *next = owner.pendingBeads;
        owner.beadDelivery = nil;
        owner.beads = nil;
        owner.pendingBeads = nil;
        if ([owner canDisplayBeads:next]) [owner showBeadDelivery:next];
        else [owner update];
    };
    [self.container addSubview:self.beads];
    [self update];
    [self.beads start];
}

- (void)previewBeadCopy:(uint64_t)challenge {
    // A settings test never displaces a real delivery.
    if ((self.beadDelivery && !self.beadDelivery.copyTest) || (self.pendingBeads && !self.pendingBeads.copyTest)) return;
    NSString *text = IKBeadSampleText(challenge);
    if (!text) return;
    IKBeadDelivery *sample = [IKBeadDelivery new];
    sample.copyTest = YES;
    sample.challenge = challenge;
    sample.code = text;
    [self showBeadDelivery:sample];
}

- (BOOL)consumeBeadPreview:(NSString *)bundle title:(NSString *)title subtitle:(NSString *)subtitle
                  message:(NSString *)message bulletinID:(NSString *)bulletinID token:(NSUInteger *)token {
    if (![self acceptsBeadPreview:bundle]) return NO;
    NSString *code = IKCodeInPreview(title, subtitle, message);
    if (!code) return NO;
    IKBeadDelivery *delivery = [IKBeadDelivery new];
    delivery.bundle = bundle;
    delivery.bulletinID = bulletinID;
    delivery.code = code;
    if ([self canDisplayBeads:delivery]) {
        delivery.token = ++self.notifToken;
        [self showBeadDelivery:delivery];
    }
    if (token) *token = delivery.token;
    return YES;
}

- (BOOL)acceptsOrdinaryPreview:(NSString *)bundleID {
    IKPrefs *p = [IKPrefs shared];
    return p.notifEnabled && [p.notifApps containsObject:bundleID] &&
        ((!self.suspended && [self isPortrait]) || [self fliesInLandscape]);
}

- (BOOL)shouldTakeBundle:(NSString *)bundleID {
    return self.island && !self.previewScreenLocked && IKPrefs.shared.enabled && bundleID.length &&
        ([self acceptsOrdinaryPreview:bundleID] || [self acceptsBeadPreview:bundleID]);
}

#pragma mark 横屏：消息飞过屏幕

- (BOOL)fliesInLandscape {
    return [IKPrefs shared].landscapeFly && UIInterfaceOrientationIsLandscape(self.orientation);
}

- (void)setOrientation:(UIInterfaceOrientation)orientation {
    if (_orientation == orientation) return;
    _orientation = orientation;
    [self resetNotificationDrag];
    // 方向变了：还在飞的那几条是按原来的方向摆的，直接收掉
    [self.flyStage removeAllItems];
    [self refreshBeadGeometry];
}

- (IKFlyByItem *)flyItemForToken:(NSUInteger)token {
    IKFlyByItem *item = token >= IKFlyTokenBase ? [self.flyItems objectForKey:@(token)] : nil;
    return item.live ? item : nil;   // 在排队等空行的也算：晚到的头像先换上，起飞时就是对的
}

- (NSUInteger)flyNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName title:(NSString *)title
                                message:(NSString *)message icon:(UIImage *)icon round:(BOOL)round awaitingPortrait:(BOOL)awaitingPortrait {
    if (!self.flyStage) {
        self.flyStage = [IKFlyByStage new];
        self.flyItems = [NSMapTable strongToWeakObjectsMapTable];
        [self.container addSubview:self.flyStage];
        __weak typeof(self) weak = self;
        // 排队的横幅真正起飞时补一行日志：只有 lane=queued 的话，导出里看不出它后来有没有出现
        self.flyStage.queuedItemLaunched = ^(IKFlyByItem *item) {
            [IKPrefs log:[NSString stringWithFormat:@"notif fly orientation=%ld lane=%ld from=queue", (long)weak.orientation, (long)item.lane]];
        };
        self.flyStage.itemEnded = ^(IKFlyByItem *item) {
            if (!item.token) return;
            [weak.flyItems removeObjectForKey:@(item.token)];
            [NSNotificationCenter.defaultCenter postNotificationName:IKNotificationPresentationDidEndNotification
                                                              object:weak userInfo:@{@"token":@(item.token)}];
        };
    }
    [self.flyStage layoutInContainer:self.container orientation:self.orientation];
    [self refreshBeadGeometry];
    IKPrefs *p = [IKPrefs shared];
    // 飞过整个屏幕用的时间：比岛上的停留时长多 2 秒（要从一头走到另一头），5 到 12 秒
    NSTimeInterval duration = MAX(5, MIN(12, p.notifDuration + 2));
    // 飞过时的动画：设置里选的那一种；选“随机”时每条消息抽一种，不和上一条重样
    self.flyStage.style = (IKFlyStyle)p.landscapeFlyStyle;
    self.flyStage.alpha = p.landscapeFlyOpacity / 100;
    self.flyStage.liquidGlass = p.liquidGlass;
    self.flyStage.glassTintPercent = p.landscapeGlassTintPercent;
    IKFlyByItem *item = [self.flyStage flyIcon:icon round:round title:(title.length ? title : appName) message:message
                                    titleColor:p.notifTitleColor messageColor:p.notifMessageColor duration:duration awaitingPortrait:awaitingPortrait];
    // 彗星的光用图标里最醒目的颜色（微信是绿的）；图标没有鲜艳的颜色时用标题的颜色
    item.tint = [self dominantColorOfImage:icon];
    NSUInteger token = IKFlyTokenBase + (++self.flyCount);
    item.token = token;
    if (item) [self.flyItems setObject:item forKey:@(token)];
    // 没建出来（舞台还没有宽度）、排队、直接起飞，日志里分开写
    if (!item) [IKPrefs log:@"notif fly skipped reason=emptyStage"];
    else if (item.pending) [IKPrefs log:[NSString stringWithFormat:@"notif fly orientation=%ld lane=queued dropped=%lu",
                                         (long)self.orientation, (unsigned long)MIN(self.flyStage.droppedCount, 999)]];
    else [IKPrefs log:[NSString stringWithFormat:@"notif fly orientation=%ld lane=%ld", (long)self.orientation, (long)item.lane]];
    return token;
}

- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                             title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar {
    return [self showNotificationWithBundle:bundleID appName:appName title:title message:message
                                     avatar:avatar avatarIsSender:(avatar != nil)];
}

- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                             title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                     avatarIsSender:(BOOL)avatarIsSender {
    return [self showNotificationWithBundle:bundleID appName:appName title:title message:message avatar:avatar
                              avatarIsSender:avatarIsSender awaitingPortrait:NO];
}

- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait {
    return [self showNotificationWithBundle:bundleID appName:appName title:title message:message avatar:avatar
                              avatarIsSender:avatarIsSender awaitingPortrait:awaitingPortrait bulletinID:nil];
}

- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait bulletinID:(NSString *)bulletinID {
    return [self showNotificationWithBundle:bundleID appName:appName title:title subtitle:nil message:message avatar:avatar
                              avatarIsSender:avatarIsSender awaitingPortrait:awaitingPortrait bulletinID:bulletinID];
}

- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title subtitle:(NSString *)subtitle message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait bulletinID:(NSString *)bulletinID {
    if (self.previewScreenLocked) return 0;
    if (IKCodeNotificationSource(bundleID)) {
        if (![self shouldTakeBundle:bundleID]) return 0;
        NSUInteger token = 0;
        if ([self consumeBeadPreview:bundleID title:title subtitle:subtitle message:message bulletinID:bulletinID token:&token]) return token;
        if (![self acceptsOrdinaryPreview:bundleID]) return 0;
    }
    UIImage *icon = avatar;
    if (!icon && [UIImage respondsToSelector:@selector(_applicationIconImageForBundleIdentifier:format:scale:)]) {
        icon = [UIImage _applicationIconImageForBundleIdentifier:bundleID format:2 scale:[UIScreen mainScreen].scale];
    }
    // 横屏：岛不显示，消息从屏幕上方飞过
    if ([self fliesInLandscape])
        return [self flyNotificationWithBundle:bundleID appName:appName title:title.length ? title : subtitle
                                       message:message icon:icon round:avatarIsSender awaitingPortrait:awaitingPortrait];
    BOOL replay = (self.notifActive || self.shownState == IKStateNotif) && self.island.contentAlpha > 0;
    IKPortraitDelivery *delivery = [IKPortraitDelivery new];
    delivery.bundle = bundleID;
    delivery.bulletinID = bulletinID;
    delivery.appName = appName;
    delivery.title = title.length ? title : (subtitle.length ? subtitle : appName);
    delivery.message = message ?: @"";
    delivery.image = icon;
    delivery.sender = avatarIsSender;
    NSUInteger token = ++self.notifToken;
    delivery.token = token;
    [self resetNotificationDrag];
    self.liveNotification = delivery;
    [self update];
    if (replay) [self.island playNotifEntrance];
    double stay = [IKPrefs shared].notifDuration;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(stay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self expireNotification:token];
    });
    return token;
}

- (void)expireNotification:(NSUInteger)token {
    if (!token || token != self.liveNotification.token) return;
    if (token == self.notificationDragToken) {
        self.notificationExpiryPending = YES;
        return;
    }
    self.liveNotification = nil;
    [self update];
}

- (BOOL)isCurrentNotificationToken:(NSUInteger)token {
    if (token >= IKFlyTokenBase) return [self flyItemForToken:token] != nil;
    return token && (token == self.liveNotification.token || token == self.beadDelivery.token || token == self.pendingBeads.token);
}

- (BOOL)updateNotificationImage:(UIImage *)image isSender:(BOOL)isSender token:(NSUInteger)token {
    if (token >= IKFlyTokenBase) {
        // 还在飞的那一条：晚到的头像或图片直接换上
        IKFlyByItem *item = [self flyItemForToken:token];
        if (!image || !item) return NO;
        [self.flyStage updateIcon:image round:isSender forItem:item];
        item.tint = [self dominantColorOfImage:image];
        return YES;
    }
    if (!image || !token || token != self.liveNotification.token) return NO;
    IKPortraitDelivery *delivery = self.liveNotification;
    delivery.image = image;
    delivery.sender = isSender;
    if (self.displayedNotification == delivery) [self.island setNotifIcon:image appName:delivery.appName round:isSender];
    return YES;
}

- (BOOL)updateNotificationAvatar:(UIImage *)avatar
                        forBundle:(NSString *)bundleID
                            title:(NSString *)title
                          message:(NSString *)message
                            token:(NSUInteger)token {
    if (token >= IKFlyTokenBase) return [self updateNotificationImage:avatar isSender:YES token:token];
    IKPortraitDelivery *delivery = self.liveNotification;
    if (token && token != delivery.token) return NO;
    if (![delivery.bundle isEqualToString:bundleID] || ![delivery.title isEqualToString:(title.length ? title : delivery.appName)]
        || ![delivery.message isEqualToString:(message ?: @"")]) return NO;
    return [self updateNotificationImage:avatar isSender:YES token:delivery.token];
}

- (void)updateNotificationAvatar:(UIImage *)avatar
                        forBundle:(NSString *)bundleID
                            title:(NSString *)title
                          message:(NSString *)message {
    [self updateNotificationAvatar:avatar forBundle:bundleID title:title message:message token:0];
}

- (BOOL)removeNotificationForBundle:(NSString *)bundleID bulletinID:(NSString *)bulletinID fromSingleFeed:(BOOL)singleFeed {
    if (!bundleID.length || !bulletinID.length) return NO;
    if ([self.pendingBeads matchesBundle:bundleID bulletin:bulletinID]) {
        if (!singleFeed) self.pendingBeads = nil;
        return YES;
    }
    if ([self.beadDelivery matchesBundle:bundleID bulletin:bulletinID]) {
        if (!singleFeed) [self.beads retract];
        return YES;
    }
    IKPortraitDelivery *live = self.liveNotification;
    BOOL matched = [live.bundle isEqual:bundleID] && [live.bulletinID isEqual:bulletinID];
    if (matched && !singleFeed) [self dismissNotification];
    return matched;
}

- (void)dismissNotification {
    [self resetNotificationDrag];
    self.liveNotification = nil;
    [self update];
}

- (void)tapped:(UITapGestureRecognizer *)gesture {
    if (self.notificationExiting) return;
    if (self.previewHasNotification && self.shownState == IKStateNotif) return;
    [IKPrefs log:[NSString stringWithFormat:@"interaction tap state=%ld notif=%d",
                  (long)self.shownState, self.notifActive]];
    if (self.notifActive) {
        NSString *bid = [self.liveNotification.bundle hasPrefix:@"ik."] ? nil : self.liveNotification.bundle; // 录屏提示等内部横幅不打开应用
        [self dismissNotification];
        IKOpenNotificationApp(bid);
    } else if (self.shownState == IKStateRecord) {
        // 只有录屏时胶囊挂在系统岛下面，不挡系统自己的录屏指示，点它不做任何事
    } else if (self.screenRecording && [IKPrefs shared].recordIndicator &&
               [self.island recordDotHit:[gesture locationInView:self.island]]) {
        // 放歌同时录屏：点小红点 → 让开几秒，露出系统岛去点停止
        [self yieldToSystemIsland:@"dot"];
    } else {
        [self cycleStyle:+1];
    }
}

- (void)pressChanged:(UILongPressGestureRecognizer *)gesture {
    self.island.pressed = (gesture.state == UIGestureRecognizerStateBegan || gesture.state == UIGestureRecognizerStateChanged);
}

- (NSUInteger)swipeableNotificationToken {
    if (self.shownState != IKStateNotif || self.suspended || ![self isPortrait] ||
        UIInterfaceOrientationIsLandscape(self.orientation) || self.previewHasNotification || self.previewScreenLocked) return 0;
    return self.liveNotification.token;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldReceiveTouch:(UITouch *)touch {
    if (![gesture isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    if (self.notificationExiting || gesture.numberOfTouches) return NO;
    self.notificationTouchToken = [self swipeableNotificationToken];
    return self.notificationTouchToken != 0;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gesture {
    if (![gesture isKindOfClass:UIPanGestureRecognizer.class]) return YES;
    UIPanGestureRecognizer *pan = (UIPanGestureRecognizer *)gesture;
    CGPoint direction = [pan translationInView:self.container];
    if (CGPointEqualToPoint(direction, CGPointZero)) direction = [pan velocityInView:self.container];
    return self.notificationTouchToken && self.notificationTouchToken == [self swipeableNotificationToken] &&
        -direction.y > fabs(direction.x);
}

- (void)resetNotificationDrag {
    if (self.notificationExpiryPending && self.liveNotification.token == self.notificationDragToken)
        self.liveNotification = nil;
    if (self.notificationAnimator.state == UIViewAnimatingStateActive) [self.notificationAnimator stopAnimation:YES];
    self.notificationAnimator = nil;
    self.notificationDragToken = self.notificationTouchToken = 0;
    self.notificationExpiryPending = self.notificationExiting = NO;
    self.portraitHost.transform = CGAffineTransformIdentity;
    self.portraitHost.alpha = 1;
}

- (void)pannedNotification:(UIPanGestureRecognizer *)pan {
    NSUInteger token = self.notificationTouchToken;
    if (!token || token != [self swipeableNotificationToken] || self.notificationExiting) return;
    UIView *host = self.portraitHost;
    if (pan.state == UIGestureRecognizerStateBegan) {
        self.notificationDragOrigin = host.transform.ty;
        if (self.notificationAnimator.state == UIViewAnimatingStateActive) {
            self.notificationDragOrigin = (host.layer.presentationLayer ?: host.layer).affineTransform.ty;
            [self.notificationAnimator stopAnimation:YES];
        }
        self.notificationAnimator = nil;
        self.notificationDragToken = token;
    }
    if (self.notificationDragToken != token) return;
    CGFloat travel = MAX(1, MAX(CGRectGetMaxY(self.targetFrame), CGRectGetMaxY(self.miniHolder.frame)) + 6);
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged ||
        pan.state == UIGestureRecognizerStateEnded) {
        CGFloat y = MAX(-travel, MIN(0, self.notificationDragOrigin + [pan translationInView:self.container].y));
        host.transform = CGAffineTransformMakeTranslation(0, y);
        host.alpha = 1 + 0.25 * y / travel;
    }
    if (pan.state != UIGestureRecognizerStateEnded && pan.state != UIGestureRecognizerStateCancelled &&
        pan.state != UIGestureRecognizerStateFailed) return;

    CGFloat distance = -host.transform.ty;
    CGFloat speed = -[pan velocityInView:self.container].y;
    CGFloat threshold = MAX(14, MIN(32, self.targetFrame.size.height * 0.30));
    BOOL dismiss = self.notificationExpiryPending || (pan.state == UIGestureRecognizerStateEnded && speed > -150 &&
        (distance >= threshold || (distance >= 4 && speed >= 240)));
    self.notificationExiting = dismiss;
    self.notificationTouchToken = 0;
    BOOL reduced = UIAccessibilityIsReduceMotionEnabled();
    CGFloat endY = dismiss ? (reduced ? -distance : -travel) : 0;
    CGFloat delta = endY - host.transform.ty;
    CGFloat unitVelocity = fabs(delta) > 1 ? MAX(-2, MIN(6, -speed / delta)) : 0;
    UISpringTimingParameters *spring = [[UISpringTimingParameters alloc] initWithDampingRatio:dismiss ? 1 : 0.92
        initialVelocity:CGVectorMake(0, unitVelocity)];
    UIViewPropertyAnimator *animator = reduced ? [[UIViewPropertyAnimator alloc] initWithDuration:0.14 curve:UIViewAnimationCurveEaseOut animations:nil]
        : [[UIViewPropertyAnimator alloc] initWithDuration:dismiss ? 0.28 : 0.32 timingParameters:spring];
    animator.userInteractionEnabled = YES;
    self.notificationAnimator = animator;
    [animator addAnimations:^{
        host.transform = CGAffineTransformMakeTranslation(0, endY);
        host.alpha = dismiss ? 0 : 1;
    }];
    __weak UIViewPropertyAnimator *owner = animator;
    [animator addCompletion:^(UIViewAnimatingPosition position) {
        if (self.notificationAnimator != owner || self.liveNotification.token != token) return;
        if (dismiss) {
            // The banner is already offscreen. Restore playback without retracting it a second time.
            [self snapHidden];
            self.shownState = IKStateHidden;
            self.liveNotification = nil;
        }
        if (dismiss || self.notificationExpiryPending) {
            [self resetNotificationDrag];
        } else {
            // Another finger may already be down while UIKit is deciding whether it is a pan.
            self.notificationDragToken = 0;
            self.notificationAnimator = nil;
        }
        [self update];
    }];
    [animator startAnimation];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return gestureRecognizer == self.feedbackPress || other == self.feedbackPress;
}

// 样式循环的顺序：歌词态 → 悬挂歌词 → 紧凑态（取值见 currentStyle）
- (void)cycleStyle:(NSInteger)step {
    NSArray<NSNumber *> *order = @[@0, @2, @1];
    NSUInteger at = [order indexOfObject:@(self.currentStyle)];
    if (at == NSNotFound) at = 0;
    NSInteger next = ((NSInteger)at + step) % (NSInteger)order.count;
    if (next < 0) next += order.count;
    self.currentStyle = order[next].integerValue;
    // 设置里的“默认播放样式”跟着实际样式走（用户 #185）：写回配置文件，设置 App 收到通知后刷新选中项；
    // 悬浮进程重启后也从上次的样式开始。写不进去时只在本次运行内有效，和以前一样
    if ([IKPrefs writeValue:@(self.currentStyle) forKey:@"defaultMusicView"]) {
        [IKPrefs shared].musicStyle = self.currentStyle;
        [IKPrefs shared].defaultCompact = (self.currentStyle == 1);
        self.configuredStyle = self.currentStyle;
    }
    [self update];
}

static NSString *IKStyleName(NSInteger style) {
    return style == 1 ? @"compact" : (style == 2 ? @"hang" : @"lyric");
}

// 我们的窗口盖在系统岛上面，点不到系统岛。录屏时用户要点系统自己的录屏指示才能停止，
// 所以让开几秒（胶囊缩回开孔）；系统岛被点开（展开）期间本来就会一直让着，见 update 里的 expanded
- (void)yieldToSystemIsland:(NSString *)reason {
    self.yieldUntil = CFAbsoluteTimeGetCurrent() + 6;
    [IKPrefs log:[NSString stringWithFormat:@"record yield reason=%@", reason]];
    [self update];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [self update];
    });
}


- (void)longPressed:(UILongPressGestureRecognizer *)gesture {
    if (gesture.state != UIGestureRecognizerStateBegan || self.notificationDragToken) return;

    BOOL music = self.shownState == IKStateLyric || self.shownState == IKStateLyricHang || self.shownState == IKStateMusicCompact;
    if (self.notifActive) {
        [self dismissNotification];
        [IKPrefs log:@"interaction longPress dismissNotification"];
    } else if (self.shownState == IKStateRecord) {
        // 挂在系统岛下面的录屏提示：长按也不做任何事
    } else if (music && self.screenRecording && [IKPrefs shared].recordIndicator) {
        // 录屏期间长按：让开，好去点系统的录屏指示（放歌时点按仍然是切换样式）
        [self yieldToSystemIsland:@"longPress"];
    } else if (music) {
        [self cycleStyle:-1];
        [self.island playInteractionPulse];
        [IKPrefs log:[NSString stringWithFormat:@"interaction longPress state=%@", IKStyleName(self.currentStyle)]];
        UIImpactFeedbackGenerator *feedback = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
        [feedback prepare];
        [feedback impactOccurred];
    }
}

#pragma mark 录屏

// 录屏提示横幅用的图标：深灰圆底上一个红色圆点
- (UIImage *)recordIcon {
    static UIImage *icon;
    if (icon) return icon;
    UIGraphicsImageRenderer *r = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(88, 88)];
    icon = [r imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.16 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 88, 88)] fill];
        [[UIColor colorWithWhite:1 alpha:0.9] setStroke];
        UIBezierPath *ring = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(20, 20, 48, 48)];
        ring.lineWidth = 4;
        [ring stroke];
        [[UIColor colorWithRed:1 green:0.23 blue:0.19 alpha:1] setFill];
        [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(29, 29, 30, 30)] fill];
    }];
    return icon;
}

static NSString *IKDurationText(NSTimeInterval seconds) {
    NSInteger t = (NSInteger)MAX(0, round(seconds));
    return t >= 3600 ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)(t / 3600), (long)(t / 60 % 60), (long)(t % 60)]
                     : [NSString stringWithFormat:@"%02ld:%02ld", (long)(t / 60), (long)(t % 60)];
}

// UIScreen.captured：录屏（或投屏镜像）时为 YES。通知和轮询都会调到这里，只在真正变化时处理
- (void)screenCaptureChanged {
    BOOL captured = [UIScreen mainScreen].isCaptured;
    if (captured == self.screenRecording) return;
    self.screenRecording = captured;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSTimeInterval length = now - self.recordingStartedAt;
    if (captured) self.recordingStartedAt = now;
    [IKPrefs log:[NSString stringWithFormat:@"screenCaptured=%d", captured]];
    IKPrefs *p = [IKPrefs shared];
    if (p.enabled && p.recordIndicator && !self.suspended) {
        [self showNotificationWithBundle:@"ik.screenrecord" appName:@"屏幕录制"
                                   title:(captured ? @"开始录屏" : @"录屏已结束")
                                 message:(captured ? @"岛上会显示录制时长" : [@"时长 " stringByAppendingString:IKDurationText(length)])
                                  avatar:[self recordIcon] avatarIsSender:YES];
    } else {
        [self update];
    }
}

- (void)setRecordTimerRunning:(BOOL)run {
    if (run && !self.recordTimer) {
        self.recordTimer = [NSTimer scheduledTimerWithTimeInterval:1 target:self selector:@selector(recordTick)
                                                          userInfo:nil repeats:YES];
    } else if (!run && self.recordTimer) {
        [self.recordTimer invalidate];
        self.recordTimer = nil;
    }
}

- (void)recordTick {
    self.island.recordElapsed = CFAbsoluteTimeGetCurrent() - self.recordingStartedAt;
}

#pragma mark 布局与状态

- (void)refresh {
    [self update];
}

- (BOOL)isPortrait {
    // 宿主会让容器跟随屏幕方向，用容器的宽高判断即可
    CGSize size = self.container ? self.container.bounds.size : [UIScreen mainScreen].bounds.size;
    return size.width <= size.height;
}

- (UIView *)touchTargetAtPoint:(CGPoint)point fromView:(UIView *)source {
    IKIslandView *island = self.island;
    if (self.beads && source && (source == self.beads.window || source.window == self.beads.window) &&
        [self.beads pointInside:[self.beads convertPoint:point fromView:source] withEvent:nil]) return self.beads;
    if (self.notificationExiting || (self.previewHasNotification && self.shownState == IKStateNotif)) return nil;
    if (!source || (source != island.window && source.window != island.window) || self.suspended || !island.superview ||
        self.shownState == IKStateHidden || island.hidden || !island.userInteractionEnabled) return nil;
    CALayer *visible = island.layer.presentationLayer ?: island.layer;
    if (visible.opacity < 0.01) return nil;
    CALayer *hostLayer = island.superview.layer.presentationLayer, *sourceLayer = source.layer.presentationLayer;
    CGPoint local = hostLayer && sourceLayer ? [hostLayer convertPoint:point fromLayer:sourceLayer] :
        [island.superview convertPoint:point fromView:source];
    CGRect hit = CGRectInset(visible.frame, -8, -8);
    if (!CGRectContainsPoint(hit, local)) return nil;
    CGFloat radius = MIN(visible.cornerRadius + 8, MIN(hit.size.width, hit.size.height) / 2);
    return [[UIBezierPath bezierPathWithRoundedRect:hit cornerRadius:radius] containsPoint:local] ? island : nil;
}

- (CGFloat)screenWidth {
    CGSize ss = self.container ? self.container.bounds.size : [UIScreen mainScreen].bounds.size;
    return MIN(ss.width, ss.height);
}

// 开孔（系统岛待机时的黑色胶囊）在容器里的位置。
// “上下位置”是覆盖模式的校准项（设置里只在覆盖模式下出现），下挂模式不受它影响
- (CGRect)cutoutRect {
    IKPrefs *p = [IKPrefs shared];
    CGFloat top = p.islandTop + (p.placement != 0 ? p.coverOffsetY : 0);
    return CGRectMake(([self screenWidth] - p.cutoutWidth) / 2, top, p.cutoutWidth, p.cutoutHeight);
}

// 覆盖模式下胶囊在开孔处的范围：比开孔稍大一圈，多出多少可以在设置里调
- (CGRect)coverBaseRect {
    IKPrefs *p = [IKPrefs shared];
    CGRect c = [self cutoutRect];
    CGFloat w = MAX(40, c.size.width + p.coverExtraWidth), h = MAX(20, c.size.height + p.coverExtraHeight);
    return CGRectMake(CGRectGetMidX(c) - w / 2, CGRectGetMidY(c) - h / 2, w, h);
}

// 收起后的位置：整个缩进开孔里面，四周各留 3pt。
// 这块地方要么是屏幕上的物理开孔，要么被系统画的黑色遮罩盖着，所以收起后的胶囊不会露出来
- (CGRect)tuckedRect {
    return CGRectInset([self cutoutRect], 3, 3);
}

// 系统岛此刻的样子。known 为 NO 表示读不到（没有监视接口，或者还没收到过）
typedef struct {
    BOOL known;
    BOOL expanded;      // 比紧凑态高：长按展开、来电、面容解锁动画等
    CGFloat halfWidth;  // 从屏幕中线到系统岛最远一端的距离（系统岛分成两块时把两块都算上）
    CGRect frame;       // 这些块的并集（屏幕坐标）；读不到时是 CGRectNull
    BOOL active;        // 系统岛正在显示它自己的活动（紧凑态比开孔明显宽），没有展开
} IKSystemIslandState;

// 贴合原生岛时胶囊比原生岛四周各大出多少：流光描边宽 2.5，再留一点间隙，
// 系统沿原生岛轮廓外侧画的那圈线（约 1.7）正好落在描边里面、内容外面
static const CGFloat IKFitMargin = 4.5;

- (IKSystemIslandState)systemIslandState {
    IKSystemIslandState state = { NO, NO, 0, CGRectNull, NO };
    NSArray<NSValue *> *frames = IKSystemIslandMonitor.shared.frames;
    if (![frames isKindOfClass:[NSArray class]] || frames.count == 0) return state;
    CGFloat sw = [self screenWidth];
    CGRect cutout = [self cutoutRect];
    for (NSValue *v in frames) {
        CGRect f = v.CGRectValue;
        if (CGRectIsEmpty(f) || CGRectGetMinY(f) > 120) continue;
        if (f.size.height > cutout.size.height + 14) state.expanded = YES;
        state.halfWidth = MAX(state.halfWidth, MAX(sw / 2 - CGRectGetMinX(f), CGRectGetMaxX(f) - sw / 2));
        state.frame = CGRectIsNull(state.frame) ? f : CGRectUnion(state.frame, f);
    }
    state.known = state.halfWidth > 0;
    // 只认“一整块、左右对称”的紧凑态：系统岛分成两块（例如音乐 + 计时器）时并集不对称，贴合不了，仍按原来的办法整个盖住
    BOOL centered = !CGRectIsNull(state.frame) && fabs(CGRectGetMidX(state.frame) - sw / 2) < 1.5;
    state.active = state.known && !state.expanded && centered && state.frame.size.width >= cutout.size.width + 16;
    return state;
}

- (CGRect)occupiedIslandForCode {
    IKSystemIslandState system = [self systemIslandState];
    CGRect occupied = [self cutoutRect];
    if (system.known && !CGRectIsEmpty(system.frame)) occupied = CGRectUnion(occupied, system.frame);
    if (self.shownState != IKStateHidden && !CGRectIsEmpty(self.targetFrame))
        occupied = CGRectUnion(occupied, self.targetFrame);
    return occupied;
}

// 贴合原生岛（用户 #185）。放歌、音乐 App 在后台时系统岛显示它自己的音乐活动，并沿着自己的轮廓画一圈线；
// 这圈线画在悬浮窗上面，盖不住。紧凑态和悬挂歌词原来的外形和原生岛对不上，这圈线就从进度环、封面中间穿过去。
// 所以原生岛有活动时，这两种状态改成和原生岛同心的外形（四周外扩 IKFitMargin），让这圈线落在胶囊边缘一圈里。
// 原生岛的活动被划掉、或者音乐 App 回到前台时，系统岛缩回开孔，胶囊恢复成设置里调好的大小
- (BOOL)fitsSystemIslandForState:(IKState)state {
    IKPrefs *p = [IKPrefs shared];
    if (p.placement == 0 || !p.fitSystemIsland) return NO;
    if (state != IKStateMusicCompact && state != IKStateLyricHang) return NO;
    return [self systemIslandState].active;
}

// 覆盖模式下，要把系统岛的紧凑显示完全盖住，高 height 的胶囊至少得多宽。
// 读得到系统岛的位置就按实际大小算；读不到就按最宽的情况算：
// 系统岛紧凑态的上限是 屏宽 − 73.33（SBUISystemApertureLayoutMetrics 的 maximumCompactSize）
- (CGFloat)coverWidthNeededForHeight:(CGFloat)height {
    IKPrefs *p = [IKPrefs shared];
    return IKCoverWidth([self screenWidth], [self occupiedSystemIslandWidth], p.cutoutHeight,
                        p.coverExtraHeight, p.coverExtraWidth, height);
}

- (CGFloat)occupiedSystemIslandWidth {
    IKSystemIslandState sys = [self systemIslandState];
    return sys.known ? 2 * sys.halfWidth : [self screenWidth] - 73.33;
}

- (CGRect)automaticFrameForState:(IKState)state musicOn:(BOOL)musicOn {
    IKPrefs *p = [IKPrefs shared];
    CGFloat sw = [self screenWidth];
    if (state == IKStateHidden) return [self tuckedRect];
    CGFloat wide = MIN(sw - 40, 360);

    if (p.placement == 0) {
        // 下挂模式：系统岛照常显示，胶囊挂在它下面，不挡状态栏
        CGFloat w = wide, h = 58;
        if (state == IKStateMusicCompact) { w = 84; h = 34; }
        else if (state == IKStateLyric)   { h = (p.lyricLines >= 2) ? 58 : 46; }
        else if (state == IKStateLyricHang) { w = MIN(sw - 60, 300); h = 30; }
        else if (state == IKStateRecord)  { w = 108; h = 30; }
        return CGRectMake((sw - w) / 2, p.belowTop, w, h);
    }

    // 覆盖模式：盖在开孔上。每个状态先按自己的排版定宽度，再保证不小于 coverWidthNeededForHeight:，
    // 所以系统岛的紧凑显示不管多宽都露不出来；系统岛展开时在 update 里让开，不在这里处理
    if (state == IKStateRecord) {
        // 只有录屏（没放歌）：不盖系统岛，挂在它正下方。用户要点系统自己的录屏指示才能停止录屏，
        // 盖在上面就点不到了（0.6.8 的“点一下让开”和触摸穿透在真机上都不好用，用户 #185）
        IKSystemIslandState sys = [self systemIslandState];
        CGRect above = sys.known ? sys.frame : CGRectInset([self cutoutRect], -2, -2);
        CGFloat rw = 108, rh = 28;
        return CGRectMake((sw - rw) / 2, CGRectGetMaxY(above) + 6, rw, rh);
    }
    if ([self fitsSystemIslandForState:state]) {
        CGRect native = [self systemIslandState].frame;
        CGRect fit = CGRectInset(native, -IKFitMargin, -IKFitMargin);
        // 悬挂歌词：原生岛下沿再往下 22，放一行小字
        if (state == IKStateLyricHang)
            fit.size.height = IKHangCutoutBottom([self cutoutRect], native) + 22 - fit.origin.y;
        if (fit.origin.x < 6) fit = CGRectMake(6, fit.origin.y, MAX(0, sw - 12), fit.size.height);
        return fit;
    }
    CGRect base = [self coverBaseRect];
    CGFloat w = base.size.width, h = base.size.height;
    switch (state) {
        case IKStateMusicCompact: w = base.size.width + 2 * p.coverCompactSide; break;
        // 悬挂歌词：比紧凑态只高出开孔下面那一行字
        // 高度按开孔下沿算：开孔下面留 18.5 放一行小字（默认参数下比紧凑态高约 17）
        case IKStateLyricHang:
            w = base.size.width + 2 * p.coverCompactSide;
            h = CGRectGetMaxY([self cutoutRect]) - base.origin.y + 18.5;
            break;
        case IKStateLyric:       w = wide; h += (p.lyricLines >= 2) ? 55 : 39; break;
        // 听歌时来通知：窄一些，右边放得下小封面时再把小封面显示出来
        case IKStateNotif:        w = musicOn ? MIN(wide, 300) : wide; h += 55; break;
        default: break;
    }
    w = MIN(sw - 12, MAX(w, [self coverWidthNeededForHeight:h]));
    return CGRectMake((sw - w) / 2, base.origin.y, w, h);
}

#pragma mark 过渡动画

- (NSValue *)capsuleAdjustmentForState:(IKState)state {
    NSDictionary *layouts = IKPrefs.shared.capsuleLayouts;
    switch (state) {
        case IKStateLyric: return layouts[@"lyric"];
        case IKStateLyricHang: return layouts[@"hang"];
        case IKStateMusicCompact: return layouts[@"compact"];
        case IKStateNotif: return layouts[@"notification"];
        default: return nil;
    }
}

- (CGRect)frameForState:(IKState)state musicOn:(BOOL)musicOn {
    IKCapsuleAdjustment adjustment = {};
    NSValue *value = [self capsuleAdjustmentForState:state];
    if (value) [value getValue:&adjustment size:sizeof(adjustment)];
    return [self frameForState:state musicOn:musicOn adjustment:adjustment];
}

- (CGRect)frameForState:(IKState)state musicOn:(BOOL)musicOn adjustment:(IKCapsuleAdjustment)adjustment {
    CGRect base = [self automaticFrameForState:state musicOn:musicOn];
    if (state != IKStateNotif && !(adjustment.left || adjustment.right || adjustment.top || adjustment.bottom || adjustment.x || adjustment.y)) return base;
    IKPrefs *prefs = IKPrefs.shared;
    CGSize screen = self.container ? self.container.bounds.size : UIScreen.mainScreen.bounds.size;
    CGFloat sw = [self screenWidth], sh = self.container ? screen.height : MAX(screen.width, screen.height);
    if (sw <= 0 || sh <= 0) return base;
    CGFloat minWidth = state == IKStateNotif ? IKNotificationMinimumWidth : state == IKStateMusicCompact ? 64 : 120;
    CGFloat minHeight = state == IKStateNotif ? IKNotificationMinimumHeight : (state == IKStateLyric && prefs.lyricLines >= 2 ? 44 : 28);
    IKLayoutSpan horizontal = IKAdjustSpan(base.origin.x, base.size.width, adjustment.left, adjustment.right,
                                           adjustment.x, minWidth, sw);
    IKLayoutSpan vertical = IKAdjustSpan(base.origin.y, base.size.height, adjustment.top, adjustment.bottom,
                                         adjustment.y, minHeight, sh);
    CGFloat x = horizontal.origin, w = horizontal.length, y = vertical.origin, h = vertical.length;
    CGFloat cx = x + w / 2;
    CGRect cutout = [self cutoutRect];
    if (prefs.placement != 0 && state == IKStateNotif) {
        return IKNotificationCoverFrame(CGRectMake(x, y, w, h), cutout, CGSizeMake(sw, sh),
                                        [self occupiedSystemIslandWidth], prefs.coverExtraHeight, prefs.coverExtraWidth);
    }
    if (prefs.placement != 0 && CGRectIntersectsRect(CGRectMake(x, y, w, h), cutout)) {
        CGFloat below = CGRectGetMaxY(cutout);
        CGFloat rows = 0;
        if (state == IKStateLyricHang) {
            if ([self fitsSystemIslandForState:state]) below = IKHangCutoutBottom(cutout, [self systemIslandState].frame);
            rows = 22;
        } else if (state == IKStateLyric) {
            rows = prefs.lyricLines >= 2 ? 51 : 33;
        }
        h = MIN(sh - y, MAX(h, below - y + rows));
        CGFloat cover = MIN(sw, MAX(cutout.size.width + 64, [self coverWidthNeededForHeight:h]));
        w = MAX(w, cover);
        CGFloat left = MAX(0, (sw + cover) / 2 - w);
        CGFloat right = MIN(sw - w, (sw - cover) / 2);
        x = MIN(right, MAX(left, cx - w / 2));
    }
    return CGRectMake(x, y, w, h);
}

static const UIViewAnimationOptions IKAnimOptions =
    UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;

// 不带动画地把岛摆到某个状态。先停掉还在跑的动画，否则它们的增量会叠在新位置上
- (void)snapIsland:(void (^)(IKIslandView *island))changes {
    self.transitionToken++;
    self.hideInFlight = NO;
    [self.island stopAnimations];
    [UIView performWithoutAnimation:^{
        self.island.transform = CGAffineTransformIdentity;
        changes(self.island);
        [self.island layoutIfNeeded];
    }];
}

- (void)snapHidden {
    CGRect tucked = [self tuckedRect];
    [self snapIsland:^(IKIslandView *island) {
        island.outlineOnly = NO;
        island.frame = tucked;
        island.alpha = 0;
        island.contentAlpha = 0;
    }];
    self.outlineShown = NO;
    self.miniHolder.alpha = 0;
}

// 覆盖模式下胶囊必须一直盖住系统岛。往小里变时如果弹簧回弹，会有一瞬间比目标还小，
// 系统岛的边（专辑图、波形、描边）就从胶囊四周露出来；所以只要有一边在变小，就用不回弹的弹簧
- (CGFloat)damping:(CGFloat)preferred toward:(CGRect)frame {
    if ([IKPrefs shared].placement == 0) return preferred;
    CALayer *shown = self.island.layer.presentationLayer ?: self.island.layer;
    CGSize now = shown.bounds.size;
    if (frame.size.width < now.width - 0.5 || frame.size.height < now.height - 0.5) return 1.0;
    return preferred;
}

// Follow the visible shell while it changes size so fitted content can stay on screen.
- (void)resizeTo:(IKState)state frame:(CGRect)frame duration:(double)duration damping:(CGFloat)damping
         velocity:(CGFloat)velocity alongside:(void (^)(void))settle {
    [self resizeTo:state frame:frame duration:duration damping:damping velocity:velocity contentDelay:0 alongside:settle];
}

// contentDelay：新内容晚一点再淡入。音乐 ↔ 通知时让旧内容的快照先淡掉一大半，两层文字不叠在一起
- (void)resizeTo:(IKState)state frame:(CGRect)frame duration:(double)duration damping:(CGFloat)damping
         velocity:(CGFloat)velocity contentDelay:(double)contentDelay alongside:(void (^)(void))settle {
    NSUInteger token = ++self.transitionToken;
    IKIslandView *island = self.island;
    [island beginFollowingShell];
    BOOL becomesNotif = (state == IKStateNotif && island.state != IKStateNotif);
    island.state = state;
    // 通知的入场只播一遍，而且和胶囊弹出同时开始：图标从小弹到位、文字依次上滑。
    // 以前内容先整个淡入，等胶囊停稳又把图标从小到大弹一次，看起来是“先放大好了，又弹一下”
    if (becomesNotif) [island playNotifEntranceAfter:contentDelay];
    [UIView animateWithDuration:(contentDelay > 0 ? 0.2 : 0.16) delay:contentDelay options:IKAnimOptions
                     animations:^{ island.contentAlpha = 1; } completion:nil];
    [UIView animateWithDuration:duration delay:0 usingSpringWithDamping:damping initialSpringVelocity:velocity
                        options:IKAnimOptions animations:^{
        island.transform = CGAffineTransformIdentity;
        island.frame = frame;
        island.alpha = 1;
        [island layoutIfNeeded];
        settle();
    } completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((duration + 0.02)*NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.transitionToken != token || self.shownState != state) return;
        [UIView performWithoutAnimation:^{
            [island endFollowingShell];
            [island stopShellAnimations];
            island.transform = CGAffineTransformIdentity;
            island.frame = frame;
            [island setNeedsLayout];
            [island layoutIfNeeded];
        }];
        [self recordPlaybackView];
    });
}

// 出现：按用户选的风格。settle 里是 miniHolder 等跟着一起变的东西
- (void)appearToState:(IKState)target frame:(CGRect)frame alongside:(void (^)(void))settle {
    self.transitionToken++;
    NSInteger style = [IKPrefs shared].transitionStyle;
    CGRect tucked = [self tuckedRect];
    IKIslandView *island = self.island;

    if (style == 2 || (style == 3 && !island.coversCutout)) {
        // 淡入、缩放弹出：原地出现
        [self snapIsland:^(IKIslandView *v) {
            v.state = target;
            v.frame = frame;
            v.alpha = v.coversCutout ? 1 : 0;
            v.contentAlpha = v.coversCutout ? 0 : 1;
        }];
        if (target == IKStateNotif) [island playNotifEntrance];
        if (style == 2) {
            [UIView animateWithDuration:0.3 delay:0 options:IKAnimOptions animations:^{
                island.alpha = 1;
                island.contentAlpha = 1;
                settle();
            } completion:^(BOOL finished) { if (finished) [self recordPlaybackView]; }];
        } else {
            island.transform = CGAffineTransformMakeScale(0.6, 0.6);
            [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.58 initialSpringVelocity:0.8
                                options:IKAnimOptions animations:^{
                island.transform = CGAffineTransformIdentity;
                island.alpha = 1;
                settle();
            } completion:^(BOOL finished) { if (finished) [self recordPlaybackView]; }];
        }
        return;
    }

    // 回弹下落、柔和滑入、果冻：从开孔里面长出来，内容稍后淡入
    [self snapIsland:^(IKIslandView *v) {
        v.state = target;
        v.frame = tucked;
        v.alpha = 1;
        v.contentAlpha = 0;
    }];
    NSTimeInterval duration = 0.62;
    CGFloat damping = 0.62, velocity = 0.9;
    if (style == 1) { duration = 0.42; damping = 1.0; velocity = 0; }
    if (style == 4) { duration = 0.85; damping = 0.4; velocity = 1.2; }
    if (style == 3) { duration = 0.5; damping = 0.58; velocity = 0.8; }
    [self resizeTo:target frame:frame duration:duration damping:damping velocity:velocity alongside:settle];
}

// 按所选过渡风格“弹出来”的弹簧参数（和从开孔里长出来时一样）
static void IKSpringForStyle(NSInteger style, NSTimeInterval *duration, CGFloat *damping, CGFloat *velocity) {
    *duration = 0.62; *damping = 0.62; *velocity = 0.9;
    if (style == 1) { *duration = 0.42; *damping = 1.0; *velocity = 0; }
    if (style == 4) { *duration = 0.85; *damping = 0.4; *velocity = 1.2; }
    if (style == 3) { *duration = 0.5; *damping = 0.58; *velocity = 0.8; }
}

// 音乐 ↔ 通知（以及录屏提示）互相切换。
// 下挂模式不怕露出系统岛：和以前一样先缩回开孔，再按所选风格长出来。
// 覆盖模式：先收到“刚好盖住系统岛”的紧凑大小（旧内容的快照同时淡出），再按所选风格弹到新尺寸，
// 有明显的“收一下、弹出来”，但胶囊始终盖着系统岛。0.6.6 改成直接变形后用户反馈“通知的过渡动画没了”
- (void)switchToState:(IKState)target frame:(CGRect)frame alongside:(void (^)(void))settle {
    IKPrefs *p = [IKPrefs shared];
    NSInteger style = p.transitionStyle;
    if (p.placement == 0) {
        [self vanishWithDuration:0.2 completion:^{
            if (self.shownState != target) return; // 期间状态又变了，交给后一次 update
            [self appearToState:target frame:frame alongside:settle];
        }];
        return;
    }
    if (style == 2) {
        // 淡入风格：原地交叉淡化
        [self resizeTo:target frame:frame duration:0.45 damping:[self damping:0.85 toward:frame]
              velocity:0 contentDelay:0.12 alongside:settle];
        return;
    }
    IKIslandView *island = self.island;
    CGRect pinch = [self frameForState:IKStateMusicCompact musicOn:YES];
    CGSize now = (island.layer.presentationLayer ?: island.layer).bounds.size;
    BOOL alreadySmall = fabs(now.width - pinch.size.width) < 3 && fabs(now.height - pinch.size.height) < 3;
    BOOL targetSmall = fabs(frame.size.width - pinch.size.width) < 3 && fabs(frame.size.height - pinch.size.height) < 3;
    NSTimeInterval duration; CGFloat damping, velocity;
    IKSpringForStyle(style, &duration, &damping, &velocity);
    if (targetSmall) {
        // 要变成的就是紧凑大小：直接收过去，不回弹
        [self resizeTo:target frame:frame duration:0.4 damping:1.0 velocity:0 contentDelay:0.1 alongside:settle];
        return;
    }
    if (alreadySmall) {
        [self resizeTo:target frame:frame duration:duration damping:damping velocity:velocity alongside:settle];
        return;
    }
    NSUInteger token = ++self.transitionToken;
    [island beginFollowingShell];
    [UIView animateWithDuration:0.17 delay:0 options:IKAnimOptions | UIViewAnimationOptionCurveEaseIn animations:^{
        island.transform = CGAffineTransformIdentity;
        island.frame = pinch;
        [island layoutIfNeeded];
        self.miniHolder.alpha = 0;
    } completion:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.17 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != self.transitionToken || self.shownState != target) return;
        [self resizeTo:target frame:frame duration:duration damping:damping velocity:velocity alongside:settle];
    });
}

// 消失：淡入和缩放风格原地消失；其余先隐去内容，再整个缩回开孔里面。
// 收尾（done）按时间触发，不挂在动画的完成回调上：动画块里只要有一个图层的动画走不完，
// 完成回调就不会来，胶囊会停在收起的位置却一直不隐藏
- (void)vanishWithDuration:(NSTimeInterval)duration completion:(void (^)(void))done {
    [self.island cancelGlassMorph];
    NSInteger style = [IKPrefs shared].transitionStyle;
    CGRect tucked = [self tuckedRect];
    IKIslandView *island = self.island;
    NSUInteger token = ++self.transitionToken;

    if (style == 2 || (style == 3 && !island.coversCutout)) {
        // A fade can interrupt a resize. Keep following the visible shell until it is hidden.
        [UIView animateWithDuration:duration delay:0 options:IKAnimOptions | UIViewAnimationOptionCurveEaseIn animations:^{
            if (island.coversCutout) island.contentAlpha = 0;
            else island.alpha = 0;
            if (style == 3) island.transform = CGAffineTransformMakeScale(0.7, 0.7);
            self.miniHolder.alpha = 0;
        } completion:nil];
    } else {
        [island beginFollowingShell];
        [UIView animateWithDuration:duration * 0.45 delay:0 options:IKAnimOptions animations:^{
            island.contentAlpha = 0;
        } completion:nil];
        [UIView animateWithDuration:duration delay:0 options:IKAnimOptions | UIViewAnimationOptionCurveEaseIn animations:^{
            island.frame = tucked;
            [island layoutIfNeeded];
            self.miniHolder.alpha = 0;
        } completion:nil];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((duration + 0.02) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != self.transitionToken) return; // 期间已经开始了别的过渡
        island.transform = CGAffineTransformIdentity;
        if (done) done();
    });
}

// 设置界面点了某个过渡动画：用示例内容（没有在放歌时）把出现和收起各演示一遍
- (void)playTransitionDemo {
    if (!self.island) return;
    [[IKPrefs shared] reload];
    IKPrefs *p = [IKPrefs shared];
    if (!p.enabled || self.suspended || ![self isPortrait] || self.notifActive) return;

    NSUInteger token = ++self.demoToken;
    // 先瞬间收起，保证“出现”能从头播一遍
    [self snapHidden];
    self.shownState = IKStateHidden;
    self.demoRetracting = NO;
    self.demoActive = YES;
    self.demoStartedAt = CFAbsoluteTimeGetCurrent();
    [self update];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.9 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (token != self.demoToken) return;
        self.demoActive = NO;
        self.demoRetracting = YES;
        [self update];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (token != self.demoToken) return;
            self.demoRetracting = NO;
            [self update];
        });
    });
}

#pragma mark 状态

static UIColor *IKHex(unsigned int v) {
    return [UIColor colorWithRed:((v >> 16) & 0xFF) / 255.0 green:((v >> 8) & 0xFF) / 255.0 blue:(v & 0xFF) / 255.0 alpha:1];
}

// 流光描边和背光的预设颜色（和设置页 IKStore.swift 里的顺序一致）。5 是跟随封面：封面主色加上它的两个邻近色
- (NSArray<UIColor *> *)glowColorsForPreset:(NSInteger)preset {
    switch (preset) {
        case 1: return @[IKHex(0x00F0FF), IKHex(0xFF2BD1), IKHex(0xFFE600)];
        case 2: return @[IKHex(0xFFB347), IKHex(0xFF5E62), IKHex(0xC850C0)];
        case 3: return @[IKHex(0xFFFFFF), IKHex(0x7FDBFF), IKHex(0x3A7BFF)];
        case 4: return @[IKHex(0xFF3B30), IKHex(0xFF9500), IKHex(0xFFCC00), IKHex(0x34C759), IKHex(0x5AC8FA), IKHex(0xAF52DE)];
        case 5: {
            UIColor *base = self.artworkColor ?: [IKPrefs shared].accent;
            CGFloat h = 0, sat = 0, b = 0, a = 0;
            if (![base getHue:&h saturation:&sat brightness:&b alpha:&a]) return @[base, [UIColor whiteColor], base];
            UIColor *(^shift)(CGFloat) = ^UIColor *(CGFloat d) {
                CGFloat hue = h + d;
                hue -= floor(hue);
                return [UIColor colorWithHue:hue saturation:MAX(0.35, sat) brightness:MAX(0.9, b) alpha:1];
            };
            return @[base, shift(0.08), [UIColor colorWithHue:h saturation:sat * 0.35 brightness:1 alpha:1], shift(-0.08)];
        }
        default: return @[IKHex(0x35F2C5), IKHex(0x4AA8FF), IKHex(0xB36BFF), IKHex(0xFF6BD6)];
    }
}

// 内容的大类：音乐（紧凑、歌词、悬挂歌词）、通知、录屏。换大类时旧内容淡出、胶囊收一下再弹出
static NSInteger IKStateKind(IKState state) {
    switch (state) {
        case IKStateNotif: return 1;
        case IKStateRecord: return 2;
        default: return 0;
    }
}

- (void)recordPlaybackView {
    if (self.demoActive || self.demoRetracting || (self.previewHasNotification && !self.notifActive)) return;
    IKIslandView *island = self.island;
    IKState state = self.shownState == IKStateHidden && !self.hideInFlight ? IKStateHidden : island.state;
    NSUInteger lyricRow = state == IKStateLyric ? (island.lyricLines >= 2 ? 2 : 1) : state == IKStateLyricHang ? 1 : 0;
    if (lyricRow) [island layoutIfNeeded];
    NSMutableDictionary *geometry = [[island playbackGeometryForLyricRow:lyricRow] mutableCopy];
    geometry[@"native"] = IKDiagnosticFrame([self systemIslandState].frame);
    CGRect cutout = [self cutoutRect];
    id<UICoordinateSpace> screen = self.container.window.screen.coordinateSpace;
    if (screen) cutout = [self.container convertRect:cutout toCoordinateSpace:screen];
    geometry[@"cutoutBottom"] = @(CGRectGetMaxY(cutout));
    [[IKMusicCenter shared] recordHUDPlaybackState:state hiddenRows:island.hiddenTextRows
                                           visible:island.isTextContentVisible lyricText:island.showsLyricText lyricRow:lyricRow geometry:geometry];
}

- (void)update {
    // 关掉了“横屏时消息飞过屏幕”、通知总开关或运行开关，或者已经不是横屏：还在飞的和排队的一起收掉
    if (self.flyStage) {
        IKPrefs *flyPrefs = [IKPrefs shared];
        self.flyStage.alpha = flyPrefs.landscapeFlyOpacity / 100;
        self.flyStage.liquidGlass = flyPrefs.liquidGlass;
        self.flyStage.glassTintPercent = flyPrefs.landscapeGlassTintPercent;
        if (![self fliesInLandscape] || !flyPrefs.enabled || !flyPrefs.notifEnabled) [self.flyStage removeAllItems];
    }
    if (!self.island) return;
    if (self.pendingBeads && ![self canDisplayBeads:self.pendingBeads]) self.pendingBeads = nil;
    if (self.beads && ![self canDisplayBeads:self.beadDelivery]) {
        IKBeadDelivery *next = self.pendingBeads;
        [self clearBeads];
        if (next) { [self showBeadDelivery:next]; return; }
    }
    [self updateIsland];
    [self refreshBeadGeometry];
    [self recordPlaybackView];
}

- (void)updateIsland {
    IKPrefs *p = [IKPrefs shared];
    IKMusicCenter *m = [IKMusicCenter shared];

    // 默认播放样式变了：紧凑态默认收起，歌词态和悬挂歌词默认展开
    if (self.configuredStyle != p.musicStyle) {
        self.configuredStyle = p.musicStyle;
        self.currentStyle = p.musicStyle;
    }
    if (self.renderedLyricShift != p.lyricShift) {
        self.renderedLyricShift = p.lyricShift;
        [m refreshLyricTiming];
        if (m.lyricsBridgeActive) [self.island invalidateLyricProgress];
    }
    // 系统岛展开时（长按、来电等）让开：那时用户要看、要点的是系统岛
    BOOL usable = p.enabled && !self.suspended && [self isPortrait] && ![self systemIslandState].expanded
        && CFAbsoluteTimeGetCurrent() >= self.yieldUntil;
    if ((self.notificationTouchToken || self.notificationDragToken) && (!usable || ![self swipeableNotificationToken]))
        [self resetNotificationDrag];
    BOOL musicOn = usable && (p.lyricEnabled || p.spinEnabled) && m.hasTrack
        && (m.isPlaying || CFAbsoluteTimeGetCurrent() < self.pauseGraceUntil);
    BOOL preview = usable && !self.notifActive && !self.previewScreenLocked &&
                   self.notificationPreviewLease.fireDate.timeIntervalSinceNow > 0;
    if (self.previewHasNotification && !preview && !self.notifActive) {
        [self snapHidden];
        self.shownState = IKStateHidden;
    }
    self.previewHasNotification = preview;
    BOOL demo = !preview && usable && self.demoActive && !self.notifActive;
    BOOL recordOn = usable && self.screenRecording && p.recordIndicator;

    IKState styled = self.currentStyle == 1 ? IKStateMusicCompact
        : (self.currentStyle == 2 ? IKStateLyricHang : IKStateLyric);
    IKState target = IKStateHidden;
    if (preview || (usable && self.notifActive)) target = IKStateNotif;
    else if (self.beads && musicOn) target = IKStateMusicCompact;
    else if (demo) target = IKStateLyric;
    else if (self.demoRetracting) target = IKStateHidden;
    else if (musicOn) target = p.lyricEnabled ? styled : IKStateMusicCompact;
    else if (recordOn) target = IKStateRecord;

    if (p.liquidGlass && musicOn && self.island.alpha > 0 && self.shownState != IKStateHidden &&
        target != IKStateHidden && target != self.shownState && IKStateKind(self.shownState) == 0 && IKStateKind(target) == 0) {
        [self.island prepareForGlassStyleChange];
    }
    // 换一类内容（音乐 ↔ 通知 ↔ 录屏）：在换文字之前给旧内容拍一张快照淡出，新内容随胶囊变形淡入
    BOOL kindChanged = target != IKStateHidden && self.shownState != IKStateHidden &&
        IKStateKind(target) != IKStateKind(self.shownState);
    if (kindChanged && !preview) [self.island crossfadeContent];
    // 内容
    CGRect frame = [self frameForState:target musicOn:musicOn];
    self.island.accent = p.accent;
    // 悬挂歌词只有一行：歌词本身，不显示歌名
    self.island.lyricLines = (target == IKStateLyricHang) ? 1 : p.lyricLines;
    self.island.recording = recordOn;
    // 悬挂歌词里的封面：开着“封面转动”就是会转的圆形唱片，关掉才是不转的方形专辑图
    self.island.hangSquareCover = !p.spinEnabled;
    self.island.glowColors = [self glowColorsForPreset:p.glowPreset];
    self.island.glowSeconds = p.glowSeconds;
    self.island.backlightRadius = p.backlightRadius;
    self.island.glowBorder = p.glowBorder;
    self.island.glowBacklight = p.glowBacklight;
    self.island.lyricAlignment = p.lyricAlignment;
    self.island.lyricOffsetX = p.lyricOffsetX;
    self.island.lyricOffsetY = p.lyricOffsetY;
    // 贴合原生岛时胶囊的上沿是“原生岛上沿 − 外扩”，不是 coverBaseRect 的上沿，开孔下沿在胶囊里的位置按实际的 frame 算
    BOOL fitted = [self fitsSystemIslandForState:target];
    CGRect cutoutForText = [self cutoutRect];
    self.island.cutoutWidth = p.cutoutWidth + 2 * fabs(CGRectGetMidX(frame) - CGRectGetMidX(cutoutForText));
    CGFloat textBandBottom = fitted && target == IKStateLyricHang
        ? IKHangCutoutBottom(cutoutForText, [self systemIslandState].frame) : CGRectGetMaxY(cutoutForText);
    self.island.cutoutBand = MAX(0, textBandBottom - frame.origin.y);
    // 只有录屏时胶囊挂在系统岛下面，是个独立的小胶囊，不用避让开孔（从它收起的那一下也按独立胶囊处理）
    BOOL hanging = target == IKStateRecord || (target == IKStateHidden && self.shownState == IKStateRecord);
    self.island.coversCutout = (p.placement != 0) && !hanging && CGRectIntersectsRect(frame, cutoutForText);
    self.island.fitInset = fitted && ![self capsuleAdjustmentForState:target] && self.island.coversCutout ? IKFitMargin : 0;
    if (self.island.liquidGlass && !p.liquidGlass) [IKPrefs log:@"glass material=classic"];
    self.island.liquidGlass = p.liquidGlass;
    self.island.glassSurface.tintPercent = p.glassTintPercent;
    self.island.glassSurface.optics = p.glassOptics;
    if (p.liquidGlass) {
        IKSystemIslandState system = [self systemIslandState];
        id<UICoordinateSpace> screen = self.container.window.screen.coordinateSpace;
        CGRect native = system.known ? system.frame : cutoutForText;
        if (system.known && screen) native = [self.container convertRect:native fromCoordinateSpace:screen];
        self.island.nativeIslandFrame = native;
        self.island.hasNativeActivity = system.known && !CGRectContainsRect(CGRectInset(cutoutForText, -2, -2), native);
    }
    self.island.cover.image = m.artwork;
    self.miniCover.image = m.artwork;
    self.miniCover.accent = p.accent;

    if (m.artwork != self.colorSourceImage) {
        self.colorSourceImage = m.artwork;
        self.artworkColor = [self dominantColorOfImage:m.artwork];
    }
    self.island.lyricColor = [self colorForMode:p.lyricColorMode custom:p.lyricColor];
    self.island.lyricBaseColor = p.lyricBaseColorMode == 3 ? nil : [self colorForMode:p.lyricBaseColorMode custom:p.lyricBaseColor];
    self.island.titleColor = [self colorForMode:p.titleColorMode custom:p.titleColor];
    self.island.artistColor = [self colorForMode:p.artistColorMode custom:p.artistColor];
    self.island.ringColor = [self colorForMode:p.ringColorMode custom:p.ringColor];
    self.island.notifTitleColor = p.notifTitleColor;
    self.island.notifMessageColor = p.notifMessageColor;
    self.island.lyricEffect = p.lyricEffect;
    self.island.lyricFontSize = p.lyricFontSize;
    self.island.lyricFontStyle = p.lyricFontStyle;

    BOOL playing = m.isPlaying || (demo && !musicOn);
    BOOL spin = p.spinEnabled && (playing || !p.pauseStopsSpin);
    [self.island.cover setSpinning:spin period:p.spinSeconds];
    [self.miniCover setSpinning:spin period:p.spinSeconds];
    [self.island setBarsAnimating:playing];

    if (target == IKStateNotif) {
        IKPortraitDelivery *delivery = self.liveNotification ?: self.testNotification;
        if (self.displayedNotification != delivery) {
            [self.island setNotifIcon:delivery.image appName:delivery.appName round:delivery.sender];
            self.displayedNotification = delivery;
        }
        [self.island setNotifTitle:delivery.title message:delivery.message];
    } else if (demo && !musicOn) {
        // 没有在放歌：用一句示例歌词，顺便能看到歌名和歌词各自的颜色、填色和滚动
        [self.island setLyricContextBefore:nil after:nil];
        [self.island setLyric:@"这是一句用来演示过渡动画和逐行填色效果的示例歌词"
                        title:@"歌名" artist:@"歌手" words:nil
                 lineDuration:1.8
                      elapsed:MAX(0, CFAbsoluteTimeGetCurrent() - self.demoStartedAt - 0.3)
                      playing:YES];
    } else if (target == IKStateLyric || target == IKStateLyricHang) {
        [self refreshLyricText];
    }
    if (target == IKStateRecord) self.island.recordElapsed = CFAbsoluteTimeGetCurrent() - self.recordingStartedAt;
    [self setRecordTimerRunning:(target == IKStateRecord)];
    BOOL musicShown = (target == IKStateLyric || target == IKStateLyricHang || target == IKStateMusicCompact)
        && !(demo && !musicOn);
    if (target != IKStateHidden) self.island.showsProgress = p.progressRing && musicShown && m.duration > 0;
    if (musicShown && m.duration > 0) self.island.progress = [m currentElapsed] / m.duration;
    [self setLyricTimerRunning:(musicShown && m.isPlaying)];

    // 下挂模式里系统岛自己还在显示音乐，不需要旁边的小封面。
    // 覆盖模式下，胶囊为了盖住系统岛被加宽到右边放不下小封面时也不显示
    CGRect cutout = [self cutoutRect];
    CGRect mini = CGRectMake(CGRectGetMaxX(frame) + 6, cutout.origin.y, cutout.size.height, cutout.size.height);
    BOOL showMini = (target == IKStateNotif) && musicOn && (p.placement != 0)
        && CGRectGetMaxX(mini) <= [self screenWidth] - 4;
    self.miniHolder.layer.cornerRadius = cutout.size.height / 2;
    if (p.liquidGlass && showMini && !self.miniGlass) {
        self.miniGlass = [[IKGlassSurface alloc] initWithFrame:self.miniHolder.bounds];
        self.miniGlass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.miniHolder insertSubview:self.miniGlass belowSubview:self.miniCover];
        self.miniHolder.backgroundColor = UIColor.clearColor;
    } else if (!p.liquidGlass && self.miniGlass) {
        [self.miniGlass removeFromSuperview];
        self.miniGlass = nil;
        self.miniHolder.backgroundColor = UIColor.blackColor;
    }
    self.miniGlass.tintPercent = p.glassTintPercent;
    self.miniGlass.optics = p.glassOptics;
    self.miniCover.frame = CGRectInset(CGRectMake(0, 0, cutout.size.height, cutout.size.height), 5, 5);
    if (self.miniHolder.alpha == 0) self.miniHolder.frame = mini;
    void (^settleMini)(void) = ^{
        self.miniHolder.frame = mini;
        self.miniHolder.alpha = showMini ? 1 : 0;
    };

    IKState previous = self.shownState;
    BOOL sameGeometry = previous == target && CGRectEqualToRect(frame, self.targetFrame) && showMini == self.targetShowsMini;
    self.shownState = target;
    self.targetFrame = frame;
    self.targetShowsMini = showMini;

    if (target == IKStateHidden) {
        // 校准：在开孔位置画出覆盖范围的描边，方便在设置里对着真正的系统岛调大小
        double remaining = p.calibrateUntil - [NSDate date].timeIntervalSince1970;
        if (usable && p.placement != 0 && remaining > 0) {
            CGRect base = [self coverBaseRect];
            [self snapIsland:^(IKIslandView *island) {
                island.outlineOnly = YES;
                island.frame = base;
                island.alpha = 1;
                island.contentAlpha = 0;
            }];
            self.outlineShown = YES;
            self.miniHolder.alpha = 0;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((MIN(remaining, 600) + 0.1) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{ [self update]; });
            return;
        }
        if (self.outlineShown || (previous == IKStateHidden && self.island.alpha == 0)) {
            [self snapHidden];
            return;
        }
        if (self.hideInFlight) return; // 已经在收起了，等它收完
        self.hideInFlight = YES;
        [self vanishWithDuration:0.32 completion:^{
            if (self.shownState != IKStateHidden) return;
            [self snapHidden];
            [self recordPlaybackView];
        }];
        return;
    }

    if (sameGeometry) return;
    if (self.outlineShown) [self snapHidden];
    BOOL fromHidden = (previous == IKStateHidden || self.island.alpha == 0);

    if (preview) {
        [self snapIsland:^(IKIslandView *island) {
            island.state = IKStateNotif;
            island.frame = frame;
            island.alpha = 1;
            island.contentAlpha = 1;
            settleMini();
        }];
    } else if (fromHidden) {
        [self appearToState:target frame:frame alongside:settleMini];
    } else if (IKStateKind(previous) != IKStateKind(target)) {
        // 音乐和通知（或录屏提示）互相切换：收一下再按所选风格弹出来，见 switchToState:
        [self switchToState:target frame:frame alongside:settleMini];
    } else if (p.liquidGlass && musicShown && IKStateKind(previous) == 0) {
        self.transitionToken++; // retire a pending completion from a prior UIKit resize
        self.island.state = target;
        self.island.contentAlpha = 1;
        self.island.alpha = 1;
        [self.island morphGlassToFrame:frame];
        settleMini();
    } else {
        [self resizeTo:target frame:frame duration:0.45 damping:[self damping:0.78 toward:frame]
              velocity:0.4 alongside:settleMini];
    }
}

@end
