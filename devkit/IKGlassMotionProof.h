@import ImageIO;

// Optional QA capture of the production island's model layers on a host.
// CABackdropLayer's live screen input is only available to the device compositor.
static void recordGlassMorphIfRequested(void) {
    NSString *path = NSProcessInfo.processInfo.environment[@"IK_GLASS_MOTION_PROOF"];
    if (!path.length) return;
    const CGSize stage = CGSizeMake(340, 106);
    CGRect compact = CGRectMake(122, 20, 96, 36);
    IKMotionFixture *island = [[IKMotionFixture alloc] initWithFrame:compact];
    island.liquidGlass = YES;
    IKGlassOptics optics = IKDefaultGlassOptics();
    optics.thickness = 12;
    island.glassSurface.optics = optics;
    island.glassSurface.tintPercent = 24;
    [island.glassSurface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
    island.state = IKStateMusicCompact;
    [island layoutIfNeeded];

    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 2;
    format.opaque = YES;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:stage format:format];
    NSURL *url = [NSURL fileURLWithPath:path];
    const int frameCount = 60;
    CGImageDestinationRef gif = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("com.compuserve.gif"), frameCount, NULL);
    check(gif != NULL, "open the optional motion proof");
    NSDictionary *options = @{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFLoopCount:@0}};
    CGImageDestinationSetProperties(gif, (__bridge CFDictionaryRef)options);
    NSDictionary *delay = @{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFDelayTime:@(1.0/30)}};
    CFTimeInterval now = 0;
    for (int i = 0; i < frameCount; i++) { @autoreleasepool {
        if (i == 5 || i == 10 || i == 18) {
            IKState target = i == 10 ? IKStateMusicCompact : i == 18 ? IKStateLyricHang : IKStateLyric;
            [island prepareForGlassStyleChange];
            island.state = target;
            island.lyricLines = target == IKStateLyric ? 2 : 1;
            [island setLyric:@"海风轻轻掠过耳边" title:@"海岸线" lineDuration:4 elapsed:1.6 playing:NO];
            CGRect frame = target == IKStateLyric ? CGRectMake(26, 20, 288, 64) :
                target == IKStateLyricHang ? CGRectMake(72, 20, 196, 42) : compact;
            [island morphGlassToFrame:frame];
            now = [[island valueForKey:@"dropLastTime"] doubleValue];
        }
        [island advanceGlassMorphToTime:(now += 1.0/30)];
        UIImage *frame = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CGContextRef cg = ctx.CGContext;
            [[UIColor colorWithRed:0.19 green:0.29 blue:0.40 alpha:1] setFill];
            UIRectFill((CGRect){CGPointZero, stage});
            [[UIColor colorWithRed:0.55 green:0.68 blue:0.68 alpha:1] setFill];
            UIRectFill(CGRectMake(170, 0, 170, 106));
            CGContextSetLineWidth(cg, 2);
            CGContextSetGrayStrokeColor(cg, 1, 0.35);
            for (int x = -106; x < 340; x += 18) {
                CGContextMoveToPoint(cg, x, 0);
                CGContextAddLineToPoint(cg, x + 106, 106);
            }
            CGContextStrokePath(cg);
            CGContextTranslateCTM(cg, island.frame.origin.x, island.frame.origin.y);
            [island.layer renderInContext:cg];
        }];
        CGImageDestinationAddImage(gif, frame.CGImage, (__bridge CFDictionaryRef)delay);
    }}
    check(CGImageDestinationFinalize(gif), "write all 60 motion proof frames");
    CFRelease(gif);
    [island endFollowingShell];
}
