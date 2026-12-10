//
//  MainApplicationDelegate.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import "MainApplicationDelegate.h"
#import "MainApplication.h"
#import "RootViewController.h"
#import "IKForegroundCopy.h"
#import "IKBeadCopy.h"
#import "IKPrefs.h"

#import "HUDHelper.h"
#import "TrollSpeed-Swift.h"

@implementation MainApplicationDelegate {
    RootViewController *_rootViewController;
    IKLocalSocketListener *_copyListener;
    NSUInteger _copyActivation;
}

- (instancetype)init {
    if (self = [super init]) {
        log_debug(OS_LOG_DEFAULT, "- [MainApplicationDelegate init]");
    }
    return self;
}

- (BOOL)application:(UIApplication *)application openURL:(nonnull NSURL *)url options:(nonnull NSDictionary<UIApplicationOpenURLOptionsKey,id> *)options
{
    if ([url.scheme isEqualToString:@"trollspeed"]) {
        if ([url.host isEqualToString:@"toggle"]) {
            [self setupAndNotifyToggleHUDAfterLaunchWithAction:nil];
            return YES;
        } else if ([url.host isEqualToString:@"on"]) {
            [self setupAndNotifyToggleHUDAfterLaunchWithAction:kToggleHUDAfterLaunchNotificationActionToggleOn];
            return YES;
        } else if ([url.host isEqualToString:@"off"]) {
            [self setupAndNotifyToggleHUDAfterLaunchWithAction:kToggleHUDAfterLaunchNotificationActionToggleOff];
            return YES;
        }
    }
    return NO;
}

- (void)application:(UIApplication *)application performActionForShortcutItem:(UIApplicationShortcutItem *)shortcutItem completionHandler:(void (^)(BOOL succeeded))completionHandler
{
    if ([shortcutItem.type isEqualToString:@"com.YiChen.LDDMH.shortcut.toggle-hud"])
    {
        [self setupAndNotifyToggleHUDAfterLaunchWithAction:nil];
    }
}

- (void)setupAndNotifyToggleHUDAfterLaunchWithAction:(NSString *)action
{
    if (!_rootViewController) {
        // IslandKit 界面下没有原来的主界面，快捷方式和 URL 直接开关悬浮进程
        if ([action isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOn]) SetHUDEnabled(YES);
        else if ([action isEqualToString:kToggleHUDAfterLaunchNotificationActionToggleOff]) SetHUDEnabled(NO);
        else SetHUDEnabled(!IsHUDEnabled());
        return;
    }
    [RootViewController setShouldToggleHUDAfterLaunch:YES];
    if (action) {
        [[NSNotificationCenter defaultCenter] postNotificationName:kToggleHUDAfterLaunchNotificationName object:nil userInfo:@{
            kToggleHUDAfterLaunchNotificationActionKey: action,
        }];
    } else {
        [[NSNotificationCenter defaultCenter] postNotificationName:kToggleHUDAfterLaunchNotificationName object:nil];
    }
}

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary <UIApplicationLaunchOptionsKey, id> *)launchOptions {
    log_debug(OS_LOG_DEFAULT, "- [MainApplicationDelegate application:%{public}@ didFinishLaunchingWithOptions:%{public}@]", application, launchOptions);

    self.window = [[UIWindow alloc] initWithFrame:[[UIScreen mainScreen] bounds]];
    if (@available(iOS 16.0, *)) {
        // IslandKit：直接进入自己的界面，不再经过 TrollSpeed 原来的主界面
        [self.window setRootViewController:[IKSettingsFactory makeSettingsViewController]];
        [self prepareSettingsWindow];
    } else {
        _rootViewController = [[RootViewController alloc] init];
        [self.window setRootViewController:_rootViewController];
    }
    [self.window makeKeyAndVisible];

    return YES;
}

- (void)prepareSettingsWindow {
    if (@available(iOS 16.0, *)) {
        UIViewController *page = self.window.rootViewController;
        if (page) [IKSettingsFactory prepareSettingsSurface:self.window page:page];
    }
}

- (void)applicationWillEnterForeground:(UIApplication *)application {
    [self prepareSettingsWindow];
}

- (void)stopCopyListener {
    if (!_copyListener) return;
    ++_copyActivation;
    [_copyListener invalidate];
    _copyListener = nil;
}

- (void)applicationWillResignActive:(UIApplication *)application {
    [self stopCopyListener];
}

- (void)applicationDidEnterBackground:(UIApplication *)application {
    [self stopCopyListener];
    // UIKit snapshots the settings window after this callback returns.
    [self prepareSettingsWindow];
}

- (void)applicationDidBecomeActive:(UIApplication *)application {
    log_debug(OS_LOG_DEFAULT, "- [MainApplicationDelegate applicationDidBecomeActive:%{public}@]", application);

    __weak typeof(self) weakSelf = self;
    if (!_copyListener) {
        NSUInteger activation = ++_copyActivation;
        _copyListener = IKListenForCodeCopy(IKForegroundCopyDirectory, ^NSUInteger{
            MainApplicationDelegate *owner = weakSelf;
            if (!owner || owner->_copyActivation != activation ||
                application.applicationState != UIApplicationStateActive || !application.protectedDataAvailable) return 0;
            return activation;
        }, ^BOOL(NSString *code, BOOL sample) {
            IKPrefs *prefs = IKPrefs.shared;
            [prefs reload];
            if (!prefs.enabled || (prefs.beadHideCaptured && UIScreen.mainScreen.isCaptured)) return NO;
            if (sample) {
                uint64_t nonce = IKBeadTestNonce();
                if (!IKBeadSampleAllowsForeground(nonce) || !IKBeadMatchesSample(nonce, code)) return NO;
            } else if (!prefs.beadsEnabled || !prefs.beadTapCopy) return NO;
            return [IKWriteCodeText(code) isEqualToString:@"written"];
        });
    }
    dispatch_async(dispatch_get_main_queue(), ^(void) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        [strongSelf->_rootViewController reloadMainButtonState];
    });
}

@end
