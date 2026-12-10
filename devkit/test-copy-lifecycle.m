#import "IKForegroundCopy.h"
#import "IKBeadCopy.h"
#include <fcntl.h>
#include <spawn.h>
#include <sys/file.h>
#include <sys/wait.h>

extern char **environ;
static NSURL *directory;
static NSUInteger writes;
static NSString *fixtureWrite(NSString *text) {
    if (![text isEqual:@"0aB012"]) return @"unexpected";
    writes++;
    return @"written";
}

// Exercise the shipping UIApplicationDelegate against a short-lived socket
// directory, real preferences parser, synthetic code and isolated writer.
#undef IKDataDir
#undef IKPrefsPath
#define IKDataDir directory.path
#define IKPrefsPath [IKDataDir stringByAppendingPathComponent:@"prefs.plist"]
#import "../sources/IKPrefs.m"
#undef IKForegroundCopyDirectory
#define IKForegroundCopyDirectory directory
#define IKWriteCodeText fixtureWrite
#import "../sources/MainApplicationDelegate.mm"

@implementation RootViewController
+ (void)setShouldToggleHUDAfterLaunch:(BOOL)flag {}
- (void)reloadMainButtonState {}
@end
@implementation IKSettingsFactory
+ (UIViewController *)makeSettingsViewController { return [UIViewController new]; }
+ (void)prepareSettingsSurface:(UIView *)surface page:(UIViewController *)page {}
@end
BOOL IsHUDEnabled(void) { return NO; }
void SetHUDEnabled(BOOL enabled) {}

@interface IKLifecycleApplication : NSObject
@property(nonatomic) UIApplicationState applicationState;
@end
@implementation IKLifecycleApplication
- (BOOL)isProtectedDataAvailable { return YES; }
@end

static void require(BOOL ok, NSString *message) {
    if (!ok) [NSException raise:@"Lifecycle fixture" format:@"%@", message];
}

// 0 means available, 1 means another process holds the lock.
static int probe(const char *path) {
    int fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return 2;
    int result = flock(fd, LOCK_EX | LOCK_NB) == 0 ? 0 : errno == EWOULDBLOCK ? 1 : 2;
    close(fd);
    return result;
}

static int lockStatus(char *executable) {
    char *args[] = {executable, "--probe", (char *)[directory URLByAppendingPathComponent:@"ls.lock"].fileSystemRepresentation, NULL};
    pid_t child;
    if (posix_spawn(&child, executable, NULL, NULL, args, environ)) return 2;
    int status;
    return waitpid(child, &status, 0) == child && WIFEXITED(status) ? WEXITSTATUS(status) : 2;
}

static void pump(void) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.005, false); }
static double now(void) { return NSProcessInfo.processInfo.systemUptime; }
static int nextByte(int fd) {
    double deadline = now()+1.5;
    while (now() < deadline) {
        uint8_t value;
        ssize_t n = recv(fd, &value, 1, 0);
        if (n == 1) return value;
        if (!n || (errno != EAGAIN && errno != EINTR)) return -1;
        pump();
    }
    return -1;
}
static int connectClient(void) {
    int fd = IKConnectLocalSocket(directory, now()+0.5, NULL);
    require(fd >= 0, @"active listener must accept connections");
    return fd;
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 3 && !strcmp(argv[1], "--probe")) return probe(argv[2]);
    char scratch[] = "/tmp/ik-life-XXXXXX";
    if (!mkdtemp(scratch)) return 2;
    directory = [NSURL fileURLWithPath:@(scratch) isDirectory:YES];
    int pending = -1, queued = -1, fresh = -1;
    @try {
        require([@{@"enabled":@YES, @"beadsEnabled":@YES, @"beadTapCopy":@YES, @"beadHideCaptured":@NO}
                 writeToFile:IKPrefsPath atomically:YES], @"write fixture preferences");
        IKLifecycleApplication *state = [IKLifecycleApplication new];
        UIApplication *app = (id)state;
        id<UIApplicationDelegate> delegate = [MainApplicationDelegate new];
        state.applicationState = UIApplicationStateActive;
        [delegate applicationDidBecomeActive:app];
        [delegate applicationDidBecomeActive:app];
        require(lockStatus(argv[0]) == 1, @"foreground listener must own its exclusive lock");
        pending = connectClient();
        require(nextByte(pending) == 'R', @"prepare a copy before leaving foreground");
        queued = connectClient();
        state.applicationState = UIApplicationStateInactive;
        if ([delegate respondsToSelector:@selector(applicationWillResignActive:)]) [delegate applicationWillResignActive:app];
        require(lockStatus(argv[0]) == 0, @"independent process could not lock ls.lock when willResignActive returned");
        NSURL *node = [directory URLByAppendingPathComponent:@"ls"];
        require(access(node.fileSystemRepresentation, F_OK) < 0 && errno == ENOENT, @"inactive listener still reachable");
        state.applicationState = UIApplicationStateBackground;
        [delegate applicationDidEnterBackground:app];
        require(lockStatus(argv[0]) == 0, @"lock held during suspension");
        state.applicationState = UIApplicationStateActive;
        [delegate applicationDidBecomeActive:app];
        struct stat before, after;
        require(lstat(node.fileSystemRepresentation, &before) == 0 && lockStatus(argv[0]) == 1, @"immediate reactivation failed to rebind");
        IKCopyFrame frame = {.kind='L', .length=6, .characters="0aB012"};
        send(pending, &frame, sizeof(frame), 0);
        require(nextByte(pending) != 'Y' && nextByte(queued) != 'R' && !writes, @"old prepared or queued request crossed activations");
        fresh = connectClient();
        require(nextByte(fresh) == 'R' && send(fresh, &frame, sizeof(frame), 0) == sizeof(frame) &&
                nextByte(fresh) == 'Y' && writes == 1, @"fresh copy did not reach the foreground writer exactly once");
        require(lstat(node.fileSystemRepresentation, &after) == 0 && before.st_ino == after.st_ino &&
                before.st_dev == after.st_dev && lockStatus(argv[0]) == 1, @"old cancellation disturbed the replacement");
        state.applicationState = UIApplicationStateBackground;
        [delegate applicationDidEnterBackground:app];
        [delegate applicationDidEnterBackground:app];
        require(lockStatus(argv[0]) == 0 && access(node.fileSystemRepresentation, F_OK) < 0,
                @"background fallback must synchronously release the listener, including on duplicate callbacks");
        puts("Copy lifecycle: child flock active=held resign=free background=free reactivated=held");
        puts("Stale prepared and queued connections rejected; replacement socket intact; fresh writes=1");
    } @catch (NSException *exception) {
        fprintf(stderr, "FAIL %s\n", exception.reason.UTF8String);
        return 1;
    } @finally {
        if (fresh >= 0) close(fresh);
        if (queued >= 0) close(queued);
        if (pending >= 0) close(pending);
        [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
    }
    return 0;
} }
