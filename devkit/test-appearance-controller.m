#import "IKController.h"
#import "IKPrefs.h"
#import "IKIslandView.h"

// Exercise the shipping plist reader and controller against a local fixture.
static NSString *fixtureDirectory;
#undef IKDataDir
#undef IKPrefsPath
#define IKDataDir fixtureDirectory
#define IKPrefsPath [fixtureDirectory stringByAppendingPathComponent:@"appearance.plist"]
#import "../sources/IKPrefs.m"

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
    check(prefs.landscapeGlassTintPercent == 55 && prefs.glassTintPercent == 12, "default static banner is darker than the island");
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
    printf("HUD appearance integration: %lu checks passed\n", (unsigned long)checks);
    return 0;
} }
