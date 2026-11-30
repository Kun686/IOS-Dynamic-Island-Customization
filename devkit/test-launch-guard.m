// 插件的启动保护（0.7.16）：连续两次“开始工作后很快就没了”，下一次启动插件什么都不做。
// 单独一个程序，不连本机套接字：sh devkit/test-players.sh 最先跑它
#import <Foundation/Foundation.h>
#import "IKHostModel.h"

static int checks;
static void check(BOOL ok, const char *what) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", what); exit(1); }
    checks++;
}

@interface NSObject (IKLaunchGuardTesting)
- (BOOL)beginLaunchGuard;
- (void)markLaunch:(NSString *)state;
- (void)start;
@end

static id plugin(NSURL *folder) {
    id player = [NSClassFromString(@"IKPlayerLyrics") new];
    [player setValue:[folder URLByAppendingPathComponent:@"lyrics.plist"] forKey:@"file"];
    return player;
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    if (argc != 2) return 2;
    NSString *build = @"1.0";
    double t = 1000000;
    NSDictionary *(^left)(NSString *, NSInteger) = ^(NSString *state, NSInteger streak) {
        return @{@"build":build, @"state":state, @"streak":@(streak), @"wall":@(t)};
    };
    NSDictionary *first = IKLaunchGuardNext(nil, build, t);
    check([first isEqual:@{@"build":build, @"state":@"init", @"streak":@0, @"wall":@(t)}], "a first launch works normally and starts in init");
    NSDictionary *second = IKLaunchGuardNext(left(@"starting", 0), build, t + 5);
    check([second[@"state"] isEqual:@"init"] && [second[@"streak"] isEqual:@1], "one early death is remembered but the plugin still works");
    NSDictionary *third = IKLaunchGuardNext(left(@"starting", 1), build, t + 10);
    check([third[@"state"] isEqual:@"safe"] && [third[@"since"] isEqual:@(t + 10)], "two early deaths in a row put the plugin to rest");
    // 审查 #313：停在构造函数里（init）也算一次
    check([IKLaunchGuardNext(left(@"init", 0), build, t)[@"streak"] isEqual:@1] && [IKLaunchGuardNext(left(@"init", 1), build, t)[@"state"] isEqual:@"safe"],
          "a run that died inside the constructor counts as well");
    check([IKLaunchGuardNext(left(@"init", 1), build, t)[@"state"] isEqual:@"safe"] && [IKLaunchGuardNext(left(@"starting", 1), build, t)[@"state"] isEqual:@"safe"],
          "a constructor death and a start-up death add up");
    NSDictionary *resting = IKLaunchGuardNext(third, build, t + 600);
    check([resting[@"state"] isEqual:@"safe"] && [resting[@"since"] isEqual:@(t + 10)], "it keeps resting on the following launches");
    NSDictionary *retry = IKLaunchGuardNext(resting, build, t + 10 + IKLaunchGuardRest);
    check([retry[@"state"] isEqual:@"init"] && [retry[@"streak"] isEqual:@1], "after the rest it tries once more");
    check([IKLaunchGuardNext(left(@"starting", 1), build, t)[@"state"] isEqual:@"safe"], "a retry that dies early goes straight back to rest");
    check([IKLaunchGuardNext(third, build, t - 50)[@"state"] isEqual:@"init"], "a clock set back does not keep it resting forever");
    NSDictionary *afterBackground = IKLaunchGuardNext(left(@"loaded", 1), build, t + 1);
    check([afterBackground[@"state"] isEqual:@"init"] && [afterBackground[@"streak"] isEqual:@1],
          "a run that ended before the plugin started working is neither counted nor forgiven");
    // 审查 #313：观察期内退到后台 / 被关掉，不算失败，也不清零
    NSDictionary *afterLeaving = IKLaunchGuardNext(left(@"left", 1), build, t + 1);
    check([afterLeaving[@"state"] isEqual:@"init"] && [afterLeaving[@"streak"] isEqual:@1], "leaving before the watch period is over does not clear the count");
    check([IKLaunchGuardNext(left(@"stable", 1), build, t + 1)[@"streak"] isEqual:@0], "only a stable run clears the count");
    check([IKLaunchGuardNext(third, @"1.1", t + 20)[@"state"] isEqual:@"init"] && [IKLaunchGuardNext(left(@"starting", 1), @"1.1", t)[@"streak"] isEqual:@0],
          "a different plugin build starts over");
    check([IKLaunchGuardNext((id)@"junk", build, t)[@"state"] isEqual:@"init"] &&
          [IKLaunchGuardNext(@{@"build":build, @"state":@7, @"streak":@"x"}, build, t)[@"streak"] isEqual:@0], "a damaged record is treated as none");

    // 插件里的走法：记录落在播放器自己的目录里，每次启动一个新的对象
    NSURL *folder = [[NSURL fileURLWithPath:@(argv[1])] URLByAppendingPathComponent:@"guard"];
    [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
    NSURL *file = [folder URLByAppendingPathComponent:@"launch-guard.plist"];
    NSDictionary *(^record)(void) = ^{ return [NSDictionary dictionaryWithContentsOfURL:file]; };
    id one = plugin(folder);
    check([one beginLaunchGuard] && [record()[@"state"] isEqual:@"init"], "first launch: the record is on disk before anything else is done");
    [one markLaunch:@"starting"];
    check([record()[@"state"] isEqual:@"init"], "states cannot be skipped: starting only follows loaded");
    id oneAgain = plugin(folder);   // 上一次停在 init：构造函数没做完
    check([oneAgain beginLaunchGuard] && [record()[@"streak"] isEqual:@1], "a launch after a constructor death still works, once");
    [oneAgain markLaunch:@"loaded"];
    [oneAgain markLaunch:@"starting"];
    [oneAgain markLaunch:@"stable"];
    check([record()[@"state"] isEqual:@"stable"] && [record()[@"streak"] isEqual:@0], "surviving the watch period clears the count");
    [oneAgain markLaunch:@"left"];
    [oneAgain markLaunch:@"starting"];
    check([record()[@"state"] isEqual:@"stable"], "a stable run stays stable");
    id two = plugin(folder);
    check([two beginLaunchGuard] && [record()[@"streak"] isEqual:@0], "the launch after a stable run starts clean");
    [two markLaunch:@"loaded"];
    [two markLaunch:@"starting"];
    id three = plugin(folder);   // 停在 starting：开始工作后很快没了
    check([three beginLaunchGuard] && [record()[@"streak"] isEqual:@1], "second launch after an early death still works");
    [three markLaunch:@"loaded"];
    [three markLaunch:@"starting"];
    id four = plugin(folder);
    check(![four beginLaunchGuard] && [record()[@"state"] isEqual:@"safe"], "third launch: the plugin stays out of the way");
    [four markLaunch:@"loaded"];
    [four markLaunch:@"stable"];
    check([record()[@"state"] isEqual:@"safe"], "a resting plugin does not change its record");
    check(![plugin(folder) beginLaunchGuard], "and keeps resting on the next launch");
    NSMutableDictionary *old = [record() mutableCopy];
    old[@"since"] = @(NSDate.date.timeIntervalSince1970 - IKLaunchGuardRest - 60);
    [old writeToURL:file atomically:YES];
    id five = plugin(folder);
    check([five beginLaunchGuard] && [record()[@"state"] isEqual:@"init"] && [record()[@"streak"] isEqual:@1], "after the rest it works again");
    [five markLaunch:@"loaded"];
    // 真的走一遍插件开始工作的入口：先落下 starting；观察期内退到后台只是 left，回到前台接着观察
    [five start];
    check([record()[@"state"] isEqual:@"starting"], "the plugin marks starting when it begins its work");
    [NSNotificationCenter.defaultCenter postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    check([record()[@"state"] isEqual:@"left"] && [record()[@"streak"] isEqual:@1], "going to the background inside the watch period is not a stable run");
    [NSNotificationCenter.defaultCenter postNotificationName:@"UIApplicationWillEnterForegroundNotification" object:nil];
    check([record()[@"state"] isEqual:@"starting"], "back in the foreground the watch goes on");
    // 这时没了：下一次启动把它算上，连同之前那一次，直接歇着
    check(![plugin(folder) beginLaunchGuard] && [record()[@"state"] isEqual:@"safe"], "a death after coming back is counted");
    printf("Plugin launch guard: %d checks passed\n", checks);
    return 0;
} }
