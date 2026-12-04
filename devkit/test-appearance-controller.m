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
- (CGRect)frameForState:(IKState)state musicOn:(BOOL)musicOn;
- (void)tapped:(UITapGestureRecognizer *)gesture;
- (void)dismissNotification;
- (void)longPressed:(UILongPressGestureRecognizer *)gesture;
- (void)setNotificationPreviewForDuration:(NSTimeInterval)remaining;
- (void)expireNotification:(NSUInteger)token;
@end
@interface IKHeldPress : UILongPressGestureRecognizer
@end
@implementation IKHeldPress
- (UIGestureRecognizerState)state { return UIGestureRecognizerStateBegan; }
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
                             @"glassThickness":@12, @"glassRefractiveIndex":@1.47, @"glassStrength":@1.5, @"glassDispersion":@0.4, @"glassTintPercent":@38, @"landscapeGlassTintPercent":@22, @"glassRefractionWidth":@9.5, @"notifApps":@[@"example.chat"]};
    check([edited writeToFile:IKPrefsPath atomically:YES], "save the selected appearance");
    [prefs reload];
    UIView *root = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 932)];
    IKController *controller = IKController.shared;
    [controller attachToContainerView:root];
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
    check([@{@"liquidGlass":@YES, @"defaultMusicView":@0, @"placement":@0} writeToFile:IKPrefsPath atomically:YES],
          "prepare the music style cycle");
    [prefs reload];
    [IKMusicCenter.shared h_setTitle:@"Fixture" artist:@"Artist" album:@"Album" duration:185 playing:YES];
    [controller refresh];
    IKIslandView *island = [controller valueForKey:@"island"];
    check(island.state == IKStateLyric, "start playback in lyrics view");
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
    [@{@"notifApps":@[@"example.chat"]} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Dismissed" message:@"Body" avatar:portrait
                           avatarIsSender:YES awaitingPortrait:NO bulletinID:@"dismissed"];
    [controller dismissNotification];
    NSInteger originalState = [[controller valueForKey:@"shownState"] integerValue];
    [controller setNotificationPreviewForDuration:8];
    check([[controller valueForKey:@"shownState"] integerValue] != IKStateNotif, "a cold editor creates no sample notification");
    [@{@"notifApps":@[@"example.chat"]} writeToFile:IKPrefsPath atomically:YES];
    [prefs reload];
    NSUInteger delivery = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"From delivery"
                                                         message:@"Original body" avatar:appIcon avatarIsSender:NO awaitingPortrait:NO bulletinID:@"first"];
    [controller expireNotification:delivery];
    check([controller updateNotificationImage:portrait isSender:YES token:delivery], "pinned real delivery accepts its late portrait");
    for (NSNumber *placement in @[@0, @1]) {
        for (NSNumber *side in @[@0, @12]) {
            [@{@"placement":placement, @"notifApps":@[@"example.chat"], @"capsuleLayouts":@{@"notification":@{@"right":side, @"bottom":@20, @"y":@8}}}
                writeToFile:IKPrefsPath atomically:YES];
            [prefs reload];
            [controller refresh];
            check([[controller valueForKey:@"shownState"] integerValue] == IKStateNotif &&
                  CGRectEqualToRect([[controller valueForKey:@"targetFrame"] CGRectValue], [controller frameForState:IKStateNotif musicOn:YES]) &&
                  [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"From delivery"] &&
                  [[island valueForKeyPath:@"row2.baseLabel.text"] isEqual:@"Original body"] && [island valueForKeyPath:@"iconView.image"] == portrait,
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
    NSUInteger actual = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Actual"
                                                        message:@"Delivered" avatar:portrait avatarIsSender:YES awaitingPortrait:NO bulletinID:@"second"];
    [controller setNotificationPreviewForDuration:8];
    check([controller isCurrentNotificationToken:actual] && [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"Actual"],
          "a real notification owns its content and token during preview");
    check([controller touchTargetAtPoint:island.center fromView:root] == island,
          "live delivery remains tappable and long-pressable in the editor");
    [controller expireNotification:actual];
    check([[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"Actual"] && ![controller isCurrentNotificationToken:delivery],
          "stay with the newest real notification and retire the previous token");
    [[controller valueForKey:@"notificationPreviewLease"] fire];
    check([[controller valueForKey:@"shownState"] integerValue] != IKStateNotif, "an expired editor lease restores playback");
    [controller setNotificationPreviewForDuration:8];
    check([[controller valueForKey:@"shownState"] integerValue] == IKStateNotif &&
          [[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"Actual"], "reopen on the recently delivered notification");
    [controller setNotificationPreviewForDuration:0];
    check([[controller valueForKey:@"shownState"] integerValue] != IKStateNotif, "closing the editor restores playback immediately");
    check([[controller valueForKey:@"shownState"] integerValue] == originalState, "restore the original playback state");
    [controller setNotificationPreviewForDuration:8];
    [controller setValue:@YES forKey:@"screenRecording"]; [controller refresh];
    check(![[controller valueForKey:@"previewHasNotification"] boolValue], "do not replay while capturing");
    NSUInteger banner = [controller showNotificationWithBundle:@"ik.screenrecord" appName:@"Recording" title:@"Stop" message:@"" avatar:appIcon];
    [controller setValue:@NO forKey:@"screenRecording"]; [controller expireNotification:banner];
    check([[island valueForKeyPath:@"row1.baseLabel.text"] isEqual:@"Actual"] &&
          [island valueForKeyPath:@"iconView.image"] == portrait, "restore the real sender and message after an internal banner");
    controller.suspended = YES; [controller refresh];
    controller.suspended = NO; [controller refresh];
    check([controller isCurrentNotificationToken:actual], "resume the replay after a transient suspension");
    [controller setPreviewScreenLocked:YES]; [controller setNotificationPreviewForDuration:8];
    [controller setPreviewScreenLocked:NO];
    check(![controller isCurrentNotificationToken:actual], "locking revokes the lease, including renewals while locked");
    [controller setNotificationPreviewForDuration:8];
    [controller removeNotificationForBundle:@"other.chat" bulletinID:@"second" fromSingleFeed:NO];
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"first" fromSingleFeed:NO];
    check([controller isCurrentNotificationToken:actual], "unrelated app or bulletin removals preserve the message");
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"second" fromSingleFeed:NO];
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"second" fromSingleFeed:NO];
    [controller setNotificationPreviewForDuration:8];
    check(![controller updateNotificationImage:appIcon isSender:NO token:actual] &&
          [[controller valueForKey:@"shownState"] integerValue] == originalState, "withdrawal survives renewal and rejects late images");
    NSUInteger expiring = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Expires" message:@"Body" avatar:portrait
                                                  avatarIsSender:YES awaitingPortrait:NO bulletinID:@"expires"];
    [controller expireNotification:expiring];
    [controller setValue:@(NSDate.date.timeIntervalSince1970 - 301) forKeyPath:@"recentNotification.receivedAt"];
    [controller setNotificationPreviewForDuration:8];
    check(![controller isCurrentNotificationToken:expiring] && ![controller valueForKey:@"recentNotification"],
          "renewal checks elapsed wall time even when the retention timer did not run");
    NSUInteger held = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Held" message:@"Body" avatar:portrait
                                               avatarIsSender:YES awaitingPortrait:NO bulletinID:@"held"];
    [controller longPressed:[IKHeldPress new]];
    check(![controller isCurrentNotificationToken:held] && ![controller valueForKey:@"recentNotification"],
          "a long press dismisses a live delivery and its replay");
    NSUInteger feed = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Feed" message:@"Body" avatar:portrait
                                               avatarIsSender:YES awaitingPortrait:NO bulletinID:@"feed"];
    [controller removeNotificationForBundle:@"example.chat" bulletinID:@"feed" fromSingleFeed:YES];
    check([controller isCurrentNotificationToken:feed], "a single feed removal preserves the active delivery");
    [controller expireNotification:feed];
    check(![controller isCurrentNotificationToken:feed], "a removed feed is ineligible for replay");
    NSUInteger tapped = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Tap" message:@"Body" avatar:portrait
                                                 avatarIsSender:YES awaitingPortrait:NO bulletinID:@"tap"];
    [controller tapped:nil];
    check(![controller isCurrentNotificationToken:tapped] && ![controller valueForKey:@"recentNotification"],
          "a tap during editing reaches the normal delivery handler");
    NSUInteger timed = [controller showNotificationWithBundle:@"example.chat" appName:@"Chat" title:@"Timer" message:@"Body" avatar:portrait
                                                avatarIsSender:YES awaitingPortrait:NO bulletinID:@"timer"];
    [controller expireNotification:timed];
    [[controller valueForKey:@"historyExpiry"] fire];
    check(![controller isCurrentNotificationToken:timed] && [[controller valueForKey:@"shownState"] integerValue] == originalState,
          "the retention deadline withdraws a replay without waiting for a renewal");
    printf("HUD appearance integration: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
