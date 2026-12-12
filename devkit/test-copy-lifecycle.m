#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

static NSString *fixtureRoot;
#import "IKPrefs.h"
#undef IKDataDir
#undef IKPrefsPath
#define IKDataDir fixtureRoot
#define IKPrefsPath [fixtureRoot stringByAppendingPathComponent:@"prefs.plist"]
#import "../sources/IKPrefs.m"
#import "../sources/MainApplicationDelegate.mm"

@implementation RootViewController
+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag {}
- (void)reloadMainButtonState {}
@end
@implementation IKSettingsFactory
+ (UIViewController *)makeSettingsViewController { return [UIViewController new]; }
+ (void)prepareSettingsSurface:(UIView *)surface page:(UIViewController *)page {}
@end
static BOOL running = NO;
BOOL IsHUDEnabled(void) { return running; }
void SetHUDEnabled(BOOL enabled) { running = enabled; }

@interface IKLifecycleApplication : NSObject
@property(nonatomic) UIApplicationState applicationState;
@end
@implementation IKLifecycleApplication
- (BOOL)isProtectedDataAvailable { return YES; }
@end

static void require(BOOL ok, NSString *message) {
    if (!ok) [NSException raise:@"Lifecycle fixture" format:@"%@", message];
}

// Exercise the actual settings delegate with both a fresh directory and
// an unlocked lock file left by the last release.
int main(void) { @autoreleasepool {
    char scratch[] = "/tmp/ik-life-XXXXXX";
    if (!mkdtemp(scratch)) return 2;
    fixtureRoot = @(scratch);
    NSString *folder = [fixtureRoot stringByAppendingPathComponent:@"CodeCopy"];
    NSString *lock = [folder stringByAppendingPathComponent:@"ls.lock"];
    NSString *node = [folder stringByAppendingPathComponent:@"ls"];
    IKLifecycleApplication *state = [IKLifecycleApplication new];
    UIApplication *app = (id)state;
    id<UIApplicationDelegate> delegate = [MainApplicationDelegate new];
    @try {
        BOOL (^openURL)(NSString *) = ^BOOL(NSString *address) {
            return [delegate application:app openURL:[NSURL URLWithString:address] options:@{}];
        };
        require(openURL(@"islandkit://on") && running, @"start from the new scheme");
        require(openURL(@"islandkit://off") && !running, @"stop from the new scheme");
        require(openURL(@"islandkit://toggle") && running, @"toggle from the new scheme");
        require(!openURL(@"trollspeed://off") && !openURL(@"islandkit://unknown") && running, @"ignore retired or unknown commands");
        running = NO;
        puts("URL scheme: islandkit on/off/toggle, retired scheme and unknown action passed");
        for (NSUInteger visit = 0; visit < 3; visit++) {
            if (visit == 1) {
                require([NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:nil],
                        @"create legacy directory");
                require([NSData.data writeToFile:lock atomically:YES], @"create old lock file");
            }
            state.applicationState = UIApplicationStateActive;
            [delegate applicationWillEnterForeground:app];
            [delegate applicationDidBecomeActive:app];
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.015, false);
            require(access(node.fileSystemRepresentation, F_OK) != 0 && errno == ENOENT, @"settings started the retired copy receiver");
            if (visit == 0) {
                require(access(folder.fileSystemRepresentation, F_OK) != 0 && errno == ENOENT, @"fresh launch created the copy directory");
            } else {
                int fd = open(lock.fileSystemRepresentation, O_RDONLY);
                BOOL available = fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0;
                if (fd >= 0) close(fd);
                require(available, @"foreground acquired the legacy copy lock");
            }
            state.applicationState = UIApplicationStateInactive;
            if ([delegate respondsToSelector:@selector(applicationWillResignActive:)]) [delegate applicationWillResignActive:app];
            state.applicationState = UIApplicationStateBackground;
            [delegate applicationDidEnterBackground:app];
        }
        puts("Settings lifecycle: fresh and upgraded launches, three foreground/background cycles, no copy receiver or lock acquired");
    } @catch (NSException *exception) {
        fprintf(stderr, "FAIL %s\n", exception.reason.UTF8String);
        return 1;
    } @finally {
        [NSFileManager.defaultManager removeItemAtPath:fixtureRoot error:nil];
    }
    return 0;
} }
