#import "IKController.h"
#import "HarnessStubs.h"
#import "IKPrefs.h"
#import "IKIslandView.h"

// Exercise the shipping plist reader and controller against a local fixture.
static NSString *fixtureDirectory;
#undef IKDataDir
#undef IKPrefsPath
#define IKDataDir fixtureDirectory
#define IKPrefsPath [fixtureDirectory stringByAppendingPathComponent:@"appearance.plist"]
#import "../sources/IKPrefs.m"

@interface IKController (TapFixture)
- (void)tapped:(UITapGestureRecognizer *)gesture;
- (void)dismissNotification;
@end
@interface IKFlyByStage (Fixture)
- (void)pumpAt:(CFTimeInterval)time;
@end

static NSUInteger checks;
static void check(BOOL ok, const char *message) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", message); exit(1); }
    checks++;
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc != 2) return 2;
    fixtureDirectory = [NSString stringWithUTF8String:argv[1]];
    NSDictionary *legacy = @{@"landscapeFlyStyle":@4, @"notifApps":@[@"example.chat"]};
    check([legacy writeToFile:IKPrefsPath atomically:YES], "prepare an old preference file");
    IKPrefs *prefs = IKPrefs.shared;
    check(prefs.landscapeGlassTintPercent == 55 && prefs.glassTintPercent == 3, "default static banner is darker than the island");
    check(prefs.backlightRadius == 32, "default radius for older settings");
    check(!prefs.liquidGlass && prefs.landscapeFlyOpacity == 100 && prefs.landscapeFlyStyle == 4,
          "load classic defaults and preserve the saved random selection");

    NSDictionary *edited = @{@"landscapeFlyStyle":@5, @"landscapeFlyOpacity":@35, @"liquidGlass":@YES, @"backlightRadius":@44,
                             @"glassTintPercent":@38, @"landscapeGlassTintPercent":@22, @"glassRefractionWidth":@9.5, @"notifApps":@[@"example.chat"]};
    check([edited writeToFile:IKPrefsPath atomically:YES], "save the selected appearance");
    [prefs reload];
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 932)];
    IKController *controller = IKController.shared;
    [controller attachToContainerView:root];
    check([[controller valueForKey:@"island"] liquidGlass], "apply the selected island theme");
    check([[controller valueForKey:@"island"] backlightRadius] == 44, "apply the persisted halo size to the live island");
    IKGlassSurface *islandGlass = [[controller valueForKey:@"island"] glassSurface];
    check(islandGlass.tintPercent == 38 && islandGlass.refractionWidth == 9.5, "apply the stored tint and refraction width to the active material");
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
    check([@{@"liquidGlass":@YES, @"defaultMusicView":@0, @"placement":@0} writeToFile:IKPrefsPath atomically:YES],
          "prepare the music style cycle");
    [prefs reload];
    [IKMusicCenter.shared h_setTitle:@"Fixture" artist:@"Artist" album:@"Album" duration:185 playing:YES];
    [controller refresh];
    IKIslandView *island = [controller valueForKey:@"island"];
    check(island.state == IKStateLyric, "start playback in lyrics view");
    for (NSNumber *expected in @[@(IKStateLyricHang), @(IKStateMusicCompact), @(IKStateLyric)]) {
        [controller tapped:nil];
        check(island.state == expected.integerValue && [[controller valueForKey:@"shownState"] integerValue] == island.state &&
              CGRectEqualToRect([[island valueForKey:@"dropTarget"] CGRectValue], [[controller valueForKey:@"targetFrame"] CGRectValue]) &&
              ([[island valueForKey:@"dropMoving"] boolValue] || CGRectEqualToRect(island.frame, [[controller valueForKey:@"targetFrame"] CGRectValue])),
              "tap handler selects the droplet transition across all three music styles");
    }
    [controller showNotificationWithBundle:@"example.chat" appName:@"App" title:@"Sender" message:@"Message" avatar:portrait];
    check(![[island valueForKey:@"dropMoving"] boolValue], "notification preempts an active music morph");
    [HarnessHUD setSystemFrames:@[]];
    check([@{@"liquidGlass":@YES, @"placement":@1, @"cutoutWidth":@132, @"cutoutHeight":@38,
             @"coverOffsetY":@2, @"coverExtraWidth":@80} writeToFile:IKPrefsPath atomically:YES], "configure a calibrated cutout");
    [prefs reload];
    [controller refresh];
    CGRect calibrated = CGRectMake((root.bounds.size.width - 132) / 2, prefs.islandTop + 2, 132, 38);
    check(island.coversCutout && CGRectEqualToRect(island.nativeIslandFrame, calibrated),
          "missing system coordinates use the physical cutout without the wider cover margin");
    printf("HUD appearance integration: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
