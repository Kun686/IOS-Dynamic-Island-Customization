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
    NSDictionary *first = IKLaunchGuardNext(nil, build, t);
    check([first isEqual:@{@"build":build, @"state":@"loaded", @"streak":@0, @"wall":@(t)}], "a first launch works normally");
    NSDictionary *died = @{@"build":build, @"state":@"starting", @"streak":@0, @"wall":@(t)};
    NSDictionary *second = IKLaunchGuardNext(died, build, t + 5);
    check([second[@"state"] isEqual:@"loaded"] && [second[@"streak"] isEqual:@1], "one early death is remembered but the plugin still works");
    NSDictionary *diedAgain = @{@"build":build, @"state":@"starting", @"streak":@1, @"wall":@(t + 6)};
    NSDictionary *third = IKLaunchGuardNext(diedAgain, build, t + 10);
    check([third[@"state"] isEqual:@"safe"] && [third[@"since"] isEqual:@(t + 10)], "two early deaths in a row put the plugin to rest");
    NSDictionary *resting = IKLaunchGuardNext(third, build, t + 600);
    check([resting[@"state"] isEqual:@"safe"] && [resting[@"since"] isEqual:@(t + 10)], "it keeps resting on the following launches");
    NSDictionary *retry = IKLaunchGuardNext(resting, build, t + 10 + IKLaunchGuardRest);
    check([retry[@"state"] isEqual:@"loaded"] && [retry[@"streak"] isEqual:@1], "after the rest it tries once more");
    NSDictionary *retryDied = @{@"build":build, @"state":@"starting", @"streak":@1, @"wall":@(t)};
    check([IKLaunchGuardNext(retryDied, build, t)[@"state"] isEqual:@"safe"], "a retry that dies early goes straight back to rest");
    check([IKLaunchGuardNext(third, build, t - 50)[@"state"] isEqual:@"loaded"], "a clock set back does not keep it resting forever");
    NSDictionary *background = @{@"build":build, @"state":@"loaded", @"streak":@1, @"wall":@(t)};
    NSDictionary *afterBackground = IKLaunchGuardNext(background, build, t + 1);
    check([afterBackground[@"state"] isEqual:@"loaded"] && [afterBackground[@"streak"] isEqual:@1],
          "a run that ended before the plugin started working is neither counted nor forgiven");
    NSDictionary *stable = @{@"build":build, @"state":@"stable", @"streak":@0, @"wall":@(t)};
    check([IKLaunchGuardNext(stable, build, t + 1)[@"streak"] isEqual:@0], "a stable run clears the count");
    check([IKLaunchGuardNext(third, @"1.1", t + 20)[@"state"] isEqual:@"loaded"] && [IKLaunchGuardNext(diedAgain, @"1.1", t)[@"streak"] isEqual:@0],
          "a different plugin build starts over");
    check([IKLaunchGuardNext((id)@"junk", build, t)[@"state"] isEqual:@"loaded"] &&
          [IKLaunchGuardNext(@{@"build":build, @"state":@7, @"streak":@"x"}, build, t)[@"streak"] isEqual:@0], "a damaged record is treated as none");

    // 插件里的走法：记录落在播放器自己的目录里，每次启动一个新的对象
    NSURL *folder = [[NSURL fileURLWithPath:@(argv[1])] URLByAppendingPathComponent:@"guard"];
    [NSFileManager.defaultManager removeItemAtURL:folder error:nil];
    NSURL *file = [folder URLByAppendingPathComponent:@"launch-guard.plist"];
    NSDictionary *(^record)(void) = ^{ return [NSDictionary dictionaryWithContentsOfURL:file]; };
    id one = plugin(folder);
    check([one beginLaunchGuard] && [record()[@"state"] isEqual:@"loaded"], "first launch: the record is written before anything else");
    [one markLaunch:@"starting"];
    check([record()[@"state"] isEqual:@"starting"], "starting is on disk before the plugin begins its work");
    id two = plugin(folder);   // 上一次停在 starting：没活过观察期
    check([two beginLaunchGuard] && [record()[@"streak"] isEqual:@1], "second launch after an early death still works");
    [two markLaunch:@"starting"];
    id three = plugin(folder);
    check(![three beginLaunchGuard] && [record()[@"state"] isEqual:@"safe"], "third launch: the plugin stays out of the way");
    [three markLaunch:@"starting"];
    check([record()[@"state"] isEqual:@"safe"], "a resting plugin does not change its record");
    check(![plugin(folder) beginLaunchGuard], "and keeps resting on the next launch");
    NSMutableDictionary *old = [record() mutableCopy];
    old[@"since"] = @(NSDate.date.timeIntervalSince1970 - IKLaunchGuardRest - 60);
    [old writeToURL:file atomically:YES];
    id four = plugin(folder);
    check([four beginLaunchGuard] && [record()[@"state"] isEqual:@"loaded"] && [record()[@"streak"] isEqual:@1], "after the rest it works again");
    [four markLaunch:@"starting"];
    [four markLaunch:@"stable"];
    check([record()[@"state"] isEqual:@"stable"] && [record()[@"streak"] isEqual:@0], "surviving the watch period clears the count");
    [four markLaunch:@"starting"];
    check([record()[@"state"] isEqual:@"stable"], "a stable run is not marked as starting again");
    id five = plugin(folder);
    check([five beginLaunchGuard] && [record()[@"streak"] isEqual:@0], "the launch after a stable run starts clean");
    // 真的走一遍插件开始工作的入口：先落下 starting，退到后台算稳定
    [five start];
    check([record()[@"state"] isEqual:@"starting"], "the plugin marks starting when it begins its work");
    [NSNotificationCenter.defaultCenter postNotificationName:@"UIApplicationWillEnterForegroundNotification" object:nil];
    check([record()[@"state"] isEqual:@"starting"], "coming to the foreground is not a sign of a stable run");
    [NSNotificationCenter.defaultCenter postNotificationName:@"UIApplicationDidEnterBackgroundNotification" object:nil];
    check([record()[@"state"] isEqual:@"stable"] && [record()[@"streak"] isEqual:@0], "going to the background normally counts as a stable run");
    printf("Plugin launch guard: %d checks passed\n", checks);
    return 0;
} }
