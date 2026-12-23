// Exercise the shipping UIKit view, including its sublayers, without a player or window server.
#import "IKIslandView.h"
#import "IKCoverLayout.h"
#import "IKFrameRate.h"
#import <ImageIO/ImageIO.h>

@interface IKIslandView (LayoutFixture)
- (void)layoutContentForSize:(CGSize)size;
- (void)advanceGlassMorphToTime:(CFTimeInterval)time;
- (BOOL)reduceGlassMotion;
- (CADisplayLink *)newShellDisplayLink;
- (void)followShell:(CADisplayLink *)link;
@end

// The fixture delivers explicit frame timestamps without a window server.
@interface IKManualFrameClock : NSObject
@property (nonatomic) CAFrameRateRange preferredFrameRateRange;
@property (nonatomic) CFTimeInterval timestamp, targetTimestamp;
@end
@implementation IKManualFrameClock
- (void)addToRunLoop:(NSRunLoop *)loop forMode:(NSRunLoopMode)mode {}
- (void)invalidate {}
@end

@interface IKMotionFixture : IKIslandView
@property (nonatomic) BOOL reduced;
@property (nonatomic) BOOL fixtureVisible;
@property (nonatomic) BOOL noClock;
@property (nonatomic) NSProcessInfoThermalState fixtureHeat;
@end
@implementation IKMotionFixture
- (BOOL)isTextContentVisible { return self.fixtureVisible || [super isTextContentVisible]; }
- (BOOL)reduceGlassMotion { return self.reduced; }
- (NSProcessInfoThermalState)shellThermalState { return self.fixtureHeat; }
- (void)setFixtureHeat:(NSProcessInfoThermalState)heat {
    _fixtureHeat = heat;
    [NSNotificationCenter.defaultCenter postNotificationName:NSProcessInfoThermalStateDidChangeNotification object:nil];
}
- (CADisplayLink *)newShellDisplayLink { return self.noClock ? nil : (id)[IKManualFrameClock new]; }
@end

static NSUInteger checks;
static void check(BOOL ok, const char *name) {
    if (!ok) { fprintf(stderr, "FAIL %s\n", name); exit(1); }
    checks++;
}
static BOOL near(CGFloat a, CGFloat b, CGFloat tol) { return fabs(a - b) <= tol; }

// 测试里直接推进“现在”，让排队的横幅起飞
@interface IKFlyByStage (Testing)
- (void)pumpAt:(CFTimeInterval)now;
@end

@interface IKGlassSurface (Testing)
- (void)updateLensForReducedTransparency:(BOOL)reduced thermalState:(NSProcessInfoThermalState)thermal;
- (UIVisualEffect *)nativeEffect;
- (id)chromaticFilter:(NSString *)type;
@end

@interface IKLegacyGlass : IKGlassSurface @end
@implementation IKLegacyGlass
- (UIVisualEffect *)nativeEffect { return nil; }
@end

@interface IKMissingMapGlass : IKLegacyGlass
@property (nonatomic) NSUInteger colorFilterRequests;
@end
@implementation IKMissingMapGlass
- (id)displacementFilter { return nil; }
- (id)chromaticFilter:(NSString *)type {
    self.colorFilterRequests++;
    return [super chromaticFilter:type];
}
@end

@interface IKNoChromaticGlass : IKMissingMapGlass @end
@implementation IKNoChromaticGlass
- (id)chromaticFilter:(NSString *)type { return nil; }
@end

@interface IKSamplingMask : CAShapeLayer
@property (nonatomic, strong) UIBezierPath *boundary;
- (CGPathRef)newVisiblePathOutside:(CGPathRef)capsule CF_RETURNS_RETAINED;
@end
@interface IKFaultableMask : IKSamplingMask
@property (nonatomic) BOOL fail;
@end
@implementation IKFaultableMask
- (CGPathRef)newVisiblePathOutside:(CGPathRef)capsule CF_RETURNS_RETAINED {
    return self.fail ? NULL : [super newVisiblePathOutside:capsule];
}
@end

@interface IKFilterWithoutInputKeys : NSObject @end
@implementation IKFilterWithoutInputKeys
- (NSArray *)inputKeys { return @[]; }
@end

@interface IKUnadvertisedMapGlass : IKLegacyGlass @end
@implementation IKUnadvertisedMapGlass
- (id)displacementFilter { return [IKFilterWithoutInputKeys new]; }
@end

// Some compositors accept the setter and silently discard the filter.
@interface IKDiscardingFilterLayer : CALayer @end
@implementation IKDiscardingFilterLayer
- (void)setFilters:(NSArray *)filters { [super setFilters:nil]; }
@end

@interface IKDiscardingFilterView : HUDBackdropView @end
@implementation IKDiscardingFilterView
+ (Class)layerClass { return IKDiscardingFilterLayer.class; }
@end

#import "IKGlassDisplacementProof.h"

static NSUInteger backdropCount(UIView *view) {
    NSUInteger count = [view isKindOfClass:HUDBackdropView.class];
    for (UIView *child in view.subviews) count += backdropCount(child);
    return count;
}

static CGPoint rimOffset(UIView *sample, CGPoint fromCenter) {
    id filter = sample.layer.filters.firstObject;
    CGFloat sy = [[filter valueForKey:@"inputScale"] doubleValue];
    CGFloat sx = sy * [[filter valueForKey:@"inputAspectRatio"] doubleValue];
    return CGPointMake(fromCenter.x * (1 / sx - 1), fromCenter.y * (1 / sy - 1));
}

static void verifyCalibratedEdges(IKGlassSurface *surface, CGSize size) {
    surface.bounds = (CGRect){CGPointZero, size};
    surface.optics = IKDefaultGlassOptics();
    [surface layoutIfNeeded];
    UIView *sample = [surface valueForKey:@"resample"];
    CGFloat w = size.width / 2, h = size.height / 2;
    CGPoint left = rimOffset(sample, CGPointMake(-w, 0)), right = rimOffset(sample, CGPointMake(w, 0));
    CGPoint top = rimOffset(sample, CGPointMake(0, -h)), bottom = rimOffset(sample, CGPointMake(0, h));
    check(near(top.y, 2.32, 0.03) && near(left.x, top.y, 0.005) && near(-right.x, top.y, 0.005) &&
          near(-bottom.y, top.y, 0.005), "all four edge midpoints sample inward by the calibrated point distance");
    for (int side = -1; side <= 1; side += 2) {
        CGPoint off = rimOffset(sample, CGPointMake(w / 2, side * h));
        check(near(-side * off.y, left.x, 0.005) && fabs(off.x) < fabs(off.y),
              "upper and lower straight sides retain their normal component away from the midpoint");
    }
    printf("Compatibility %.0fx%.0f: horizontal %.3f pt, vertical %.3f pt\n", size.width, size.height, left.x, top.y);
    CALayer *fade = [surface valueForKey:@"edgeFade"];
    CGImageRef mask = (__bridge CGImageRef)fade.contents;
    check(mask && backdropCount(surface) == 1, "exactly one sampled backdrop throughout the surface tree");
    NSData *alpha = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(mask)));
    const uint8_t *bytes = alpha.bytes;
    size_t mid = CGImageGetWidth(mask) / 2;
    check(bytes[mid * CGImageGetBytesPerRow(mask) + mid] == 0 && bytes[mid] > 220,
          "the edge mask protects the centre while admitting the outer sample");
}

static CGFloat topDisplacement(IKGlassSurface *glass) {
    CGImageRef map = (__bridge CGImageRef)installedMap(glass);
    if (!map) return rimOffset([glass valueForKey:@"resample"], CGPointMake(0, -glass.bounds.size.height / 2)).y;
    NSData *rgba = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(map)));
    return (((const uint8_t *)rgba.bytes)[4 * (CGImageGetWidth(map) / 2) + 1] - 128) * MIN(glass.refractionWidth, MIN(glass.bounds.size.width, glass.bounds.size.height) / 2) / 127;
}

static void verifyOpticalResponse(IKGlassSurface *glass) {
    IKGlassOptics base = glass.optics;
    CGFloat baseline = topDisplacement(glass);
    for (int i = 0; i < 3; ++i) {
        IKGlassOptics value = base;
        if (i == 0) value.thickness *= 2;
        if (i == 1) value.refractiveIndex = 1.6;
        if (i == 2) value.strength *= 2;
        glass.optics = value;
        [glass layoutIfNeeded];
        check(topDisplacement(glass) > baseline + 0.1, "increasing each individual optical input strengthens the rim");
    }
    glass.optics = base;
    [glass layoutIfNeeded];
}

static NSData *lightPixels(IKGlassSurface *surface, size_t *stride, size_t *side) {
    CALayer *edge = [[surface valueForKey:@"edge"] layer];
    CGImageRef image = (__bridge CGImageRef)edge.contents;
    if (!image || edge.borderWidth != 0) return nil;
    *stride = CGImageGetBytesPerRow(image);
    *side = CGImageGetWidth(image);
    return CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(image)));
}

static void verifyBevelLight(IKGlassSurface *glass) {
    IKGlassOptics base = IKDefaultGlassOptics();
    glass.optics = base;
    [glass layoutIfNeeded];
    size_t stride, side;
    NSData *original = lightPixels(glass, &stride, &side);
    check(original.length > 0, "a sampled material has one curved light mask");
    const uint8_t *bytes = original.bytes;
    size_t mid = side / 2;
    check(bytes[mid + mid * stride] == 0 && bytes[mid] != bytes[mid + (side - 1) * stride] && bytes[mid + stride] > 0,
          "directional upper and lower light extends into the bevel with a clear centre");
    IKGlassOptics v = base;
    v.thickness *= 2;
    glass.optics = v; [glass layoutIfNeeded];
    NSData *thick = lightPixels(glass, &stride, &side);
    CGFloat thickOffset = topDisplacement(glass);
    v = base; v.strength *= 2;
    glass.optics = v; [glass layoutIfNeeded];
    check(![thick isEqual:original] && [lightPixels(glass, &stride, &side) isEqual:original] &&
          fabs(topDisplacement(glass) - thickOffset) > 0.1,
          "thickness changes curvature and reflected light independently of the displacement gain");
    NSData *previousMask = thick;
    for (NSNumber *thickness in @[@16, @20, @24]) {
        v = base; v.thickness = thickness.doubleValue;
        glass.optics = v; [glass layoutIfNeeded];
        NSData *currentMask = lightPixels(glass, &stride, &side);
        const uint8_t *values = currentMask.bytes;
        check(currentMask && ![currentMask isEqual:previousMask] && values[mid] < 255 && values[mid] != values[mid + (side - 1) * stride],
              "upper-range thickness changes the directional light without clipping both edges to white");
        previousMask = currentMask;
    }
    v = base; v.refractiveIndex = 1;
    glass.optics = v; [glass layoutIfNeeded];
    NSData *neutral = lightPixels(glass, &stride, &side);
    const uint8_t *flat = neutral.bytes;
    check(flat && !flat[mid] && !flat[mid + stride] && !flat[mid + (side - 1) * stride], "index one extinguishes the interface highlight");
    glass.optics = base; [glass layoutIfNeeded];
}

static void verifyMovingLight(IKGlassSurface *glass) {
    CGRect originalBounds = glass.bounds;
    CGFloat originalLimit = glass.cornerLimit;
    IKGlassOptics optics = IKDefaultGlassOptics();
    optics.edgeWidth = 20;
    optics.thickness = 16;
    glass.optics = optics;
    glass.cornerLimit = 36;
    glass.bounds = CGRectMake(0, 0, 84, 34);
    [glass layoutIfNeeded];
    IKGlassSurface *reference = [[[glass class] alloc] initWithFrame:glass.bounds];
    [reference updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    reference.cornerLimit = 36;
    reference.optics = optics;
    glass.geometryTransition = YES;
    BOOL matches = YES;
    CFTimeInterval movingTime = 0;
    for (NSInteger i = 0; i < 97; i++) {
        CGFloat fraction = (i <= 48 ? i : 96 - i) / 48.0;
        CGRect frame = CGRectMake(0, 0, 84 + fraction * 276, 34 + fraction * 61);
        glass.bounds = reference.bounds = frame;
        CFTimeInterval started = CACurrentMediaTime();
        [glass layoutIfNeeded];
        movingTime += CACurrentMediaTime() - started;
        [reference layoutIfNeeded];
        size_t stride, side;
        NSData *moving = lightPixels(glass, &stride, &side);
        NSData *settled = lightPixels(reference, &stride, &side);
        if (![moving isEqual:settled]) { matches = NO; break; }
    }
    check(matches, "in-flight corner lighting matches settled pixels throughout expansion and contraction");
    printf("Moving light (%s): 97 pixel comparisons, %.2f ms total host layout time\n",
           glass.materialStatus.UTF8String, movingTime * 1000);
    id last = [[glass valueForKey:@"edge"] layer].contents;
    glass.geometryTransition = NO; [glass layoutIfNeeded];
    check(last == [[glass valueForKey:@"edge"] layer].contents, "settling does not replace the last light mask");
    glass.cornerLimit = originalLimit;
    glass.bounds = originalBounds;
    glass.optics = IKDefaultGlassOptics();
    [glass layoutIfNeeded];
}

// Paint the installed mask at its displayed dimensions, including Core
// Animation's contentsCenter stretching. A stale rectangular sample would
// cover the interior status-bar pixels or leave the current rim unpainted.
static BOOL rendersOnlyRoundedRim(UIView *sample) {
    CALayer *mask = sample.layer.mask;
    size_t w = (size_t)ceil(sample.bounds.size.width), h = (size_t)ceil(sample.bounds.size.height);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, 0, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    if (!ctx) return NO;
    [mask renderInContext:ctx];
    const uint8_t *alpha = CGBitmapContextGetData(ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    BOOL ok = alpha[0] == 0 && alpha[(h - 1) * stride + w - 1] == 0 &&
        alpha[(h / 2) * stride + w / 2] == 0 &&
        alpha[(h / 2) * stride + (size_t)(0.89 * w)] == 0 &&
        alpha[(size_t)(0.79 * h) * stride + w / 2] == 0 &&
        alpha[stride + w / 2] > 64 && alpha[(h - 2) * stride + w / 2] > 64 &&
        alpha[(h / 2) * stride + 1] > 64 && alpha[(h / 2) * stride + w - 2] > 64;
    if (!ok) fprintf(stderr, "Rendered rim at %.2fx%.2f: corners %d/%d, interior %d/%d/%d, edges %d/%d/%d/%d\n",
        sample.bounds.size.width, sample.bounds.size.height, alpha[0], alpha[(h-1)*stride+w-1],
        alpha[(h/2)*stride+w/2], alpha[(h/2)*stride+(size_t)(0.89*w)], alpha[(size_t)(0.79*h)*stride+w/2],
        alpha[stride+w/2], alpha[(h-2)*stride+w/2], alpha[(h/2)*stride+1], alpha[(h/2)*stride+w-2]);
    CGContextRelease(ctx);
    return ok;
}

static void verifyContinuousBackdrop(void) {
    IKUnadvertisedMapGlass *unadvertised = [[IKUnadvertisedMapGlass alloc] initWithFrame:CGRectMake(0, 0, 240, 60)];
    [unadvertised updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    check(![unadvertised valueForKey:@"lens"], "a filter with no advertised inputs cannot select the displacement path");
    [unadvertised layoutIfNeeded];
    check([unadvertised.materialStatus isEqual:@"surfaceResample"] && [unadvertised.fallbackReason isEqual:@"mapKeysMissing"],
          "empty filter metadata selects the configured rim path and preserves its reason");
    __block NSUInteger reasonChanges = 0;
    id token = [NSNotificationCenter.defaultCenter addObserverForName:IKGlassMaterialDidChange object:unadvertised
            queue:nil usingBlock:^(NSNotification *note) { reasonChanges++; }];
    [unadvertised setValue:@"mapInputs" forKey:@"fallbackReason"];
    unadvertised.refractionWidth = 4;
    [unadvertised layoutIfNeeded];
    unadvertised.refractionWidth = 5;
    [unadvertised layoutIfNeeded];
    check(reasonChanges == 1, "a changed reason on the same material is reported once");
    [NSNotificationCenter.defaultCenter removeObserver:token];
    IKLegacyGlass *ignored = [[IKLegacyGlass alloc] initWithFrame:CGRectMake(0, 0, 240, 60)];
    [ignored updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [[ignored valueForKey:@"lens"] removeFromSuperview];
    IKDiscardingFilterView *discarding = [IKDiscardingFilterView new];
    [ignored setValue:discarding forKey:@"lens"];
    [ignored insertSubview:discarding atIndex:0];
    ignored.refractionWidth = 7;
    [ignored layoutIfNeeded];
    check([ignored.materialStatus isEqual:@"surfaceResample"] && [ignored.fallbackReason isEqual:@"mapReadback"] &&
          !discarding.superview, "a setter silently ignored by the installed layer falls back after readback");

    IKMissingMapGlass *surface = [[IKMissingMapGlass alloc] initWithFrame:CGRectMake(0, 0, 240, 60)];
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [surface layoutIfNeeded];
    UIView *sample = [surface valueForKey:@"resample"];
    check([surface.materialStatus isEqual:@"surfaceResample"] && [surface.fallbackReason isEqual:@"mapFilter"] &&
          [sample isDescendantOfView:surface] && sample.layer.filters.count == 1, "one backdrop and one live filter");
    UIView *envelope = [surface valueForKey:@"sampleEnvelope"];
    check(envelope.subviews.count == 1 && envelope.subviews.firstObject == sample, "one live source inside the cutout exclusion");
    CAGradientLayer *glint = (id)[[surface valueForKey:@"highlight"] layer];
    CGPoint resting = glint.startPoint;
    surface.surfaceStrain = 0.8;
    [surface layoutIfNeeded];
    check(glint.startPoint.x > resting.x && !glint.hidden && ![(UIView *)[surface valueForKey:@"edge"] layer].sublayers.count,
          "motion moves a single rim highlight with no inset strokes");
    surface.surfaceStrain = 0;
    [surface layoutIfNeeded];
    check(CGPointEqualToPoint(glint.startPoint, resting), "return the reflection to rest");
    verifyCalibratedEdges(surface, CGSizeMake(320, 90));
    verifyCalibratedEdges(surface, CGSizeMake(120, 37));
    verifyOpticalResponse(surface);
    verifyBevelLight(surface);
    verifyMovingLight(surface);
    // The spring's model bounds have reached the destination. The display
    // link supplies a smaller presentation radius until the spring settles.
    surface.cornerLimit = 36;
    surface.bounds = CGRectMake(0, 0, 320, 90);
    [surface layoutIfNeeded];
    CALayer *fade = sample.maskView.layer;
    CGImageRef endFade = CGImageRetain((__bridge CGImageRef)fade.contents);
    [surface updateMaterialEdgesForSize:CGSizeMake(84, 34) cornerRadius:17];
    check(CGImageGetWidth((__bridge CGImageRef)fade.contents) == 35 &&
          CGImageGetWidth(endFade) == 73 && CGRectEqualToRect(sample.bounds, surface.bounds),
          "presentation radius drives the feather without resizing the model to the intermediate frame");
    [surface updateMaterialEdgesForSize:surface.bounds.size cornerRadius:36];
    NSData *restored = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider((__bridge CGImageRef)fade.contents)));
    check([restored isEqual:CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(endFade)))],
          "the final spring feather matches the original settled pixels");
    CGImageRelease(endFade);
    surface.bounds = CGRectMake(0, 0, 240, 60);
    CGFloat previousWidthScale = 1;
    for (NSNumber *width in @[@2, @10]) {
        surface.refractionWidth = width.doubleValue;
        [surface layoutIfNeeded];
        for (NSUInteger i = 0; i < 30; i++) {
            CGPoint point = CGPointMake(120, i + 0.5);
            check(CGPathContainsPoint(((CAShapeLayer *)sample.superview.layer.mask).path, NULL, point, true),
                  "the native exclusion leaves a standalone capsule unobstructed");
        }
        CGFloat top = [[sample.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue];
        check(top > previousWidthScale, "widening the rim increases its outer displacement");
        previousWidthScale = top;
    }
    IKGlassOptics originalOptics = surface.optics;
    for (int parameter = 0; parameter < 3; parameter++) {
        IKGlassOptics optics = originalOptics;
        if (parameter == 0) optics.thickness = 0;
        if (parameter == 1) optics.refractiveIndex = 1;
        if (parameter == 2) optics.strength = 0;
        surface.optics = optics;
        [surface layoutIfNeeded];
        check(near([[sample.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue], 1, 1e-6), "each neutral optical value restores an identity sample");
    }
    IKGlassOptics dispersed = originalOptics;
    dispersed.dispersion = 1;
    surface.optics = dispersed;
    [surface layoutIfNeeded];
    NSUInteger requests = surface.colorFilterRequests;
    surface.geometryTransition = YES;
    for (NSUInteger i = 0; i < 24; i++) {
        surface.bounds = CGRectMake(0, 0, 241 + i, 60 + i);
        [surface layoutIfNeeded];
    }
    check(requests > 0 && requests == surface.colorFilterRequests && sample.layer.filters.count == 2,
          "a moving rim keeps the installed chromatic filter when channel offsets remain fixed");
    surface.geometryTransition = NO;
    surface.bounds = CGRectMake(0, 0, 240, 60);
    [surface layoutIfNeeded];
    check(sample.layer.filters.count == 2 &&
          ![[sample.layer.filters.lastObject valueForKey:@"inputRedOffset"] isEqual:[sample.layer.filters.lastObject valueForKey:@"inputBlueOffset"]],
          "separate color channels on the same backdrop");
    IKNoChromaticGlass *limited = [[IKNoChromaticGlass alloc] initWithFrame:surface.bounds];
    [limited updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [limited layoutIfNeeded];
    CAGradientLayer *limitedRim = (id)[[limited valueForKey:@"highlight"] layer];
    NSArray *neutralColors = limitedRim.colors;
    limited.optics = dispersed;
    [limited layoutIfNeeded];
    check(![neutralColors isEqual:limitedRim.colors] && [[limited valueForKey:@"resample"] layer].filters.count == 1,
          "older compositors vary only the existing rim colors when chromatic sampling is unavailable");
    surface.optics = originalOptics;
    [surface layoutIfNeeded];
    check(sample.layer.filters.count == 1, "zero dispersion removes channel separation");
    surface.refractionWidth = 10;
    [surface layoutIfNeeded];
    surface.bounds = CGRectMake(0, 0, 320, 90);
    [surface layoutIfNeeded];
    CGFloat resized = [[sample.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue];
    check(resized > 1 && resized < previousWidthScale && CGRectEqualToRect(sample.frame, surface.bounds),
          "resize recalculates optical scale for the same point displacement");
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
    [surface layoutIfNeeded];
    UIView *single = [surface valueForKey:@"resample"];
    check(single != nil && !sample.superview &&
          [surface.materialStatus isEqual:@"thermalSurface"] && [surface.fallbackReason isEqual:@"thermalSerious"],
          "serious thermal pressure retains one verified refracting rim");
    CAShapeLayer *singleMask = (CAShapeLayer *)single.superview.layer.mask;
    check([[single.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue] > 1 &&
          CGPathContainsPoint(singleMask.path, NULL, CGPointMake(160, 45), true), "single surface includes the centre");
    check(CGPathContainsPoint(singleMask.path, NULL, CGPointMake(160, 14), true),
          "a serious-thermal single layer covers the interior as well as the edge");
    surface.bounds = CGRectMake(0, 0, 160, 34);
    surface.refractionWidth = 17;
    [surface layoutIfNeeded];
    CGFloat shallow = [[single.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue];
    surface.refractionWidth = 20;
    [surface layoutIfNeeded];
    check([[single.layer.filters.firstObject valueForKey:@"inputScale"] doubleValue] == shallow && [[surface valueForKey:@"fadeWidth"] doubleValue] == 17,
          "edge width stops at the middle of a narrow shell");
    surface.bounds = CGRectMake(0, 0, 320, 90);
    surface.refractionWidth = 10;
    [surface layoutIfNeeded];
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
    [surface layoutIfNeeded];
    check(single == [surface valueForKey:@"resample"], "duplicate serious notification reuses the live layer");
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateCritical];
    [surface layoutIfNeeded];
    check(!single.superview && ![surface valueForKey:@"resample"] && [surface.materialStatus isEqual:@"thermal"] &&
          [surface.fallbackReason isEqual:@"thermalCritical"], "critical thermal pressure stops all live sampling");
    [surface updateLensForReducedTransparency:YES thermalState:NSProcessInfoThermalStateSerious];
    [surface layoutIfNeeded];
    check([surface.materialStatus isEqual:@"reduced"] && ![surface valueForKey:@"resample"], "Reduce Transparency takes priority");
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateFair];
    [surface layoutIfNeeded];
    sample = [surface valueForKey:@"resample"];
    check(sample && [surface.materialStatus isEqual:@"surfaceResample"] &&
          [surface.fallbackReason isEqual:@"mapFilter"], "cooldown restores the single backdrop at the current size");
    CAShapeLayer *outerMask = (CAShapeLayer *)sample.superview.layer.mask;
    surface.bounds = CGRectMake(0, 0, 84, 34);
    surface.refractionWidth = 6;
    [surface layoutIfNeeded];
    surface.geometryTransition = YES;
    CGPathRef previousPath = CGPathRetain(outerMask.path);
    NSUInteger recalibrations = 0;
    for (NSUInteger i = 1; i <= 96; i++) {
        // Expand to the user's 360 pt lyric capsule, then reverse while still in motion.
        CGFloat t = (i <= 48 ? i : 96 - i) / 48.0;
        surface.bounds = CGRectMake(0, 0, 84 + 276 * t, 34 + 61 * t);
        surface.surfaceStrain = 2 * t - 1;
        [surface layoutIfNeeded];
        check(CGSizeEqualToSize(sample.bounds.size, surface.bounds.size) && CGAffineTransformIsIdentity(sample.transform),
              "compact-to-lyric samples the displayed frame without stretching an older backdrop rectangle");
        if (previousPath != outerMask.path) {
            CGPathRelease(previousPath);
            previousPath = CGPathRetain(outerMask.path);
            recalibrations++;
        }
        check(CGRectEqualToRect(sample.frame, surface.bounds) && CGRectEqualToRect(sample.layer.mask.frame, sample.bounds),
              "sample and its direct rim mask span the same displayed bounds");
        check(rendersOnlyRoundedRim(sample), "the rendered live mask covers all four edges and leaves the interior and corners clear");
    }
    check(recalibrations > 0 && recalibrations < 24, "most changing frames reuse the native exclusion path");
    CGImageRef edge = (__bridge CGImageRef)sample.layer.mask.contents;
    check(edge != NULL, "a stretchable alpha mask limits resampling to the rim");
    NSData *alpha = CFBridgingRelease(CGDataProviderCopyData(CGImageGetDataProvider(edge)));
    const uint8_t *row = (const uint8_t *)alpha.bytes + CGImageGetBytesPerRow(edge) * (CGImageGetHeight(edge) / 2);
    check(row[0] > row[2] && row[2] > row[5] && row[CGImageGetWidth(edge)/2] == 0, "the edge fades continuously to an untouched centre");
    printf("Exclusion path changes on 96 moving frames: %lu\n", (unsigned long)recalibrations);
    CGPathRelease(previousPath);
    surface.geometryTransition = NO;
    [surface layoutIfNeeded];
    check(CGAffineTransformIsIdentity(sample.transform) &&
          CGRectEqualToRect(sample.bounds, surface.bounds), "settled rim has exact geometry");
    CABasicAnimation *stale = [CABasicAnimation animationWithKeyPath:@"bounds"];
    stale.fromValue = [NSValue valueWithCGRect:CGRectMake(0, 0, 40, 20)];
    stale.duration = 1;
    [sample.layer addAnimation:stale forKey:@"bounds"];
    [sample.layer.mask addAnimation:stale forKey:@"bounds"];
    [surface stopGeometryAnimations];
    check(!sample.layer.animationKeys.count && !sample.layer.mask.animationKeys.count && rendersOnlyRoundedRim(sample),
          "interrupting a spring clears pending geometry on the live sample and its mask");
    [surface updateLensForReducedTransparency:YES thermalState:NSProcessInfoThermalStateNominal];
    check(![surface valueForKey:@"resample"] && !sample.superview, "solid mode releases all backdrop bands");
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [surface layoutIfNeeded];
    check([surface.materialStatus isEqual:@"surfaceResample"] && [surface valueForKey:@"resample"] != nil,
          "restore the live rim after accessibility mode clears");
}

// 文字（track）中心在岛坐标里的横坐标
static CGFloat textCenter(UIView *row, UIView *track) {
    return CGRectGetMinX(row.frame) + CGRectGetMidX(track.frame);
}

static BOOL hasAnimation(CALayer *layer, NSString *prefix) {
    for (NSString *key in layer.animationKeys) if ([key hasPrefix:prefix]) return YES;
    return NO;
}

static CAAnimation *animationWithPrefix(CALayer *layer, NSString *prefix) {
    for (NSString *key in layer.animationKeys) if ([key hasPrefix:prefix]) return [layer animationForKey:key];
    return nil;
}

// The screenshot uses a 10 pt band and the compact system capsule begins
// 1.5 pt below the glass. The test samples a halo pixel *outside* the pill
// as well as a point on the same ring which must keep bending the backdrop.
static BOOL hasOpticsAt(IKGlassSurface *surface, CGPoint point) {
    UIView *view = [surface valueForKey:@"lens"] ?: [surface valueForKey:@"resample"];
    if (!view) return NO;
    CALayer *owner = view == [surface valueForKey:@"resample"] ? view.superview.layer : view.layer;
    CAShapeLayer *mask = (CAShapeLayer *)owner.mask;
    return !mask || CGPathContainsPoint(mask.path, NULL, [view convertPoint:point fromView:surface], true);
}

static void verifyNativeSamplingExclusion(void) {
    for (IKGlassSurface *s in @[[IKMissingMapGlass new], [IKLegacyGlass new]]) {
        s.frame = CGRectMake(0, 0, 360, 94.7);
        s.refractionWidth = 10;
        s.nativeCapsule = CGRectMake(117.3, 1.5, 125.3, 36.7);
        for (NSNumber *heat in @[@(NSProcessInfoThermalStateNominal), @(NSProcessInfoThermalStateSerious)]) {
            [s updateLensForReducedTransparency:NO thermalState:heat.integerValue];
            [s layoutIfNeeded];
            check(!hasOpticsAt(s, CGPointMake(180, 2)) && !hasOpticsAt(s, CGPointMake(180, 0.5)) &&
                  hasOpticsAt(s, CGPointMake(60, 0.5)), "protect both the native pill and its sampling halo");
            s.geometryTransition = YES;
            s.bounds = CGRectMake(0, 0, 333, 80);
            s.nativeCapsule = CGRectMake(105, 1.5, 125.3, 36.7);
            [s layoutIfNeeded];
            check(!hasOpticsAt(s, CGPointMake(170, 0.5)) && hasOpticsAt(s, CGPointMake(50, 0.5)),
                  "the cutout stays in surface coordinates while a sampling band stretches");
            s.geometryTransition = NO;
            s.bounds = CGRectMake(0, 0, 360, 94.7);
            s.nativeCapsule = CGRectMake(117.3, 1.5, 125.3, 36.7);
        }
        s.nativeCapsule = CGRectZero;
        [s layoutIfNeeded];
        check(hasOpticsAt(s, CGPointMake(180, 0.5)), "standalone and cleared previews recover the whole rim");
    }
    IKMissingMapGlass *surface = [IKMissingMapGlass new];
    [surface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    surface.refractionWidth = 10;
    surface.geometryTransition = YES;
    CFTimeInterval start = CACurrentMediaTime();
    CGPathRef lastPath = NULL;
    NSUInteger changes = 0;
    for (NSUInteger i = 0; i < 96; i++) {
        CGFloat t = (i < 48 ? i : 95 - i) / 47.0;
        CGFloat width = 260 + 100 * t;
        surface.bounds = CGRectMake(0, 0, width, 57 + 38 * t);
        surface.nativeCapsule = CGRectMake((width - 125.3) / 2, 1.5, 125.3, 36.7);
        [surface layoutIfNeeded];
        UIView *outer = [surface valueForKey:@"resample"];
        CGPathRef path = ((CAShapeLayer *)outer.superview.layer.mask).path;
        if (path != lastPath) {
            if (lastPath) CGPathRelease(lastPath);
            lastPath = CGPathRetain(path);
            changes++;
        }
        check(!hasOpticsAt(surface, CGPointMake(width / 2, 0.5)) &&
              hasOpticsAt(surface, CGPointMake(0.5, surface.bounds.size.height / 2)), "protected edge and unprotected outer rim track the moving shell");
    }
    if (lastPath) CGPathRelease(lastPath);
    printf("Masked single-backdrop layout: %lu outer mask changes on 96 model frames in %.1f ms (host CPU)\n",
           (unsigned long)changes, (CACurrentMediaTime() - start) * 1000);
    check(changes < 48, "reuse the calibrated exclusion for most frames even as the shell and cutout move");
    surface.geometryTransition = NO;
    [surface layoutIfNeeded];
    UIView *outer = [surface valueForKey:@"resample"];
    IKFaultableMask *fault = [IKFaultableMask layer];
    fault.boundary = [(IKSamplingMask *)outer.superview.layer.mask boundary];
    fault.fail = YES;
    outer.superview.layer.mask = fault;
    [surface setNeedsLayout]; [surface layoutIfNeeded];
    check(!fault.path && [surface.fallbackReason isEqual:@"maskSubtract"], "mask failure hides the band and reports its cause");
    fault.fail = NO;
    surface.nativeCapsule = CGRectMake(-500, -500, 1200, 1200);
    [surface layoutIfNeeded];
    check(fault.path && CGPathIsEmpty(fault.path) && [surface.fallbackReason isEqual:@"mapFilter"],
          "a completely covered ring is a valid empty result and clears the failure");
    surface.nativeCapsule = CGRectMake(67.5, -36.7-17, 125.3, 36.7);
    [surface layoutIfNeeded];
    check(hasOpticsAt(surface, CGPointMake(130, 0.5)), "a hanging shell beyond the 16.5 pt halo keeps its full top rim");
    surface.nativeCapsule = CGRectOffset(surface.nativeCapsule, 0, 3);
    [surface layoutIfNeeded];
    check(!hasOpticsAt(surface, CGPointMake(130, 0.5)) && hasOpticsAt(surface, CGPointMake(0.5, 28)),
          "a nearby hanging shell excludes just the part that could sample the system island");
}

#import "IKGlassMotionProof.h"

static void verifyDroplet(void) {
    CGRect compact = CGRectMake(138, 10, 84, 34);
    CGRect lyric = CGRectMake(20, 10, 320, 58);
    CGRect hang = CGRectMake(55, 10, 250, 40);
    IKMotionFixture *contentDrop = [[IKMotionFixture alloc] initWithFrame:compact];
    contentDrop.liquidGlass = YES;
    contentDrop.state = IKStateMusicCompact;
    [contentDrop setTitle:@"Song" subtitle:@"Artist" playing:YES];
    [contentDrop layoutIfNeeded];
    CGRect oldCover = contentDrop.cover.frame;
    [contentDrop prepareForGlassStyleChange];
    contentDrop.state = IKStateLyric;
    [contentDrop morphGlassToFrame:lyric];
    CFTimeInterval start = [[contentDrop valueForKey:@"dropLastTime"] doubleValue];
    [contentDrop advanceGlassMorphToTime:start + 1.0 / 60];
    UIView *row = [contentDrop valueForKey:@"row1"];
    check(fabs(contentDrop.cover.frame.size.width - oldCover.size.width) < 1 && row.alpha < 0.2,
          "cover and incoming text start from the displayed compact layout");
    [contentDrop advanceGlassMorphToTime:start + 0.1];
    check(!row.hidden && row.alpha > 0.4 && row.alpha < 1 && contentDrop.cover.frame.size.width > oldCover.size.width,
          "cover and lyric progress on the shell clock before the geometry settles");
    [contentDrop prepareForGlassStyleChange];
    CGRect intermediate = contentDrop.cover.frame;
    contentDrop.state = IKStateLyricHang;
    [contentDrop morphGlassToFrame:hang];
    [contentDrop advanceGlassMorphToTime:start + 0.101];
    check(fabs(contentDrop.cover.frame.size.width - intermediate.size.width) < 1,
          "retarget from the current artwork geometry");
    contentDrop.reduced = YES;
    [contentDrop advanceGlassMorphToTime:start + 0.13];
    check(row.alpha == 1 && ![[row valueForKey:@"followsStyleMorph"] boolValue] && CGRectEqualToRect(contentDrop.frame, hang),
          "settling releases the rows immediately for regular lyric animations");
    contentDrop.reduced = NO;
    contentDrop.frame = lyric; contentDrop.state = IKStateLyric;
    contentDrop.lyricLines = 2;
    [contentDrop setLyric:@"Sung line" title:@"Track" lineDuration:3 elapsed:1 playing:YES];
    [contentDrop layoutIfNeeded];
    [contentDrop prepareForGlassStyleChange];
    UIView *outgoing = [contentDrop valueForKey:@"outgoingClip"];
    contentDrop.lyricLines = 1;
    contentDrop.state = IKStateLyricHang;
    [contentDrop setLyric:@"Sung line" title:@"Track" lineDuration:3 elapsed:1 playing:YES];
    [contentDrop morphGlassToFrame:hang];
    check(outgoing.superview && outgoing.alpha == 1 && row.alpha == 0, "the source text owns the first frame during row remapping");
    CGImageRef glyphs = ((UIImageView *)[contentDrop valueForKey:@"outgoingText"]).image.CGImage;
    size_t width = CGImageGetWidth(glyphs), height = CGImageGetHeight(glyphs);
    NSMutableData *alpha = [NSMutableData dataWithLength:width * height];
    CGContextRef bitmap = CGBitmapContextCreate(alpha.mutableBytes, width, height, 8, width, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    CGContextDrawImage(bitmap, CGRectMake(0, 0, width, height), glyphs);
    CGContextRelease(bitmap);
    NSUInteger ink = 0;
    for (NSUInteger i = 0; i < alpha.length; i++) ink += ((const uint8_t *)alpha.bytes)[i] != 0;
    check(ink > 10 && ink < alpha.length / 2, "the outgoing plane captures visible glyphs on a transparent background");
    start = [[contentDrop valueForKey:@"dropLastTime"] doubleValue];
    [contentDrop advanceGlassMorphToTime:start + 0.06];
    check(row.alpha > 0 && row.alpha < 1 && near(outgoing.alpha + row.alpha, 1, 0.001),
          "old and new text share the intermediate geometric progress");
    [contentDrop prepareForGlassStyleChange];
    check(!outgoing.superview && [contentDrop valueForKey:@"outgoingClip"], "rapid retarget flattens the visible blend once");
    contentDrop.reduced = YES;
    [contentDrop morphGlassToFrame:compact];
    check(row.alpha == 1 && ![contentDrop valueForKey:@"outgoingClip"], "release the outgoing pixels when motion is interrupted");
    CGFloat widths[3];
    NSUInteger run = 0;
    for (NSNumber *rate in @[@30, @60, @120]) {
        IKMotionFixture *drop = [[IKMotionFixture alloc] initWithFrame:compact];
        drop.liquidGlass = YES;
        IKGlassOptics tuning = IKDefaultGlassOptics();
        tuning.thickness = 16;
        drop.glassSurface.optics = tuning;
        [drop.glassSurface updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
        UIView *liveSample = [drop.glassSurface valueForKey:@"resample"];
        drop.state = IKStateLyric;
        [drop morphGlassToFrame:lyric];
        CFTimeInterval t = [[drop valueForKey:@"dropLastTime"] doubleValue];
        double dt = 1.0 / rate.doubleValue;
        for (NSUInteger i = 0; i < rate.unsignedIntegerValue / 10; i++) {
            [drop advanceGlassMorphToTime:(t += dt)];
            if (!liveSample || !CGRectEqualToRect(liveSample.frame, drop.bounds))
                NSLog(@"morph %@ Hz frame %lu, shell %@, material %@, surface %@, live sample %@",
                      rate, (unsigned long)i, NSStringFromCGRect(drop.bounds), drop.glassSurface.materialStatus,
                      NSStringFromCGRect(drop.glassSurface.bounds), NSStringFromCGRect(liveSample.frame));
            check(liveSample && CGAffineTransformIsIdentity(liveSample.transform) &&
                  CGRectEqualToRect(liveSample.frame, drop.bounds), "compact-to-lyric sample covers the current shell");
            check(near(liveSample.layer.cornerRadius, drop.layer.cornerRadius, 0.001), "compact-to-lyric sample uses the current shell radius");
            check(rendersOnlyRoundedRim(liveSample), "compact-to-lyric mask follows the shell clock");
            check(liveSample.layer.mask.delegate == liveSample.maskView && liveSample.maskView &&
                  !liveSample.layer.mask.animationKeys.count,
                  "display-driven motion cannot leave a separate bounds or position animation on the sampling mask");
        }
        widths[run++] = drop.bounds.size.width;
        check(drop.frame.size.width > compact.size.width && drop.frame.size.width < lyric.size.width &&
              fabs(drop.glassSurface.surfaceStrain) > 0.02, "stretch changes real bounds and feeds the rim reflection");
        CGRect visible = drop.frame;
        id clock = [drop valueForKey:@"sizeLink"];
        [drop morphGlassToFrame:compact];
        check(CGRectEqualToRect(visible, drop.frame) && clock == [drop valueForKey:@"sizeLink"],
              "retarget at the visible frame with the same display link");
        [drop advanceGlassMorphToTime:(t += 0.001)];
        check(drop.bounds.size.width > visible.size.width, "retain outward momentum on a rapid reversal");
        check(CGRectEqualToRect(liveSample.frame, drop.bounds) && rendersOnlyRoundedRim(liveSample),
              "a mid-flight reversal keeps the sample clipped to the displayed capsule");
        [drop morphGlassToFrame:hang];
        for (NSUInteger i = 0; i < rate.unsignedIntegerValue * 2 && [drop valueForKey:@"sizeLink"]; i++)
            [drop advanceGlassMorphToTime:(t += dt)];
        check(CGRectEqualToRect(drop.frame, hang) && ![drop valueForKey:@"sizeLink"] && drop.glassSurface.surfaceStrain == 0 &&
              !drop.glassSurface.geometryTransition, "settle exactly to the most recent target and stop the clock");
        [drop morphGlassToFrame:lyric];
        drop.reduced = YES;
        [drop advanceGlassMorphToTime:[[drop valueForKey:@"dropLastTime"] doubleValue] + dt];
        check(CGRectEqualToRect(drop.frame, lyric) && ![drop valueForKey:@"sizeLink"], "enabling Reduce Motion finishes an in-flight switch");
        [drop morphGlassToFrame:compact];
        check(CGRectEqualToRect(drop.frame, compact) && ![drop valueForKey:@"sizeLink"], "reduced motion directly switches to the target");
        drop.reduced = NO;
        drop.coversCutout = YES;
        [drop morphGlassToFrame:lyric];
        t = [[drop valueForKey:@"dropLastTime"] doubleValue];
        BOOL sized = YES;
        for (NSUInteger i = 0; i < rate.unsignedIntegerValue; i++) {
            [drop advanceGlassMorphToTime:(t += dt)];
            sized &= drop.bounds.size.width >= compact.size.width && drop.bounds.size.width <= lyric.size.width + 5.01 &&
                     drop.bounds.size.height >= compact.size.height && drop.bounds.size.height <= lyric.size.height + 4.01 &&
                     near(drop.glassSurface.frame.size.width, drop.bounds.size.width, 0.001) &&
                     near(drop.glassSurface.frame.size.height, drop.bounds.size.height, 0.001) &&
                     CGSizeEqualToSize([[drop valueForKey:@"ringHolder"] bounds].size, drop.bounds.size) &&
                     CGSizeEqualToSize([[drop valueForKey:@"content"] bounds].size, drop.bounds.size);
        }
        check(sized, "cover mode bounds the excursion and keeps the glass on the shell");
        [drop morphGlassToFrame:compact];
        drop.liquidGlass = NO;
        check(CGRectEqualToRect(drop.frame, compact) && !drop.glassSurface && ![drop valueForKey:@"sizeLink"],
              "theme change ends the morph without leaving a clock");
    }
    IKMotionFixture *warm = [[IKMotionFixture alloc] initWithFrame:compact];
    warm.liquidGlass = YES;
    [warm morphGlassToFrame:lyric];
    CFTimeInterval tick = [[warm valueForKey:@"dropLastTime"] doubleValue];
    IKManualFrameClock *clock = [warm valueForKey:@"sizeLink"];
    warm.fixtureHeat = NSProcessInfoThermalStateSerious;
    [warm advanceGlassMorphToTime:(tick += 0.01)];
    CAFrameRateRange range = IKMotionFrameRate(UIScreen.mainScreen.maximumFramesPerSecond, NSProcessInfoThermalStateFair);
    check(clock && clock.preferredFrameRateRange.maximum <= 30 &&
          IKMotionFrameRate(120, NSProcessInfoThermalStateNominal).preferred == 120 &&
          IKMotionFrameRate(60, NSProcessInfoThermalStateFair).maximum == 60 &&
          IKMotionFrameRate(120, NSProcessInfoThermalStateSerious).maximum == 30,
          "serious heat caps an already running transition at 30 Hz");
    warm.fixtureHeat = NSProcessInfoThermalStateFair;
    [warm advanceGlassMorphToTime:(tick += 0.01)];
    check(clock.preferredFrameRateRange.preferred == range.preferred && clock == [warm valueForKey:@"sizeLink"], "cooldown keeps the same high refresh clock");
    warm.fixtureHeat = NSProcessInfoThermalStateSerious;
    [warm advanceGlassMorphToTime:(tick += 0.01)];
    [warm beginFollowingShell];
    check(clock.preferredFrameRateRange.preferred == 30 && clock == [warm valueForKey:@"sizeLink"], "UIKit takeover keeps the thermal cap");
    for (NSUInteger i = 0; i < 4; i++) {
        clock.timestamp = tick + i / 30.0;
        clock.targetTimestamp = clock.timestamp + 1.0 / 30;
        [warm followShell:(id)clock];
    }
    [warm endFollowingShell];
    NSDictionary *sample = [warm playbackGeometryForLyricRow:1][@"motion"];
    check([sample[@"preferred"] integerValue] == 30 && [sample[@"intervals"] integerValue] == 3 &&
          near([sample[@"callbackHz"] doubleValue], 30, 0.01) && near([sample[@"maxGapMs"] doubleValue], 1000.0 / 30, 0.01),
          "measure delivered intervals at the current request after a thermal change");

    IKMotionFixture *unclocked = [[IKMotionFixture alloc] initWithFrame:compact];
    unclocked.noClock = YES;
    unclocked.liquidGlass = YES;
    [unclocked morphGlassToFrame:lyric];
    check(CGRectEqualToRect(unclocked.frame, lyric) && ![[unclocked valueForKey:@"dropMoving"] boolValue],
          "missing display clock finishes immediately");
    check(near(widths[0], widths[1], 2) && near(widths[1], widths[2], 2), "consistent response at three refresh rates");
    printf("Glass width at 100ms (30/60/120 Hz): %.2f / %.2f / %.2f pt\n", widths[0], widths[1], widths[2]);
}

static void verifyAdaptiveLyrics(void) {
    IKIslandView *v = [IKIslandView new];
    v.state = IKStateLyric;
    v.lyricLines = 2;
    [v setLyric:@"当前句" title:@"曲名" lineDuration:6 elapsed:2 playing:NO];
    [v setLyricContextBefore:@[@"上一句", @"更早"] after:@[@"下一句", @"随后", @"结尾"]];
    for (NSNumber *covers in @[@NO, @YES]) {
        v.coversCutout = covers.boolValue;
        v.cutoutBand = 39;
        for (NSNumber *height in @[@160, @60, @180]) {
            v.frame = CGRectMake(0, 0, 320, height.doubleValue);
            [v layoutContentForSize:v.bounds.size];
            UILabel *current = [v valueForKeyPath:@"row2.baseLabel"];
            UIView *currentRow = [v valueForKey:@"row2"];
            CGFloat top = covers.boolValue ? 39 : 0;
            NSUInteger count = 0;
            for (UILabel *label in [v valueForKey:@"contextLabels"]) {
                if (label.hidden) continue;
                count++;
                check(CGRectGetMinY(label.frame) >= top && CGRectContainsRect(v.bounds, label.frame) &&
                      !CGRectIntersectsRect(label.frame, currentRow.frame), "neighbor avoids cutout and active cue");
                BOOL past = label.tag < 0;
                NSArray *side = past ? @[@"上一句", @"更早"] : @[@"下一句", @"随后", @"结尾"];
                check(label.tag != 0 && labs(label.tag) <= (NSInteger)side.count && [label.text isEqual:side[labs(label.tag)-1]] &&
                      (past ? CGRectGetMaxY(label.frame) <= CGRectGetMinY(currentRow.frame)
                            : CGRectGetMinY(label.frame) >= CGRectGetMaxY(currentRow.frame)),
                      "the nearest earlier and later cues appear on the correct sides");
            }
            check([current.text isEqual:@"当前句"] && (height.doubleValue == 60 ? count == 0 : count >= 1),
                  "growing and shrinking the capsule changes only the number of neighbor rows");
        }
        v.frame = CGRectMake(0, 0, 360, 181.7);
        v.cutoutBand = 45.2;
        NSArray *verse = @[@"一", @"二", @"三", @"四", @"五", @"六", @"七", @"八", @"九"];
        CGFloat activeY = NAN, headingY = NAN;
        for (NSNumber *position in @[@0, @1, @4, @7, @8, @7, @1, @0]) {
            NSUInteger index = position.unsignedIntegerValue;
            NSArray *past = [verse subarrayWithRange:NSMakeRange(0, index)].reverseObjectEnumerator.allObjects;
            NSArray *future = [verse subarrayWithRange:NSMakeRange(index + 1, verse.count - index - 1)];
            [v setLyricContextBefore:past after:future];
            [v setLyric:verse[index] title:@"曲名" lineDuration:4 elapsed:0 playing:NO];
            [v layoutContentForSize:v.bounds.size];
            UIView *row = [v valueForKey:@"row2"], *heading = [v valueForKey:@"row1"];
            if (isnan(activeY)) { activeY = CGRectGetMidY(row.frame); headingY = CGRectGetMidY(heading.frame); }
            CGFloat lyricMid = (CGRectGetMaxY(heading.frame) + v.bounds.size.height - 5) / 2;
            check(near(CGRectGetMidY(row.frame), lyricMid, 0.01) &&
                  near(CGRectGetMinY(heading.frame), covers.boolValue ? v.cutoutBand + 3 : 4, 0.01),
                  "the heading stays at the top and the playing cue is centered in the remaining lyric band");
            check(near(CGRectGetMidY(row.frame), activeY, 0.01) && near(CGRectGetMidY(heading.frame), headingY, 0.01),
                  "expanded lyrics keep their active row and heading anchored at song boundaries and on rewind");
            NSUInteger visible = 0, seenBefore = 0, seenAfter = 0;
            CGFloat pitch = MAX(row.bounds.size.height, ceil([(UIFont *)[row valueForKey:@"font"] lineHeight]) + 3);
            for (UILabel *label in [v valueForKey:@"contextLabels"]) {
                if (label.hidden) continue;
                visible++;
                NSArray *side = label.tag < 0 ? past : future;
                NSUInteger order = label.tag < 0 ? ++seenBefore : ++seenAfter;
                check((NSUInteger)labs(label.tag) == order && order <= side.count && [label.text isEqual:side[order - 1]] &&
                      near(CGRectGetMidY(label.frame), activeY + label.tag * pitch, 0.01),
                      "neighbor text stays on its own evenly spaced baseline after a seek");
            }
            check(seenBefore >= MIN(2, past.count) && seenAfter >= MIN(2, future.count),
                  "a large capsule fills both sides of its middle slot up to the ends of this recording");
            NSDictionary *geometry = [v playbackGeometryForLyricRow:2];
            check([geometry[@"contextRows"] unsignedIntegerValue] == visible &&
                  [geometry[@"visibleBefore"] unsignedIntegerValue] == seenBefore && [geometry[@"visibleAfter"] unsignedIntegerValue] == seenAfter &&
                  [geometry[@"availableBefore"] unsignedIntegerValue] == past.count &&
                  [geometry[@"availableAfter"] unsignedIntegerValue] == future.count,
                  "exported row counts distinguish layout from available lyrics");
        }
        [v setLyricContextBefore:@[@"上一句", @"更早"] after:@[@"下一句", @"随后", @"结尾"]];
        [v setLyric:@"当前句" title:@"曲名" lineDuration:6 elapsed:2 playing:NO];
        UIView *row = [v valueForKey:@"row2"], *heading = [v valueForKey:@"row1"];
        [v layoutContentForSize:v.bounds.size];
        CGRect activeFrame = [row convertRect:row.bounds toView:v];
        CGRect headingFrame = [heading convertRect:heading.bounds toView:v];
        for (NSNumber *hasScore in @[@NO, @YES]) {
            [v setLyricContextBefore:(hasScore.boolValue ? @[@"拖动后的上一句"] : nil)
                               after:(hasScore.boolValue ? @[@"拖动后的下一句"] : nil)];
            [v setLyric:@"回拖后的当前句" title:@"曲名" lineDuration:4 elapsed:0.5 playing:NO];
            [v layoutContentForSize:v.bounds.size];
            CGRect now = [row convertRect:row.bounds toView:v], title = [heading convertRect:heading.bounds toView:v];
            check(near(CGRectGetMidY(now), CGRectGetMidY(activeFrame), 0.01) &&
                  near(CGRectGetMidY(title), CGRectGetMidY(headingFrame), 0.01),
                  "losing and reacquiring all neighbors during rewind keeps both screen-space anchors");
            NSUInteger count = [[v playbackGeometryForLyricRow:2][@"contextRows"] unsignedIntegerValue];
            check(count == (hasScore.boolValue ? 2 : 0), "reacquiring one cue on either side restores precisely two rows");
        }
        [v setLyricContextBefore:@[@"上一句", @"更早"] after:@[@"下一句", @"随后", @"结尾"]];
        [v setLyric:@"当前句" title:@"曲名" lineDuration:6 elapsed:2 playing:NO];
        CGFloat pitch = MAX(row.bounds.size.height, ceil([(UIFont *)[row valueForKey:@"font"] lineHeight]) + 3);
        CGFloat threshold = (covers.boolValue ? v.cutoutBand + 3 : 4) + 5 + CGRectGetHeight(heading.frame) + 5 * pitch;
        v.frame = CGRectMake(0, 0, 360, threshold - 0.1);
        [v layoutContentForSize:v.bounds.size];
        CGFloat oldY = CGRectGetMidY(row.frame), oldHeading = CGRectGetMidY(heading.frame);
        v.frame = CGRectMake(0, 0, 360, threshold + 0.1);
        [v layoutContentForSize:v.bounds.size];
        check(near(CGRectGetMidY(row.frame), oldY, 0.21) && near(CGRectGetMidY(heading.frame), oldHeading, 0.21),
              "a subpoint shell resize across a row threshold cannot jump the text by half a line");
        for (NSUInteger available = 1; available <= 2; available++) {
            CGFloat height = (covers.boolValue ? v.cutoutBand + 3 : 4) + 5 + CGRectGetHeight(heading.frame) + (1 + available) * pitch + 0.5;
            v.frame = CGRectMake(0, 0, 360, height);
            [v layoutContentForSize:v.bounds.size];
            NSArray<UILabel *> *labels = [v valueForKey:@"contextLabels"];
            check([[v playbackGeometryForLyricRow:2][@"contextRows"] unsignedIntegerValue] == available &&
                  [labels[0].text isEqual:@"下一句"] && CGRectGetMaxY(labels[0].frame) <= height - 5 + 0.01,
                  "two rows prioritize the next cue and three have space for the previous cue as well");
            if (available == 2)
                check(near(CGRectGetMidY(row.frame), (CGRectGetMaxY(heading.frame) + height - 5) / 2, 0.01),
                      "at three rows the active lyric reaches the middle slot");
        }
    }
    v.lyricLines = 1;
    v.titleColor = UIColor.whiteColor;
    v.artistColor = UIColor.systemPinkColor;
    [v setTitle:@"海岸的海" subtitle:@"海" playing:NO];
    UILabel *headingLabel = [v valueForKeyPath:@"row1.baseLabel"];
    NSAttributedString *heading = headingLabel.attributedText;
    check([heading.string isEqual:@"海岸的海 · 海"] &&
          [[heading attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL] isEqual:v.titleColor] &&
          [[heading attribute:NSForegroundColorAttributeName atIndex:heading.length - 1 effectiveRange:NULL] isEqual:v.artistColor],
          "the artist color affects only the supplied singer even when the title contains the same name");
    v.artistColor = UIColor.systemTealColor;
    v.lyricFontSize = 17;
    check([[headingLabel.attributedText attribute:NSForegroundColorAttributeName atIndex:heading.length - 1 effectiveRange:NULL] isEqual:v.artistColor],
          "editing the singer color and font in place retains the correct range");
    v.state = IKStateNotif;
    v.notifTitleColor = UIColor.systemOrangeColor;
    [v setNotifTitle:heading.string message:@"正文"];
    UIColor *lastInk = [headingLabel.attributedText attribute:NSForegroundColorAttributeName atIndex:heading.length - 1 effectiveRange:NULL] ?: headingLabel.textColor;
    check([lastInk isEqual:v.notifTitleColor], "an identical notification title clears the singer range");
    [v layoutContentForSize:v.bounds.size];
    for (UILabel *label in [v valueForKey:@"contextLabels"]) check(label.hidden, "notification has no stale lyric rows");
}

static void verifyLyricInk(UIView *row) {
    for (UILabel *label in @[[row valueForKey:@"baseLabel"], [row valueForKey:@"topLabel"]]) {
        label.contentScaleFactor = 2;
        [label.layer setNeedsDisplay];
        [label.layer displayIfNeeded];
    }
    size_t w = ceil(row.bounds.size.width * 2), h = ceil(row.bounds.size.height * 2);
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef bitmap = CGBitmapContextCreate(NULL, w, h, 8, w * 4, rgb, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(rgb);
    check(bitmap != NULL, "create the lyric color sample");
    CGContextScaleCTM(bitmap, 2, 2);
    [row.layer renderInContext:bitmap];
    const uint8_t *pixels = CGBitmapContextGetData(bitmap);
    NSUInteger blue = 0, orange = 0, blueX = 0, orangeX = 0;
    for (NSUInteger i = 0; i < w*h; i++) {
        const uint8_t *p = pixels + 4*i;
        if (p[3] < 70) continue;
        if (p[2] > p[0]+35 && p[2] > p[1]) { blue++; blueX += i % w; }
        if (p[0] > p[2]+35 && p[0] > p[1]) { orange++; orangeX += i % w; }
    }
    CGContextRelease(bitmap);
    if (blue <= 8 || orange <= 8 || blueX/(double)MAX(1,blue) >= orangeX/(double)MAX(1,orange))
        fprintf(stderr, "Lyric inks, blue %lu at %.1f, orange %lu at %.1f\n", (unsigned long)blue, blueX/(double)MAX(1,blue),
                (unsigned long)orange, orangeX/(double)MAX(1,orange));
    check(blue > 8 && orange > 8 && blueX/(double)blue < orangeX/(double)orange,
          "rendered sung glyphs are blue on the left and unsung glyphs orange on the right");
}

// Invert the timing function's x coordinate so wall-clock frames use the installed ease.
static CGFloat cubic(CGFloat t, CGFloat a, CGFloat b) {
    CGFloat s = 1-t;
    return 3*s*s*t*a + 3*s*t*t*b + t*t*t;
}

static CGFloat timedFraction(CAMediaTimingFunction *curve, CGFloat progress) {
    if (progress <= 0 || progress >= 1) return MAX(0, MIN(1,progress));
    float a[2], b[2];
    [curve getControlPointAtIndex:1 values:a];
    [curve getControlPointAtIndex:2 values:b];
    CGFloat lo = 0, hi = 1;
    for (NSUInteger step=0; step<25; ++step) {
        CGFloat t = (lo+hi)/2;
        if (cubic(t,a[0],b[0]) < progress) lo = t;
        else hi = t;
    }
    return cubic((lo+hi)/2,a[1],b[1]);
}

static CGFloat sampleLine(CABasicAnimation *a, CFTimeInterval time) {
    CGFloat t = timedFraction(a.timingFunction, (time-a.beginTime)/a.duration);
    return [a.fromValue doubleValue]*(1-t) + [a.toValue doubleValue]*t;
}

static void lineFrames(UIView *row, UIView *old, UIView *live, BOOL previous) {
    NSString *folder = NSProcessInfo.processInfo.environment[@"IK_LINE_FRAMES"];
    if (!folder.length) return;
    CABasicAnimation *exit = (id)[old.layer animationForKey:@"ik.ghostFade"];
    CABasicAnimation *up = (id)[old.layer animationForKey:@"ik.ghostRise"];
    CABasicAnimation *enter = (id)[live.layer animationForKey:@"ik.lineFade"];
    CABasicAnimation *rise = (id)[live.layer animationForKey:@"ik.lineRise"];
    CAMediaTimingFunction *legacy = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    double duration = previous ? 0.30 : rise.duration;
    CGFloat w = ceil(row.bounds.size.width) + 90, h = 61;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 2;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(w,5*h+48) format:format];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIImage *sheet = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.12 alpha:1] setFill];
        UIRectFill(CGRectMake(0,0,w,5*h+48));
        NSString *title = previous ? @"原参数 · 同步淡入淡出" : @"新参数 · 错开淡入淡出";
        [title drawAtPoint:CGPointMake(13,11) withAttributes:@{NSFontAttributeName:[UIFont boldSystemFontOfSize:14],NSForegroundColorAttributeName:UIColor.whiteColor}];
        for (int i=0; i<5; ++i) {
            CGFloat t = i/4.0, y = 42+i*h;
            double time = up.beginTime + duration*t;
            CGFloat f = timedFraction(legacy,t);
            old.layer.opacity = previous ? 1-f : sampleLine(exit,time);
            live.layer.opacity = previous ? f : sampleLine(enter,time);
            CGFloat dy = [rise.fromValue doubleValue];
            old.layer.transform = CATransform3DMakeTranslation(0,previous ? -dy*f : sampleLine(up,time),0);
            live.layer.transform = CATransform3DMakeTranslation(0,previous ? dy*(1-f) : sampleLine(rise,time),0);
            NSString *stamp = [NSString stringWithFormat:@"%.0f ms",duration*t*1000];
            [stamp drawAtPoint:CGPointMake(12,y+18) withAttributes:@{NSFontAttributeName:[UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightMedium],NSForegroundColorAttributeName:UIColor.lightGrayColor}];
            [[UIColor blackColor] setFill];
            [[UIBezierPath bezierPathWithRoundedRect:CGRectMake(66,y,w-76,50) cornerRadius:25] fill];
            CGContextSaveGState(ctx.CGContext);
            CGContextTranslateCTM(ctx.CGContext,73,y+25-row.bounds.size.height/2);
            [row.layer renderInContext:ctx.CGContext];
            CGContextRestoreGState(ctx.CGContext);
        }
    }];
    old.layer.opacity = live.layer.opacity = 1;
    old.layer.transform = live.layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    NSString *name = previous ? @"单行换句-原参数.png" : @"单行换句-新参数.png";
    check([UIImagePNGRepresentation(sheet) writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES], "five timed frames");
}

// Detached Catalyst views have no render server. Give the real row a known intermediate presentation.
@interface IKSampleTrackLayer : CALayer
@property(nonatomic,strong) IKSampleTrackLayer *sample;
@end
@implementation IKSampleTrackLayer
- (instancetype)presentationLayer { return self.sample ?: [super presentationLayer]; }
@end
@interface IKSampleTrack : UIView @end
@implementation IKSampleTrack
+ (Class)layerClass { return IKSampleTrackLayer.class; }
@end

static void verifyLineChanges(void) {
    IKMotionFixture *island = [[IKMotionFixture alloc] initWithFrame:CGRectMake(0,0,328,54)];
    island.state = IKStateLyric;
    island.lyricLines = 1;
    island.lyricAlignment = 1;
    island.lyricEffect = 1;
    island.lyricColor = UIColor.whiteColor;
    island.lyricBaseColor = UIColor.whiteColor;
    island.fixtureVisible = YES;
    void (^show)(NSString *) = ^(NSString *text) {
        [island setLyric:text title:@"测试" lineDuration:3 elapsed:0 playing:NO];
        [island layoutIfNeeded];
    };
    show(@"星光铺满来时的路");
    show(@"海风轻轻掠过耳边");
    UIView *row = [island valueForKey:@"row1"], *live = [row valueForKey:@"track"], *old = [row valueForKey:@"ghost"];
    CABasicAnimation *exit = (id)[old.layer animationForKey:@"ik.ghostFade"];
    CABasicAnimation *up = (id)[old.layer animationForKey:@"ik.ghostRise"];
    CABasicAnimation *enter = (id)[live.layer animationForKey:@"ik.lineFade"];
    CABasicAnimation *rise = (id)[live.layer animationForKey:@"ik.lineRise"];
    check(exit && up && enter && rise && near(rise.duration,0.36,0.0001) && near(rise.duration,up.duration,0.0001) &&
          near(exit.duration,0.55*rise.duration,0.0001) && near(enter.duration,0.62*rise.duration,0.0001) &&
          [exit.fillMode isEqual:kCAFillModeForwards] && !exit.removedOnCompletion && [enter.fillMode isEqual:kCAFillModeBackwards],
          "new and departing rows carry four explicit transitions");
    check(near(rise.beginTime,up.beginTime,0.0001) && near(up.beginTime,exit.beginTime,0.0001) &&
          near(enter.beginTime-up.beginTime,0.18*up.duration,0.0001) &&
          near([rise.fromValue doubleValue],-[up.toValue doubleValue],0.01), "one clock and delayed incoming opacity");
    double peak = 0;
    for (int i=0; i<=1000; i++) {
        double ts = up.beginTime + up.duration*i/1000;
        peak = MAX(peak,MIN(sampleLine(exit,ts),sampleLine(enter,ts)));
        check(near(sampleLine(rise,ts)-sampleLine(up,ts),[rise.fromValue doubleValue],0.01), "constant spacing throughout line push");
    }
    check(peak<=0.35 && peak>0.15, "avoid overlap without flashing an empty row");
    printf("Line push: 1001 samples, peak simultaneous opacity %.3f, duration %.0f ms\n",peak,rise.duration*1000);
    lineFrames(row,old,live,YES);
    lineFrames(row,old,live,NO);
    IKSampleTrack *proxy = [[IKSampleTrack alloc] initWithFrame:live.frame];
    IKSampleTrackLayer *layer = (id)proxy.layer;
    layer.sample = [IKSampleTrackLayer layer];
    layer.sample.opacity = 0.43;
    layer.sample.transform = CATransform3DMakeTranslation(-3,3.25,0);
    [row setValue:proxy forKey:@"track"];
    show(@"打断时的下一句");
    old = [row valueForKey:@"ghost"];
    exit = (id)[old.layer animationForKey:@"ik.ghostFade"];
    up = (id)[old.layer animationForKey:@"ik.ghostRise"];
    check(near([exit.fromValue doubleValue],0.43,0.001) && near([up.fromValue doubleValue],3.25,0.001),
          "an interrupted single line departs at the actual presented position and opacity");
    [row setValue:live forKey:@"track"];
    for (int mode=0; mode<2; mode++) {
        island.reduced = mode == 1;
        island.lyricEffect = mode ? 1 : 2;
        show(mode ? @"减弱动态效果" : @"只淡入");
        old = [row valueForKey:@"ghost"];
        enter = (id)[live.layer animationForKey:@"ik.lineFade"];
        exit = (id)[old.layer animationForKey:@"ik.ghostFade"];
        check(enter && exit && near(enter.duration,0.24,0.001) && enter.duration == exit.duration &&
              near(enter.beginTime,exit.beginTime,0.0001) && ![live.layer animationForKey:@"ik.lineRise"] &&
              ![old.layer animationForKey:@"ik.ghostRise"], "fade and reduce motion use only a crossfade");
    }
    island.reduced = NO;
    island.lyricEffect = 0;
    show(@"关闭动效");
    check(![row valueForKey:@"ghost"] && ![live.layer animationForKey:@"ik.lineRise"] && ![live.layer animationForKey:@"ik.lineFade"],
          "no transition with effects off");
    island.lyricEffect = 1;
    [island setUpcomingLyric:@"预告开唱" title:@"测试" artist:nil];
    show(@"预告开唱");
    CALayer *band = [[island valueForKey:@"lyricViewport"] isHidden] ? row.layer : [[island valueForKey:@"lyricViewport"] layer];
    check([[band animationForKey:@"transition"] isKindOfClass:CATransition.class], "single row preview changes ink without movement");
    island.lyricEffect = 0;
    check(![band animationForKey:@"transition"], "disabling effects cancels the ink transition");
    [island setTitle:@"歌曲标题" subtitle:@"歌手" playing:YES];
    check(near([live.layer animationForKey:@"ik.lineFade"].duration,0.30,0.001), "track heading keeps its 300 ms fade");
    UIView *body = [island valueForKey:@"row2"];
    [body setValue:@YES forKey:@"hostVisible"];
    body.hidden = NO;
    [island setNotifTitle:@"通知标题" message:@"通知正文"];
    check(near([live.layer animationForKey:@"ik.lineFade"].duration,0.30,0.001) &&
          near([[body valueForKeyPath:@"track.layer"] animationForKey:@"ik.lineFade"].duration,0.30,0.001),
          "notification title and body keep their 300 ms fade");
}

// t is normalized spatial progress, independent of the chosen timing curve.
static void sampleLyricAnimations(CALayer *layer, CGFloat t) {
    CABasicAnimation *fade = (id)[layer animationForKey:@"ik.lyricFade"];
    CABasicAnimation *move = (id)[layer animationForKey:@"ik.lyricMove"];
    if (fade) layer.opacity = (1-t)*[fade.fromValue floatValue] + t*[fade.toValue floatValue];
    if (move) {
        CGFloat dy = (1-t)*[move.fromValue doubleValue] + t*[move.toValue doubleValue];
        layer.transform = CATransform3DMakeTranslation(0, dy, 0);
    }
    for (CALayer *child in layer.sublayers) sampleLyricAnimations(child, t);
}

static double lyricInkInRect(CALayer *layer, CGRect rect) {
    size_t w = ceil(2*rect.size.width), h = ceil(2*rect.size.height);
    NSMutableData *pixels = [NSMutableData dataWithLength:w*h];
    CGContextRef bitmap = CGBitmapContextCreate(pixels.mutableBytes, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    check(bitmap != NULL, "allocate a retained lyric row sample");
    CGContextScaleCTM(bitmap, 2, 2);
    CGContextTranslateCTM(bitmap, -rect.origin.x, -rect.origin.y);
    [layer renderInContext:bitmap];
    CGContextRelease(bitmap);
    const uint8_t *alpha = pixels.bytes;
    double sum = 0;
    for (NSUInteger i = 0; i < pixels.length; i++) sum += alpha[i];
    return sum;
}

static void recordLyricFrames(IKIslandView *island, UIView *clip, CGRect oldRow, CGRect newRow) {
    NSString *path = NSProcessInfo.processInfo.environment[@"IK_LYRIC_FRAMES"];
    CGSize size = island.bounds.size;
    CGFloat panel = size.height + 32;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 2;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(size.width + 20, 3*panel + 10) format:format];
    NSMutableArray<NSNumber *> *ink = [NSMutableArray array];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIImage *sheet = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.13 alpha:1] setFill];
        UIRectFill(CGRectMake(0, 0, size.width + 20, 3*panel + 10));
        NSArray *captions = @[@"换句开始", @"过渡中点 · 180 ms", @"换句结束 · 360 ms"];
        CABasicAnimation *motion = (id)[[[island valueForKey:@"lyricContent"] layer] animationForKey:@"ik.lyricMove"];
        check(motion && near(motion.duration,0.36,0.001), "expanded step shares the single-line duration");
        for (NSUInteger i = 0; i < 3; i++) {
            CGFloat t = timedFraction(motion.timingFunction,i / 2.0);
            sampleLyricAnimations(clip.layer, t);
            CGRect frame = CGRectOffset(oldRow, t*(newRow.origin.x-oldRow.origin.x), t*(newRow.origin.y-oldRow.origin.y));
            [ink addObject:@(lyricInkInRect(clip.layer, frame))];
            [captions[i] drawAtPoint:CGPointMake(12, i*panel + 5) withAttributes:@{NSFontAttributeName:[UIFont systemFontOfSize:12], NSForegroundColorAttributeName:UIColor.whiteColor}];
            CGContextSaveGState(ctx.CGContext);
            CGContextTranslateCTM(ctx.CGContext, 10, i*panel + 25);
            [island.layer renderInContext:ctx.CGContext];
            CGContextRestoreGState(ctx.CGContext);
        }
    }];
    ((UIView *)[island valueForKey:@"outgoingLyrics"]).layer.transform = CATransform3DIdentity;
    [CATransaction commit];
    double start = ink[0].doubleValue, middle = ink[1].doubleValue, end = ink[2].doubleValue;
    fprintf(stderr, "Retained lyric ink at 0/180/360ms: %.0f / %.0f / %.0f (mid/end %.3f)\n", start, middle, end, middle/end);
    if (path.length) check([UIImagePNGRepresentation(sheet) writeToFile:path atomically:YES], "write the three expanded-lyric frames");
    check(end > 100 && near(start/end, 1, 0.06) && near(middle/end, 1, 0.06),
          "a retained neighbor maintains its ink throughout the slide");
}

// Force all selections onto exactly the same installed Chinese glyphs, as can
// happen when an iPhone falls back for several requested font descriptors.
static NSData *fallbackLyricInk(UILabel *label) {
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    if (label.attributedText.length)
        [attrs addEntriesFromDictionary:[label.attributedText attributesAtIndex:0 effectiveRange:NULL]];
    attrs[NSFontAttributeName] = [UIFont systemFontOfSize:label.font.pointSize weight:UIFontWeightSemibold];
    attrs[NSForegroundColorAttributeName] = UIColor.whiteColor;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 3;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(100, 28) format:format];
    UIImage *render = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [@"山海之间" drawAtPoint:CGPointMake(2, 2) withAttributes:attrs];
    }];
    size_t w = CGImageGetWidth(render.CGImage), h = CGImageGetHeight(render.CGImage);
    NSMutableData *pixels = [NSMutableData dataWithLength:w*h];
    CGContextRef bitmap = CGBitmapContextCreate(pixels.mutableBytes, w, h, 8, w, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
    check(bitmap != NULL, "allocate the common-font glyph sample");
    CGContextDrawImage(bitmap, CGRectMake(0, 0, w, h), render.CGImage);
    CGContextRelease(bitmap);
    return pixels;
}

static double relativeInkDifference(NSData *a, NSData *b) {
    check(a.length == b.length, "compare equal-sized Chinese samples");
    const uint8_t *left = a.bytes, *right = b.bytes;
    double changed = 0, total = 0;
    for (NSUInteger i = 0; i < a.length; i++) {
        changed += abs(left[i] - right[i]);
        total += MAX(left[i], right[i]);
    }
    return total > 0 ? changed/total : 0;
}

static CGFloat labelStroke(UILabel *label) {
    NSAttributedString *text = label.attributedText;
    return text.length ? [[text attribute:NSStrokeWidthAttributeName atIndex:0 effectiveRange:NULL] doubleValue] : 0;
}

static void verifyLyricFaces(void) {
    NSArray *layouts = @[@"双行", @"单行", @"悬挂"], *styles = @[@"系统", @"细体", @"粗黑", @"描边"];
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 3;
    UIGraphicsImageRenderer *sheet = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(384, 166) format:format];
    UIImage *image = [sheet imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [UIColor.blackColor setFill];
        UIRectFill(CGRectMake(0, 0, 384, 166));
        NSDictionary *caption = @{NSFontAttributeName:[UIFont systemFontOfSize:12], NSForegroundColorAttributeName:UIColor.lightGrayColor};
        for (NSUInteger layout = 0; layout < layouts.count; layout++) {
            CGFloat x = 50 + 112*layout;
            [layouts[layout] drawAtPoint:CGPointMake(x, 8) withAttributes:caption];
            IKIslandView *island = [[IKIslandView alloc] initWithFrame:CGRectMake(0, 0, 320, 160)];
            island.state = layout == 2 ? IKStateLyricHang : IKStateLyric;
            island.lyricLines = layout == 0 ? 2 : 1;
            island.lyricColor = [UIColor colorWithRed:0.36 green:0.78 blue:1 alpha:1];
            island.lyricBaseColor = UIColor.systemOrangeColor;
            [island setLyricContextBefore:@[@"旧句"] after:@[@"新句"]];
            [island setLyric:@"山海之间听风" title:@"海岸线" lineDuration:4 elapsed:2 playing:NO];
            UIView *row = [island valueForKey:layout == 0 ? @"row2" : @"row1"];
            UILabel *base = [row valueForKey:@"baseLabel"], *fill = [row valueForKey:@"topLabel"];
            NSMutableArray *glyphs = [NSMutableArray array];
            for (NSUInteger style = 0; style < styles.count; style++) {
                CGFloat y = 30 + 32*style;
                if (!layout) [styles[style] drawAtPoint:CGPointMake(9, y+2) withAttributes:caption];
                island.lyricFontStyle = style;
                [island layoutIfNeeded];
                CGFloat stroke = labelStroke(base);
                check((style == 2 ? stroke < 0 : style == 3 ? stroke > 0 : stroke == 0) && labelStroke(fill) == stroke,
                      "both ink layers paint the selected style in double, single and hanging layouts");
                for (UILabel *neighbor in [island valueForKey:@"contextLabels"])
                    if (!neighbor.hidden) check(labelStroke(neighbor) == stroke, "visible neighbors use the same drawing style");
                if (layout == 0) check(!labelStroke([island valueForKeyPath:@"row1.baseLabel"]), "song heading keeps plain glyphs");
                if (style == 1) check([base.font isEqual:[UIFont systemFontOfSize:base.font.pointSize weight:UIFontWeightLight]],
                                      "the light style selects the built-in light weight");
                [glyphs addObject:fallbackLyricInk(base)];
                if (style >= 2) verifyLyricInk(row);
                for (UILabel *label in @[base, fill]) {
                    label.contentScaleFactor = 3;
                    [label.layer setNeedsDisplay];
                    [label.layer displayIfNeeded];
                }
                CGContextSaveGState(ctx.CGContext);
                CGContextTranslateCTM(ctx.CGContext, x, y);
                [[(UIView *)[row valueForKey:@"track"] layer] renderInContext:ctx.CGContext];
                CGContextRestoreGState(ctx.CGContext);
            }
            double heavy = relativeInkDifference(glyphs[0], glyphs[2]), outline = relativeInkDifference(glyphs[0], glyphs[3]);
            fprintf(stderr, "Common Chinese glyph, %s: heavy %.1f%%, outline %.1f%% change from plain\n",
                    [layouts[layout] UTF8String], 100*heavy, 100*outline);
            check(outline > 0.12, "fourth lyric style remains visible with identical fallback Chinese glyphs");
            check(heavy > 0.06 && relativeInkDifference(glyphs[2], glyphs[3]) > 0.12,
                  "heavy, outlined and plain Chinese strokes remain distinct when the available font weight is identical");
            island.state = IKStateNotif;
            [island setNotifTitle:@"标题" message:@"消息"];
            check(!labelStroke([island valueForKeyPath:@"row1.baseLabel"]) && !labelStroke([island valueForKeyPath:@"row2.baseLabel"]),
                  "preemption clears lyric strokes from both notification rows");
        }
    }];
    NSString *path = NSProcessInfo.processInfo.environment[@"IK_LYRIC_FONTS"];
    if (path.length) check([UIImagePNGRepresentation(image) writeToFile:path atomically:YES], "write the font comparison from real lyric rows");
    puts("Offline lyric styles: one forced Chinese fallback, three layouts, two inks and four choices passed");
}

static void verifyExpandedLyricClipping(void) {
    CGRect expanded = CGRectMake(0, 0, 334, 166);
    for (NSNumber *initial in @[@(IKStateMusicCompact), @(IKStateLyricHang)]) {
        IKMotionFixture *v = [[IKMotionFixture alloc] initWithFrame:CGRectMake(0, 0, 192, 55)];
        v.liquidGlass = YES;
        v.coversCutout = YES;
        v.cutoutBand = 37;
        v.lyricLines = 1;
        v.state = initial.integerValue;
        [v setLyric:@"在播" title:@"歌名" lineDuration:4 elapsed:2 playing:NO];
        [v layoutIfNeeded];
        [v prepareForGlassStyleChange];
        v.state = IKStateLyric;
        [v setLyricContextBefore:@[@"上句"] after:@[@"下句", @"再下一句"]];
        [v morphGlassToFrame:expanded];
        CFTimeInterval t = [[v valueForKey:@"dropLastTime"] doubleValue];
        UIView *row = [v valueForKey:@"row1"], *band = [v valueForKey:@"lyricViewport"];
        NSUInteger visibleFrames = 0;
        for (NSUInteger i = 0; i < 90 && [v valueForKey:@"sizeLink"]; i++) {
            [v advanceGlassMorphToTime:(t += 1.0/60.0)];
            if (band.hidden || row.hidden || row.alpha <= 0.01 || row.alpha >= 1) continue;
            CGRect ink = [row convertRect:row.bounds toView:band];
            check(CGRectGetMinY(ink) >= -0.01 && CGRectGetMaxY(ink) <= band.bounds.size.height+0.01,
                  "the incoming active line remains inside the lyric viewport throughout a style morph");
            visibleFrames++;
        }
        check(visibleFrames > 1, "sample intermediate expanded lyric frames from each prior style");
        v.lyricAlignment = 3;
        [v setLyricContextBefore:nil after:nil];
        for (NSNumber *offset in @[@-10, @10]) {
            v.lyricOffsetY = offset.doubleValue;
            [v layoutContentForSize:expanded.size];
            CGRect lone = [row convertRect:row.bounds toView:band];
            check(!band.hidden && CGRectContainsRect(band.bounds, lone) && ![[v playbackGeometryForLyricRow:1][@"contextRows"] integerValue],
                  "a lone lyric at either vertical limit remains fully visible on its expanded baseline");
        }
    }
}

static void verifySeekScroll(UIView *clip, UIView *content, UIView *outgoing, NSInteger direction) {
    CABasicAnimation *incoming = (id)[content.layer animationForKey:@"ik.lyricMove"];
    CABasicAnimation *leaving = (id)[outgoing.layer animationForKey:@"ik.lyricMove"];
    CGFloat travel = [incoming.fromValue doubleValue];
    check(incoming && leaving && near(direction * travel, clip.bounds.size.height, 0.1) &&
          near([leaving.toValue doubleValue], -travel, 0.1) && near(incoming.duration, leaving.duration, 0.001) &&
          incoming.duration > 0.12 && incoming.duration <= 0.25, "a seek scrolls one clipped page in the playback direction");
    check(![content.layer animationForKey:@"ik.lyricFade"] && ![outgoing.layer animationForKey:@"ik.lyricFade"] &&
          outgoing.alpha == 1 && clip.subviews.count == 2, "a seek keeps both pages legible with a single departing snapshot");
}

static void verifySeekFrames(IKIslandView *island, UIView *clip, UIView *content, void (^show)(NSUInteger)) {
    CGFloat w = island.bounds.size.width, h = ceil(island.bounds.size.height) + 26;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(3*w, 2*h)];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    UIImage *sheet = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [[UIColor colorWithWhite:0.14 alpha:1] setFill];
        UIRectFill(CGRectMake(0, 0, 3*w, 2*h));
        for (NSUInteger pass = 0; pass < 2; pass++) {
            show(pass ? 1 : 6);
            verifySeekScroll(clip, content, [island valueForKey:@"outgoingLyrics"], pass ? -1 : 1);
            double minInk = INFINITY, firstInk = 0, lastInk = 0;
            for (NSUInteger i = 0; i <= 8; i++) {
                sampleLyricAnimations(clip.layer, i / 8.0);
                lastInk = lyricInkInRect(clip.layer, clip.bounds);
                minInk = MIN(minInk, lastInk);
                if (!i) firstInk = lastInk;
                if (i % 4) continue;
                CGPoint origin = CGPointMake((i/4)*w, pass*h);
                NSString *label = [NSString stringWithFormat:@"%@ · 位移 %lu%%", pass ? @"回拖" : @"快进", (unsigned long)(i*100/8)];
                [label drawAtPoint:CGPointMake(origin.x + 12, origin.y + 4) withAttributes:
                    @{NSFontAttributeName:[UIFont systemFontOfSize:12], NSForegroundColorAttributeName:UIColor.whiteColor}];
                CGContextSaveGState(ctx.CGContext);
                CGContextTranslateCTM(ctx.CGContext, origin.x, origin.y + 24);
                [island.layer renderInContext:ctx.CGContext];
                CGContextRestoreGState(ctx.CGContext);
            }
            check(firstInk > 100 && lastInk > 100 && minInk > 0.15 * MIN(firstInk, lastInk),
                  "ink remains visible across all nine samples of the clipped seek");
        }
    }];
    [CATransaction commit];
    NSString *path = NSProcessInfo.processInfo.environment[@"IK_SEEK_FRAMES"];
    if (path.length) check([UIImagePNGRepresentation(sheet) writeToFile:path atomically:YES], "write both seek directions from real lyric layers");
}

static void verifyLyricChanges(void) {
    CGRect frame = CGRectMake(0, 0, 335, 220);
    IKMotionFixture *v = [[IKMotionFixture alloc] initWithFrame:frame];
    v.fixtureVisible = YES; // Catalyst command-line tests have no window server.
    v.state = IKStateLyric;
    v.lyricLines = 2;
    v.coversCutout = YES;
    v.cutoutBand = 37;
    v.lyricColor = [UIColor colorWithRed:0.36 green:0.78 blue:1 alpha:1];
    v.lyricBaseColor = UIColor.systemOrangeColor;
    NSArray *lyrics = @[@"月升时路灯亮起", @"潮水轻轻拍打沙岸", @"星光铺满来时的路", @"海风轻轻掠过耳边",
                        @"远山倒映在水面上", @"晨风吹过寂静街道", @"踏上归途"];
    __block double elapsed = 3.6;
    void (^show)(NSUInteger) = ^(NSUInteger index) {
        NSArray *past = [lyrics subarrayWithRange:NSMakeRange(0, index)].reverseObjectEnumerator.allObjects;
        NSArray *future = [lyrics subarrayWithRange:NSMakeRange(index + 1, lyrics.count - index - 1)];
        [v setLyricContextBefore:past after:future lineNumber:index + 1 playSession:@"score"];
        [v setLyric:lyrics[index] title:@"海岸线" lineDuration:4 elapsed:elapsed playing:NO];
        [v layoutIfNeeded];
    };
    show(2);
    UIView *title = [v valueForKey:@"row1"], *row = [v valueForKey:@"row2"];
    UIView *content = row.superview, *clip = content.superview;
    check(clip.clipsToBounds && title.superview != content && CGRectGetMinY(clip.frame) >= CGRectGetMaxY(title.frame),
          "the expanded lyric viewport excludes the heading and physical cutout");
    NSUInteger visible = 0;
    for (UILabel *label in [v valueForKey:@"contextLabels"]) {
        if (label.hidden) continue;
        check(label.superview == content, "every visible neighbor shares the live karaoke row's transition");
        visible++;
    }
    check(visible >= 3, "expanded test exercises several neighbor rows");
    [v setLyric:[lyrics[2] stringByAppendingString:@"！"] title:@"海岸线" lineDuration:4 elapsed:elapsed playing:NO];
    check(![v valueForKey:@"outgoingLyrics"] && ![row valueForKey:@"ghost"] &&
          ![content.layer animationForKey:@"ik.lyricFade"], "a local punctuation update on the same scored row creates no exit or fade");
    show(2);
    UIView *neighborBefore = [content viewWithTag:2];
    CGRect oldNeighbor = [neighborBefore convertRect:neighborBefore.bounds toView:clip];
    elapsed = 0;
    show(3);
    UIView *out = [v valueForKey:@"outgoingLyrics"];
    CABasicAnimation *move = (id)[content.layer animationForKey:@"ik.lyricMove"];
    CABasicAnimation *exit = (id)[out.layer animationForKey:@"ik.lyricMove"];
    check(out.superview == clip && move.fromValue && [move.fromValue doubleValue] > 8 &&
          [exit.toValue doubleValue] == -[move.fromValue doubleValue] && move.duration == exit.duration &&
          ![content.layer animationForKey:@"ik.lyricFade"] && [row.layer animationForKey:@"ik.lyricFade"] &&
          [out.layer animationForKey:@"ik.lyricFade"], "adjacent lyrics slide together while the active role crossfades");
    UIView *neighborAfter = [content viewWithTag:1];
    check(![neighborAfter.layer animationForKey:@"ik.lyricFade"],
          "a shared lyric label moves at its full opacity");
    CGRect newNeighbor = [neighborAfter convertRect:neighborAfter.bounds toView:clip];
    recordLyricFrames(v, clip, oldNeighbor, newNeighbor);
    check(![title.layer animationForKey:@"ik.lyricMove"] && ![[row valueForKey:@"track"] layer].animationKeys.count,
          "the title stays fixed and the current row has no second entrance");
    show(3);
    check([v valueForKey:@"outgoingLyrics"] == out, "a repeated playback tick leaves the transition running");
    show(2);
    check(!out.superview, "a reversal retires the interrupted snapshot");
    verifySeekScroll(clip, content, [v valueForKey:@"outgoingLyrics"], -1);
    v.lyricEffect = 0;
    show(3);
    v.lyricEffect = 1;
    show(2);
    UIView *sharedFuture = [content viewWithTag:2];
    check([[(CABasicAnimation *)[content.layer animationForKey:@"ik.lyricMove"] fromValue] doubleValue] < 0 &&
          sharedFuture && !sharedFuture.hidden && ![content.layer animationForKey:@"ik.lyricFade"] &&
          ![sharedFuture.layer animationForKey:@"ik.lyricFade"],
          "an adjacent backward step keeps the shared future neighbor at full opacity");
    v.frame = CGRectMake(0, 0, frame.size.width, 60);
    [v layoutIfNeeded];
    check(![v valueForKey:@"outgoingLyrics"] && clip.hidden && row.superview == title.superview,
          "shrinking to two rows cancels the outgoing block without disturbing the current lyric");
    v.frame = CGRectMake(0, 0, 360, 142.7);
    v.cutoutBand = 48 - 9.8;
    [v layoutIfNeeded];
    verifySeekFrames(v, clip, content, show);
    check([[row valueForKey:@"text"] isEqual:lyrics[1]] && ![title.layer animationForKey:@"ik.lyricMove"],
          "a fast reverse seek immediately selects the destination and leaves the heading fixed");
    v.reduced = YES;
    show(5);
    check([content.layer animationForKey:@"ik.lyricFade"] && ![content.layer animationForKey:@"ik.lyricMove"],
          "reduced motion crossfades the whole lyric block");
    v.reduced = NO;
    v.lyricEffect = 2;
    show(4);
    check([content.layer animationForKey:@"ik.lyricFade"] && ![content.layer animationForKey:@"ik.lyricMove"],
          "fade mode never adds a vertical slide");
    v.lyricEffect = 0;
    show(3);
    check(![v valueForKey:@"outgoingLyrics"] && ![content.layer animationForKey:@"ik.lyricFade"],
          "no-effect mode clears the interrupted transition");

    [v setLyricContextBefore:@[@"前奏", @"起拍", @"序曲"] after:@[@"副歌", @"尾声", @"余音"] lineNumber:4 playSession:@"chorus"];
    [v setLyric:@"副歌" title:@"海岸线" lineDuration:4 elapsed:3 playing:NO];
    [v layoutIfNeeded];
    v.lyricEffect = 1;
    [v setLyricContextBefore:@[@"副歌", @"前奏", @"起拍"] after:@[@"尾声", @"余音"] lineNumber:5 playSession:@"chorus"];
    [v setLyric:@"副歌" title:@"海岸线" lineDuration:4 elapsed:0 playing:NO];
    CALayer *repeatMask = [row valueForKey:@"fillMask"];
    check([[(CABasicAnimation *)[content.layer animationForKey:@"ik.lyricMove"] fromValue] doubleValue] > 0 &&
          repeatMask && repeatMask.transform.m11 < 0.02, "consecutive identical lyrics move their neighbors and restart the word mask");
    v.lyricEffect = 0;
    v.lyricEffect = 1;
    [v setLyricContextBefore:@[@"副歌", @"前奏", @"起拍"] after:@[@"尾声", @"余音"] lineNumber:25 playSession:@"chorus"];
    [v setLyric:@"副歌" title:@"海岸线" lineDuration:4 elapsed:1 playing:NO];
    verifySeekScroll(clip, content, [v valueForKey:@"outgoingLyrics"], 1);
    [v setLyricContextBefore:@[] after:@[@"次句"] lineNumber:1 playSession:@"different recording"];
    [v setLyric:@"新歌开头" title:@"另一首歌" lineDuration:4 elapsed:0 playing:NO];
    check(![content.layer animationForKey:@"ik.lyricMove"], "line numbers from different recordings never supply a seek direction");
    elapsed = 2;
    NSString *prefix = @"Wi", *fontLine = @"Wi山海之间";
    NSArray *words = @[@{@"location":@0, @"length":@(prefix.length), @"start":@0, @"end":@0.6},
                       @{@"location":@(prefix.length), @"length":@(fontLine.length - prefix.length), @"start":@3, @"end":@4}];
    [v setLyric:fontLine title:@"海岸线" words:words lineDuration:4 elapsed:elapsed playing:NO];
    [v layoutIfNeeded];
    UILabel *base = [row valueForKey:@"baseLabel"], *fill = [row valueForKey:@"topLabel"];
    UILabel *heading = [title valueForKey:@"baseLabel"];
    UIFont *headingFont = heading.font;
    for (NSInteger style = 0; style <= 3; style++) {
        v.lyricFontStyle = style;
        [v layoutIfNeeded];
        UILabel *neighbor = [[v valueForKey:@"contextLabels"] firstObject];
        check([fill.font isEqual:base.font] && [neighbor.font isEqual:base.font] &&
              [heading.font isEqual:headingFont], "lyric faces reach both ink layers and neighbors only");
        NSDictionary *attributes = @{NSFontAttributeName:base.font};
        CGFloat totalWidth = ceil([fontLine sizeWithAttributes:attributes].width) + 1;
        CGFloat wordFraction = [prefix sizeWithAttributes:attributes].width / totalWidth;
        CALayer *mask = [row valueForKey:@"fillMask"];
        check([base.textColor isEqual:v.lyricBaseColor] && [fill.textColor isEqual:v.lyricColor] &&
              mask && near(mask.transform.m11, wordFraction, 0.01), "changing font preserves both colors and measures the paused word boundary in the new face");
    }
    verifyLyricInk(row);
    v.lyricLines = 1;
    v.state = IKStateLyricHang;
    show(4);
    check([[[title valueForKey:@"baseLabel"] textColor] isEqual:v.lyricBaseColor] &&
          [[title valueForKey:@"font"] pointSize] <= 13, "hanging lyrics use the selected unsung color at their fitted size");
    v.state = IKStateNotif;
    [v setNotifTitle:@"通知" message:@"正文"];
    [v layoutIfNeeded];
    check(![v valueForKey:@"outgoingLyrics"] && title.superview == row.superview && clip.hidden,
          "notification preemption restores both ordinary rows and removes old lyrics");
    [v removeFromSuperview];
    puts("Expanded lyrics: forward, reverse, seek, repeat, reduce motion, fade, no effect, two inks and four fonts passed");
}

@interface IKCodeBeadsView (Proof)
- (void)renderAt:(CFTimeInterval)now;
@end

static UIImage *codeFrame(IKCodeBeadsView *stage, BOOL light, BOOL landscape, CGFloat scale) {
    [[[stage valueForKey:@"panel"] layer] displayIfNeeded];
    [[[stage valueForKey:@"ribbonTail"] layer] displayIfNeeded];
    CGSize size = stage.bounds.size;
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:size format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef cg = context.CGContext;
        UIColor *sky = light ? [UIColor colorWithRed:0.96 green:0.89 blue:0.78 alpha:1] :
                               [UIColor colorWithRed:0.055 green:0.10 blue:0.18 alpha:1];
        UIColor *hill = light ? [UIColor colorWithRed:0.66 green:0.78 blue:0.81 alpha:1] :
                                [UIColor colorWithRed:0.19 green:0.33 blue:0.39 alpha:1];
        NSArray *colors = @[(id)sky.CGColor, (id)hill.CGColor];
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGGradientRef gradient = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(cg, gradient, CGPointZero, CGPointMake(size.width, size.height), 0);
        CGGradientRelease(gradient);
        CGColorSpaceRelease(space);
        UIBezierPath *ridge = [UIBezierPath bezierPath];
        [ridge moveToPoint:CGPointMake(0, 98)];
        [ridge addCurveToPoint:CGPointMake(size.width, 90) controlPoint1:CGPointMake(size.width*0.27, 53)
                 controlPoint2:CGPointMake(size.width*0.64, 162)];
        [ridge addLineToPoint:CGPointMake(size.width, size.height)];
        [ridge addLineToPoint:CGPointMake(0, size.height)];
        [ridge closePath];
        [[hill colorWithAlphaComponent:0.75] setFill];
        [ridge fill];
        if (!landscape) {
            CGRect island = CGRectIsEmpty(stage.occupiedIsland) ? CGRectMake((size.width-125)/2, 11, 125, 37) : stage.occupiedIsland;
            [UIColor.blackColor setFill];
            [[UIBezierPath bezierPathWithRoundedRect:island cornerRadius:island.size.height/2] fill];
        }
        // The HUD brings the verification view above the island on device.
        if (stage.code) [stage.layer renderInContext:cg];
    }];
}
static void writeBeadFrame(IKCodeBeadsView *stage, NSString *name, BOOL light, BOOL landscape) {
    NSString *folder = NSProcessInfo.processInfo.environment[@"IK_BEAD_FRAMES"];
    if (!folder.length) return;
    NSData *png = UIImagePNGRepresentation(codeFrame(stage, light, landscape, 2));
    NSString *path = [folder stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"png"]];
    check([png writeToFile:path atomically:YES], "write production UIKit bead frame");
}

static void verifyCodeLayout(void) {
    UIColor *tint = [UIColor colorWithRed:0.54 green:0.90 blue:0.86 alpha:1];
    IKCodeBeadsView *(^make)(NSString *, BOOL, BOOL, BOOL) = ^(NSString *code, BOOL classic, BOOL reduced, BOOL landscape) {
        IKCodeBeadsView *v = [[IKCodeBeadsView alloc] initWithCode:code tint:tint classic:classic duration:5 reduceMotion:reduced];
        v.frame = CGRectMake(0, 0, landscape ? 740 : 393, 144);
        v.islandBottom = landscape ? 0 : 48;
        [v start];
        return v;
    };
    IKCodeBeadsView *v = make(@"048210", NO, NO, NO);
    CFTimeInterval start = [[v valueForKey:@"began"] doubleValue];
    NSArray<UIView *> *pearls = [v valueForKey:@"pearls"];
    [v renderAt:start+0.15];
    check(pearls.firstObject.alpha == 0 && ![[v valueForKey:@"neck"] isHidden], "charge precedes all characters");
    writeBeadFrame(v, @"01-charge", NO, NO);
    [v renderAt:start+0.44];
    check(pearls.firstObject.alpha > pearls.lastObject.alpha && pearls.firstObject.center.x < 180, "left-to-right arcing drop");
    writeBeadFrame(v, @"02-drop", NO, NO);
    [v renderAt:start+1.67];
    CGFloat y = pearls.firstObject.center.y;
    check(fabs(y-pearls.lastObject.center.y) > 0.1 && pearls.firstObject.bounds.size.width == 36, "staggered floating");
    writeBeadFrame(v, @"03-float", NO, NO);
    UIView *line = [v valueForKey:@"countdown"];
    CGFloat width = line.frame.size.width;
    [v renderAt:start+4.9];
    check(line.frame.size.width < width/2 && fabs(line.center.x-CGRectGetMidX(v.bounds))<0.01 &&
          pearls.firstObject.transform.a < 1, "both ends count down and the final two seconds shrink the pearls");
    writeBeadFrame(v, @"04-countdown", NO, NO);
    check([v accessibilityActivate] && ![v accessibilityActivate], "tap dismisses the code once");
    double tap = [[v valueForKey:@"phaseStart"] doubleValue];
    [v renderAt:tap+0.52];
    writeBeadFrame(v, @"06-return", NO, NO);
    check([[v valueForKey:@"ripple"] alpha] > 0 && ![v pointInside:pearls.firstObject.center withEvent:nil],
          "return ripples without intercepting a touch");
    [v renderAt:tap+2];
    check(!v.code && !v.accessibilityValue, "retire characters and accessible value");
    IKCodeBeadsView *interrupted = make(@"012345", NO, NO, NO);
    [interrupted renderAt:[[interrupted valueForKey:@"began"] doubleValue]+0.30];
    UIView *moving = [[interrupted valueForKey:@"pearls"] firstObject];
    CGRect departure = moving.frame;
    CGFloat alpha = moving.alpha;
    [interrupted retract];
    double returning = [[interrupted valueForKey:@"phaseStart"] doubleValue];
    [interrupted renderAt:returning];
    check(CGRectEqualToRect(departure, moving.frame) && moving.alpha == alpha, "mid-drop return starts at the visible position, scale and opacity");
    [interrupted renderAt:returning+0.1];
    check([[[interrupted valueForKey:@"pearls"] lastObject] alpha] == 0, "undelivered beads stay invisible on replacement");
    [interrupted clear];
    for (NSString *code in @[@"0482", @"048210", @"04821039", @"aB07c2"]) {
        IKCodeBeadsView *stage = make(code, NO, NO, NO);
        [stage renderAt:[[stage valueForKey:@"began"] doubleValue]+1.2];
        NSArray<UIView *> *letters = [stage valueForKey:@"pearls"];
        check([[[letters valueForKeyPath:@"letter.text"] componentsJoinedByString:@""] isEqual:code],
              "leading zeroes and mixed case survive");
        check(CGRectContainsRect(stage.bounds, letters.firstObject.frame) && CGRectContainsRect(stage.bounds, letters.lastObject.frame),
              "all digits fit");
        if (code.length == 6 || code.length == 8) {
            NSUInteger mid = code.length/2;
            check(CGRectGetMinX(letters[mid].frame)-CGRectGetMaxX(letters[mid-1].frame) > 8, "center grouping gap");
        }
        NSString *kind = [code isEqual:@"aB07c2"] ? @"mixed" : [NSString stringWithFormat:@"%lu", (unsigned long)code.length];
        writeBeadFrame(stage, [@"dark-" stringByAppendingString:kind], NO, NO);
        writeBeadFrame(stage, [@"light-" stringByAppendingString:kind], YES, NO);
        [stage clear];
    }
    for (NSString *variant in @[@"reduced-motion", @"landscape", @"classic"]) {
        BOOL reduced = [variant isEqual:@"reduced-motion"], landscape = [variant isEqual:@"landscape"];
        IKCodeBeadsView *stage = make(@"048210", [variant isEqual:@"classic"], reduced, landscape);
        double began = [[stage valueForKey:@"began"] doubleValue];
        [stage renderAt:began+0.07];
        UIView *first = [[stage valueForKey:@"pearls"] firstObject];
        CGPoint from = first.center;
        CGFloat opacity = first.alpha;
        [stage renderAt:began+1.4];
        if (reduced) check(CGPointEqualToPoint(from, first.center) && opacity < first.alpha, "reduced motion fades in at rest");
        writeBeadFrame(stage, variant, NO, landscape);
        [stage clear];
    }
    IKCodeBeadsView *demo = make(@"048210", NO, NO, NO);
    double began = [[demo valueForKey:@"began"] doubleValue];
    [demo renderAt:began+5.65];
    check(demo.isAccessibilityElement && [demo.code isEqual:@"048210"], "the number stays readable for the selected duration");
    [demo renderAt:began+7.5];
    check(!demo.code, "preview completes the return");
    printf("Bead motion: entry, countdown and return, four formats on two backgrounds, reduced motion, landscape, classic and inline preview passed\n");
}

static void verifyCodeReels(void) {
    for (NSString *code in @[@"0482", @"048210", @"04821039", @"aB07c2"]) {
        BOOL reduced = code.length == 4, landscape = code.length == 8;
        IKCodeBeadsView *stage = [[IKCodeBeadsView alloc] initWithCode:code tint:UIColor.systemMintColor
            classic:reduced duration:0 reduceMotion:reduced style:IKCodeDisplayStyleReel];
        stage.frame = CGRectMake(0, 0, landscape ? 740 : 320, 144);
        stage.islandBottom = landscape ? 0 : 48;
        [stage start];
        double began = [[stage valueForKey:@"began"] doubleValue];
        UIView *reel = [stage valueForKey:@"panel"];
        NSArray<UIView *> *strips = [reel valueForKey:@"strips"];
        [stage renderAt:began+0.25];
        check(strips.count == code.length && (reduced ? strips.firstObject.transform.ty == strips.lastObject.transform.ty :
              strips.firstObject.transform.ty < strips.lastObject.transform.ty), "reel digits roll independently or show the final glyph immediately with reduced motion");
        if ([code isEqual:@"aB07c2"]) writeBeadFrame(stage, @"reel-rolling", NO, landscape);
        [stage renderAt:began+1.2];
        NSMutableString *visible = [NSMutableString string];
        for (UIView *strip in strips) {
            UILabel *last = (UILabel *)strip.subviews.lastObject;
            check(CGRectEqualToRect([last convertRect:last.bounds toView:strip.superview], strip.superview.bounds),
                  "locked reel exposes exactly the final character");
            [visible appendString:last.text];
        }
        check([visible isEqual:code] && CGRectContainsRect(stage.bounds, reel.frame) &&
              [stage pointInside:reel.center withEvent:nil] && ![stage pointInside:CGPointMake(1, 140) withEvent:nil],
              "reading order, zeroes, case, fit and touch passthrough on the locked reel");
        if ([code isEqual:@"aB07c2"]) writeBeadFrame(stage, @"reel-locked", YES, landscape);
        check([stage accessibilityActivate] && ![stage pointInside:reel.center withEvent:nil], "tap releases the displayed reel");
        [stage renderAt:[[stage valueForKey:@"phaseStart"] doubleValue]+1];
        check(!stage.code && !stage.accessibilityValue && !reel.superview, "retraction clears the reel");
    }
    puts("Code reel: staggered drums, four formats, reduced motion, landscape, hit tests and dismissal passed");
}

static IKCodeBeadsView *makeCodeStyle(IKCodeDisplayStyle style, NSString *code, BOOL reduced, BOOL landscape) {
    NSTimeInterval stay = style >= IKCodeDisplayStyleEnvelope ? 4.3 : 0;
    IKCodeBeadsView *view = [[IKCodeBeadsView alloc] initWithCode:code tint:UIColor.systemMintColor
        classic:reduced || (style >= IKCodeDisplayStyleRabbit && code.length == 6)
        duration:stay reduceMotion:reduced style:style];
    view.frame = CGRectMake(0, 0, landscape ? 594 : 320, 148);
    view.islandBottom = landscape ? 0 : 48;
    [view start];
    return view;
}

static void verifyCornerTransit(void) {
    for (IKCodeDisplayStyle style = IKCodeDisplayStyleEnvelope; style <= IKCodeDisplayStylePennants; style++) {
        for (NSNumber *width in @[@430, @320]) {
            CGFloat w = width.doubleValue;
            IKCodeBeadsView *view = makeCodeStyle(style, w > 400 ? @"0aB7C2" : @"00AbCd78", NO, NO);
            view.frame = CGRectMake(0, 0, w, 148);
            CGRect island = CGRectMake((w-125)/2, 11, 125, 37);
            view.occupiedIsland = island;
            UIView *actor = [view valueForKey:@"panel"];
            double start = [[view valueForKey:@"began"] doubleValue];
            CGFloat lastX = -100;
            BOOL left = NO, inside = NO, right = NO;
            for (NSInteger frame = 1; frame <= 49; frame++) {
                [view renderAt:start+frame/60.0];
                CGPoint head = [actor convertPoint:CGPointMake(CGRectGetMaxX(actor.bounds)-25,
                                                                CGRectGetMidY(actor.bounds)) toView:view];
                check(near(head.y, CGRectGetMidY(island), 0.2), "the travelling character stays in the island row through the crossing");
                check(head.x >= lastX && head.x-lastX < (frame == 1 ? 120 : 16), "travel is continuous from left to right");
                lastX = head.x;
                if (frame == 10 || frame == 25 || frame == 44) {
                    [actor.layer displayIfNeeded];
                    [[[view valueForKey:@"ribbonTail"] layer] displayIfNeeded];
                    // Exclude the antialiased boundary of a scaled 1× host backing store.
                    CGRect core = CGRectInset(island, island.size.height/2+1, 2);
                    double ink = lyricInkInRect(view.layer, core);
                    if (ink) fprintf(stderr, "island interior style=%ld width=%.0f frame=%ld alphaSum=%.0f\n",
                                     (long)style, w, (long)frame, ink);
                    check(ink == 0, "the island occludes the character and its trail in the rendered frame");
                    if (frame != 25) check(lyricInkInRect(view.layer, actor.frame) > 0, "character ink is visible on each side of the island");
                }
                left |= head.x < CGRectGetMinX(island);
                inside |= CGRectContainsPoint(island, head);
                right |= head.x > CGRectGetMaxX(island);
            }
            [view renderAt:start+1.4];
            check(left && inside && right && CGRectContainsRect(view.bounds, actor.frame) &&
                  !CGRectIntersectsRect(island, actor.frame), "the complete number docks visibly after crossing the cutout");
            [view clear];
        }
    }
    puts("Island transit: seven characters, 430/320 pt, continuous horizontal travel and rendered occlusion passed");
}

static void verifyNewCodeStyles(void) {
    NSMutableSet *restingArtwork = [NSMutableSet set];
    for (IKCodeDisplayStyle style = IKCodeDisplayStyleFilm; style <= IKCodeDisplayStyleMatrix; style++) {
        for (NSString *code in @[@"0482", @"048210", @"04821039", @"aB07c2"]) {
            BOOL reduced = code.length == 4, landscape = code.length == 8;
            IKCodeBeadsView *view = makeCodeStyle(style, code, reduced, landscape);
            UIView *surface = [view valueForKey:@"panel"] ?: [[view valueForKey:@"pearls"] firstObject];
            double began = [[view valueForKey:@"began"] doubleValue];
            [view renderAt:began+0.09];
            CGRect first = surface.frame;
            CGFloat opacity = surface.alpha;
            NSData *early = UIImagePNGRepresentation(codeFrame(view, YES, landscape, 1));
            [view renderAt:began+0.38];
            if (style == IKCodeDisplayStyleOrbit && !reduced)
                check([(CAShapeLayer *)[view valueForKey:@"orbitTrail"] path] != NULL, "orbit leaves a tail while travelling");
            [view renderAt:began+1.40];
            NSData *settled = UIImagePNGRepresentation(codeFrame(view, YES, landscape, 1));
            check(![early isEqual:settled] && view.style == style, "revealed artwork differs from its entry frame");
            check(!reduced || (CGRectEqualToRect(first, surface.frame) && opacity < surface.alpha), "reduced motion fades at the final position");
            check([[view.accessibilityValue stringByReplacingOccurrencesOfString:@" " withString:@""] isEqual:code],
                  "leading zeroes and letter case are retained");
            check(CGRectContainsRect(view.bounds, surface.frame) && [view pointInside:surface.center withEvent:nil] &&
                  ![view pointInside:CGPointMake(1, 145) withEvent:nil], "visible target fits and the wallpaper passes through");
            if ([code isEqual:@"aB07c2"]) [restingArtwork addObject:settled];
            [view retract];
            double departure = [[view valueForKey:@"phaseStart"] doubleValue];
            CGRect from = surface.frame;
            [view renderAt:departure];
            check(CGRectEqualToRect(from, surface.frame) && ![view pointInside:surface.center withEvent:nil],
                  "return starts at the visible surface and releases touches");
            [view renderAt:departure+1.4];
            check(!view.code && !view.accessibilityValue && !surface.superview, "return retires the entire code");
        }
        IKCodeBeadsView *interrupted = makeCodeStyle(style, @"048210", NO, NO);
        [interrupted renderAt:[[interrupted valueForKey:@"began"] doubleValue]+0.27];
        UIView *current = [interrupted valueForKey:@"panel"] ?: [[interrupted valueForKey:@"pearls"] firstObject];
        CGRect frame = current.frame;
        [interrupted accessibilityActivate];
        [interrupted renderAt:[[interrupted valueForKey:@"phaseStart"] doubleValue]];
        check(CGRectEqualToRect(frame, current.frame), "interrupted entry retracts from the current position");
        [interrupted clear];
    }
    check(restingArtwork.count == 4, "all four styles have distinct resting artwork");
    puts("Four new code styles: distinct artwork, four formats, reduced motion, landscape, touch routing and interrupted transitions passed");
}

@interface IKCornerContainer : UIView
@end
@implementation IKCornerContainer
- (UIEdgeInsets)safeAreaInsets { return UIEdgeInsetsMake(59, 0, 34, 0); }
@end

static void verifyCornerCodeStyles(void) {
    for (NSInteger style = 9; style <= 12; style++)
        check(IKCodeStyleForValue(style) == style, "the four new character styles round-trip through the renderer");
    NSMutableSet *artwork = [NSMutableSet set];
    for (IKCodeDisplayStyle style = IKCodeDisplayStyleEnvelope; style <= IKCodeDisplayStyleLock; style++) {
        for (NSString *code in @[@"0004", @"02aB7", @"0aB729", @"0000123", @"0xAB3429"]) {
            BOOL reduced = code.length == 4;
            IKCodeBeadsView *view = makeCodeStyle(style, code, reduced, NO);
            check(view.style == style, "the three corner styles survive selection in the real renderer");
            UIView *panel = [view valueForKey:@"panel"];
            double began = [[view valueForKey:@"began"] doubleValue];
            [view renderAt:began+0.10];
            CGRect entry = panel.frame;
            CGFloat entryAlpha = panel.alpha;
            if (!reduced) {
                check(CGRectGetMaxX(entry) < 76 && [view pointInside:panel.center withEvent:nil], "only the travelling character receives taps at entry");
                [view renderAt:began+0.41];
                check(panel.center.x > 130 && panel.center.x < 170 && ![view pointInside:CGPointMake(275, panel.center.y) withEvent:nil],
                      "the moving target crosses the screen without reserving its destination");
            }
            [view renderAt:began+0.82];
            CGFloat dock = CGRectGetMaxX(panel.frame);
            [view renderAt:began+1.30];
            check(reduced ? (CGRectEqualToRect(entry, panel.frame) && entryAlpha < panel.alpha) :
                  (panel.frame.size.width > 2*entry.size.width && near(CGRectGetMaxX(panel.frame), dock, 0.1)),
                  "right dock unfolds left or fades in place when motion is reduced");
            check(near(dock, CGRectGetWidth(view.bounds)-10, 0.1) && CGRectGetMinY(panel.frame) >= view.islandBottom,
                  "the final label clears the camera and right screen edge");
            NSAttributedString *text = [panel valueForKey:@"text"];
            check([text.string isEqual:code] && text.size.width+50 <= panel.bounds.size.width &&
                  [[view.accessibilityValue stringByReplacingOccurrencesOfString:@" " withString:@""] isEqual:code],
                  "drawn text and VoiceOver preserve every character and its case");
            CGPoint first = CGPointMake(CGRectGetMinX(panel.frame)+10, panel.center.y);
            check([view pointInside:first withEvent:nil] && ![view pointInside:CGPointMake(10, panel.center.y) withEvent:nil] &&
                  ![view pointInside:CGPointMake(first.x, CGRectGetMinY(panel.frame)+1) withEvent:nil],
                  "the number accepts taps and adjacent transparent space passes through");
            if (code.length == 6) [artwork addObject:UIImagePNGRepresentation(codeFrame(view, NO, NO, 1))];
            check([view accessibilityActivate], "the corner character can be dismissed by tapping");
            [view renderAt:[[view valueForKey:@"phaseStart"] doubleValue]+0.8];
            check(!view.code && !view.accessibilityValue && !panel.superview, "withdrawal releases the number and the artwork");
        }
        IKCodeBeadsView *view = makeCodeStyle(style, @"01234567", NO, NO);
        UIView *panel = [view valueForKey:@"panel"];
        IKCornerContainer *container = [[IKCornerContainer alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
        [container addSubview:view];
        for (NSNumber *value in @[@(UIInterfaceOrientationLandscapeLeft), @(UIInterfaceOrientationLandscapeRight), @(UIInterfaceOrientationPortrait)]) {
            UIInterfaceOrientation orientation = value.integerValue;
            [view layoutInContainer:container orientation:orientation];
            [view renderAt:[[view valueForKey:@"began"] doubleValue]+1.3];
            CGRect physical = [view convertRect:panel.frame toView:container];
            check(CGRectContainsRect(UIEdgeInsetsInsetRect(container.bounds, container.safeAreaInsets), physical),
                  "rotating the portrait HUD maps each side of the notch into the corner route");
        }
        [view renderAt:[[view valueForKey:@"began"] doubleValue]+0.38];
        CGRect from = panel.frame;
        [view retract];
        double departure = [[view valueForKey:@"phaseStart"] doubleValue];
        [view renderAt:departure];
        check(CGRectEqualToRect(panel.frame, from) && ![view pointInside:panel.center withEvent:nil], "interrupted travel withdraws from its current location and releases touches");
        [view clear];
    }
    check(artwork.count == 3 && IKCodeStyleForValue(13) == IKCodeDisplayStyleBeads, "three distinct corner illustrations and a safe unknown-style fallback");
    puts("Corner styles: 3 characters, 4-8 digits and mixed case, rotation, reduced motion, dismissal and touch routing passed");
}

static void verifyCharacterDesigns(void) {
    NSMutableSet *restingFrames = [NSMutableSet set];
    BOOL sawScaledCountdown = NO;
    for (IKCodeDisplayStyle style = IKCodeDisplayStyleRabbit; style <= IKCodeDisplayStylePennants; style++) {
        for (NSString *code in @[@"0482", @"0aB7C2", @"00AbCd78"]) {
            BOOL reduced = code.length == 4;
            IKCodeBeadsView *view = makeCodeStyle(style, code, reduced, NO);
            view.frame = CGRectMake(0, 0, 430, 148);
            view.occupiedIsland = CGRectMake(152.5, 11, 125, 37);
            UIView *panel = [view valueForKey:@"panel"];
            double start = [[view valueForKey:@"began"] doubleValue];
            [view renderAt:start+0.20];
            CGRect early = panel.frame;
            if (!reduced) {
                [view renderAt:start+0.41];
                if (style == IKCodeDisplayStyleRibbon) {
                    UIView *tail = [view valueForKey:@"ribbonTail"];
                    check([tail valueForKey:@"curve"] && tail.alpha > 0.8, "ribbon unspools before the bow ties");
                    [view renderAt:start+0.90];
                    __block NSUInteger curves = 0;
                    UIBezierPath *curve = [tail valueForKey:@"curve"];
                    CGPathApplyWithBlock(curve.CGPath, ^(const CGPathElement *element) {
                        if (element->type == kCGPathElementAddCurveToPoint) curves++;
                    });
                    CGFloat open = [[panel valueForKey:@"open"] doubleValue];
                    CGPoint knot = [panel convertPoint:CGPointMake(panel.bounds.size.width-25, 15+5*(1-open)) toView:view];
                    CGPoint end = CGPathGetCurrentPoint(curve.CGPath);
                    check(curves == 1 && curve.lineCapStyle == kCGLineCapRound &&
                          hypot(end.x-knot.x, end.y-knot.y) < 0.1, "ribbon stays attached to the bow");
                    if (code.length == 6)
                        check(CGRectGetMaxY(CGPathGetBoundingBox(curve.CGPath)) < CGRectGetMaxY(view.occupiedIsland),
                              "the ribbon itself follows the island row without diving beneath it");
                }
                if (style == IKCodeDisplayStyleBubble)
                    check([[panel valueForKey:@"open"] doubleValue] == 0, "bubble travels intact before it pops");
                if (style == IKCodeDisplayStylePennants) {
                    NSArray *flags = [panel valueForKey:@"flags"];
                    check([[[flags valueForKey:@"string"] componentsJoinedByString:@""] isEqual:code] &&
                          [[panel valueForKey:@"open"] doubleValue] > 0.3, "one pennant per character unfurls behind the cloud");
                }
            }
            [view renderAt:start+1.35];
            check(CGRectIsEmpty([[panel valueForKey:@"occludedRect"] CGRectValue]), "the parked character is drawn unclipped");
            if (panel.transform.d < 0.99) {
                UIView *countdown = [view valueForKey:@"countdown"];
                check(countdown.alpha > 0 && near(CGRectGetMinY(countdown.frame)-CGRectGetMaxY(panel.frame), 7, 0.1),
                      "the visible countdown stays seven points below the scaled character");
                sawScaledCountdown = YES;
            }
            check(near(CGRectGetMaxX(panel.frame), 420, 0.1) && !CGRectIntersectsRect(panel.frame, view.occupiedIsland) &&
                  [view pointInside:panel.center withEvent:nil] && ![view pointInside:CGPointMake(215,30) withEvent:nil],
                  "right dock and the physical cutout have disjoint touch regions");
            NSAttributedString *text = [panel valueForKey:@"text"];
            UIColor *ink = [text attribute:NSForegroundColorAttributeName atIndex:0 effectiveRange:NULL];
            CGFloat r, g, b, a;
            check([ink getRed:&r green:&g blue:&b alpha:&a] && MAX(r, MAX(g,b)) < 0.32 && a == 1,
                  "the pastel characters retain dark readable ink in both themes");
            if (panel.frame.size.height < 44) {
                check([view pointInside:CGPointMake(panel.center.x, panel.center.y+21.5) withEvent:nil] &&
                      ![view pointInside:CGPointMake(panel.center.x, panel.center.y+30) withEvent:nil],
                      "scaled dock keeps a 44-point reading target and releases the surrounding screen");
            }
            if (reduced) check(CGRectEqualToRect(early, panel.frame), "reduced motion never travels");
            if (code.length == 6) {
                check(panel.center.y < view.islandBottom, "six characters dock beside the island in the status row");
                [restingFrames addObject:UIImagePNGRepresentation(codeFrame(view, YES, NO, 1))];
                [view renderAt:start+3.61];
                check([[panel valueForKey:@"expression"] doubleValue] > 0.8, "idle expression wakes between reading intervals");
            }
            view.occupiedIsland = CGRectMake(20, 10, 390, 112);
            view.frame = CGRectMake(0, 0, 430, 250);
            [view renderAt:start+1.4];
            check(CGRectGetMinY(panel.frame) > CGRectGetMaxY(view.occupiedIsland), "expanded island pushes the dock below it");
            view.frame = CGRectMake(0, 0, 320, 230);
            view.occupiedIsland = CGRectMake(97.5, 11, 125, 37);
            [view renderAt:start+1.45];
            check(CGRectContainsRect(view.bounds, panel.frame) && !CGRectIntersectsRect(view.occupiedIsland, panel.frame),
                  "long strings fit a narrow screen and keep clear of the camera");
            view.placement = IKCodePlacementBelowIsland;
            [view renderAt:start+1.5];
            check(near(panel.center.x, 160, 0.1) && CGRectGetMinY(panel.frame) > view.islandBottom, "independent below-island placement");
            CGPoint lastPosition = panel.center;
            check([view accessibilityActivate], "the parked number accepts dismissal");
            double departure = [[view valueForKey:@"phaseStart"] doubleValue];
            [view renderAt:departure+0.1];
            if (!reduced) check([[panel valueForKey:@"expression"] doubleValue] > 0, "tap triggers the exit expression");
            [view renderAt:departure+0.8];
            check(!view.code && !panel.superview && ![view pointInside:lastPosition withEvent:nil], "withdrawal clears the target");
        }
    }
    for (IKCodeDisplayStyle style = IKCodeDisplayStyleBeads; style <= IKCodeDisplayStyleMatrix; style++) {
        IKCodeBeadsView *view = makeCodeStyle(style, @"0a42", YES, NO);
        view.frame = CGRectMake(0, 0, 430, 148);
        view.placement = IKCodePlacementTopCorner;
        view.occupiedIsland = CGRectMake(152.5, 11, 125, 37);
        [view renderAt:[[view valueForKey:@"began"] doubleValue]+1.4];
        UIView *item = [view valueForKey:@"panel"] ?: [[view valueForKey:@"pearls"] firstObject];
        check(CGRectGetMinX(item.frame) >= CGRectGetMaxX(view.occupiedIsland) &&
              [view pointInside:item.center withEvent:nil], "the original six styles can independently use the corner");
        [view clear];
    }
    check(restingFrames.count == 4, "the four new designs have distinct reading frames");
    check(sawScaledCountdown, "a narrow corner exercised the scaled countdown");
    puts("Corner artwork: shared island silhouette, ribbon to bow and 7 pt scaled countdown passed");
    puts("Character designs: peek, ribbon, bubble and pennants; status row, expanded island, reduced motion and dismissal passed");
}

static void writeStyleComparison(IKCodeDisplayStyle first) {
    BOOL corners = first == IKCodeDisplayStyleEnvelope, characters = first == IKCodeDisplayStyleRabbit;
    NSString *path = NSProcessInfo.processInfo.environment[characters ? @"IK_CHARACTER_CLIP" : corners ? @"IK_CORNER_CLIP" : @"IK_STYLE_CLIP"];
    if (!path.length) return;
    NSArray *names = characters ? @[@"信封团子", @"水滴小幽灵", @"滚滚小锁", @"兔耳躲猫猫", @"蝴蝶结丝带", @"泡泡糖", @"云朵彩旗"] :
        corners ? @[@"信封团子", @"水滴小幽灵", @"滚滚小锁"] : @[@"显影", @"霓虹", @"星轨", @"点阵"];
    NSMutableArray<IKCodeBeadsView *> *views = [NSMutableArray array];
    IKCodeDisplayStyle initial = characters ? IKCodeDisplayStyleEnvelope : first;
    for (IKCodeDisplayStyle style = initial; style < initial+(NSInteger)names.count; style++) {
        IKCodeBeadsView *view = makeCodeStyle(style, @"aB07c2", NO, NO);
        if (characters) {
            view.frame = CGRectMake(0, 0, 430, 112);
            view.occupiedIsland = CGRectMake(152.5, 11, 125, 37);
        }
        [views addObject:view];
    }
    const int frames = characters ? 68 : 58, exitFrame = characters ? 51 : 37;
    const double step = characters ? 0.04 : 0.05;
    CGImageDestinationRef gif = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path],
        CFSTR("com.compuserve.gif"), frames, NULL);
    check(gif != NULL, "create four-style comparison");
    CGImageDestinationSetProperties(gif, (__bridge CFDictionaryRef)@{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFLoopCount:@0}});
    NSDictionary *timing = @{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFDelayTime:@(step)}};
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1; format.opaque = YES;
    CGSize grid = characters ? CGSizeMake(430, 140*names.count) : corners ? CGSizeMake(320, 528) : CGSizeMake(640, 352);
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:grid format:format];
    NSMutableArray<UIImage *> *stills = [NSMutableArray array];
    for (int frame = 0; frame < frames; frame++) { @autoreleasepool {
        UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
            [[UIColor colorWithWhite:0.08 alpha:1] setFill];
            UIRectFill((CGRect){CGPointZero, grid});
            for (NSUInteger i = 0; i < views.count; i++) {
                IKCodeBeadsView *view = views[i];
                if (frame == exitFrame) [view accessibilityActivate];
                double origin = [[view valueForKey:frame < exitFrame ? @"began" : @"phaseStart"] doubleValue];
                [view renderAt:origin+step*(frame < exitFrame ? frame : frame-exitFrame)];
                CGPoint tile = characters ? CGPointMake(0, i*140) : corners ? CGPointMake(0, i*176) : CGPointMake(i%2*320, i/2*176);
                [names[i] drawAtPoint:CGPointMake(tile.x+10, tile.y+4) withAttributes:@{
                    NSFontAttributeName:[UIFont systemFontOfSize:14 weight:UIFontWeightSemibold], NSForegroundColorAttributeName:UIColor.whiteColor}];
                [codeFrame(view, i == 0 || i == 3, NO, 1) drawAtPoint:CGPointMake(tile.x,tile.y+28)];
            }
        }];
        CGImageDestinationAddImage(gif, image.CGImage, (__bridge CFDictionaryRef)timing);
        if ((corners && (frame == 2 || frame == 9 || frame == 25)) ||
            (characters && (frame == 5 || frame == 9 || frame == 11 || frame == 14 || frame == 35))) [stills addObject:image];
    }}
    check(CGImageDestinationFinalize(gif), "export the native animations");
    CFRelease(gif);
    if (stills.count) {
        UIGraphicsImageRenderer *sheet = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(grid.width*stills.count, grid.height) format:format];
        UIImage *contact = [sheet imageWithActions:^(UIGraphicsImageRendererContext *context) {
            for (NSUInteger i = 0; i < stills.count; i++) [stills[i] drawAtPoint:CGPointMake(i*grid.width, 0)];
        }];
        check([UIImagePNGRepresentation(contact) writeToFile:[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"png"] atomically:YES],
              "export entry, travel and reading frames");
    }
    for (IKCodeBeadsView *view in views) [view clear];
}

// Replay an interrupted delivery and a reel tap with the shipping renderer.
static void writeCodeClip(IKCodeDisplayStyle style) {
    NSString *folder = NSProcessInfo.processInfo.environment[@"IK_CODE_CLIPS"];
    if (!folder.length) return;
    BOOL beads = style == IKCodeDisplayStyleBeads;
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:beads ? @"落珠换码.gif" : @"拨轮滚字.gif"]];
    NSUInteger frames = beads ? 80 : 60;
    CGImageDestinationRef gif = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("com.compuserve.gif"), frames, NULL);
    check(gif != NULL, "create motion evidence");
    CGImageDestinationSetProperties(gif, (__bridge CFDictionaryRef)@{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFLoopCount:@0}});
    NSDictionary *timing = @{(id)kCGImagePropertyGIFDictionary:@{(id)kCGImagePropertyGIFDelayTime:@0.05}};
    IKCodeBeadsView *(^sample)(NSString *) = ^(NSString *code) {
        IKCodeBeadsView *stage = [[IKCodeBeadsView alloc] initWithCode:code tint:UIColor.systemMintColor classic:NO duration:8 reduceMotion:NO style:style];
        stage.frame = CGRectMake(0, 0, 350, 134);
        stage.islandBottom = 48;
        [stage start];
        return stage;
    };
    IKCodeBeadsView *stage = sample(beads ? @"048210" : @"aB07c2");
    CFTimeInterval origin = [[stage valueForKey:@"began"] doubleValue];
    BOOL waiting = NO;
    for (NSUInteger i = 0; i < frames; i++) { @autoreleasepool {
        double t = i*0.05;
        if (beads && i == 10) {
            [stage retract];
            origin = [[stage valueForKey:@"phaseStart"] doubleValue] - t;
            waiting = YES;
        } else if (!stage.code && waiting) {
            stage = sample(@"0735");
            origin = [[stage valueForKey:@"began"] doubleValue] - t;
            waiting = NO;
        }
        if (i == (beads ? 46 : 27)) {
            [stage accessibilityActivate];
            origin = [[stage valueForKey:@"phaseStart"] doubleValue] - t;
        }
        [stage renderAt:origin+t];
        CGImageDestinationAddImage(gif, codeFrame(stage, !beads, NO, 1).CGImage, (__bridge CFDictionaryRef)timing);
    }}
    check(CGImageDestinationFinalize(gif), "write the full UIKit motion clip");
    CFRelease(gif);
    [stage clear];
}

int main(void) { @autoreleasepool {
    verifyCornerTransit();
    verifyAdaptiveLyrics();
    verifyLineChanges();
    verifyLyricChanges();
    verifyCodeLayout();
    verifyCodeReels();
    verifyNewCodeStyles();
    verifyCornerCodeStyles();
    verifyCharacterDesigns();
    writeStyleComparison(IKCodeDisplayStyleFilm);
    writeStyleComparison(IKCodeDisplayStyleEnvelope);
    writeStyleComparison(IKCodeDisplayStyleRabbit);
    writeCodeClip(IKCodeDisplayStyleBeads);
    writeCodeClip(IKCodeDisplayStyleReel);
    verifyLyricFaces();
    verifyExpandedLyricClipping();
    verifyDroplet();
    recordGlassMorphIfRequested();
    // ---- 进度环遮罩的角度 ----
    check(near(IKRingAngle(100,100,0,0), -M_PI_2, 1e-6), "ring starts at twelve o'clock");
    check(near(IKRingAngle(100,100,0,0.25), 0, 1e-6), "quarter of a square is three o'clock");
    check(near(IKRingAngle(100,100,0,0.5), M_PI_2, 1e-6), "half is six o'clock");
    check(near(IKRingAngle(100,100,0,0.75), M_PI, 1e-6), "three quarters is nine o'clock");
    check(near(IKRingAngle(100,100,0,0.999), 1.5*M_PI, 0.02) && near(IKRingAngle(100,100,0,1), 1.5*M_PI, 1e-6), "full ring");
    CGFloat last = -10;
    BOOL monotonic = YES;
    for (int i = 0; i <= 200; i++) {
        CGFloat a = IKRingAngle(378, 92, 35, i / 200.0);
        if (a < last - 1e-6) monotonic = NO;
        last = a;
    }
    check(monotonic, "ring angle grows clockwise along a capsule");

    // ---- 单行歌词、覆盖模式 ----
    IKIslandView *v = [[IKIslandView alloc] initWithFrame:CGRectMake(0,0,381,78)];
    v.coversCutout = YES;
    v.cutoutBand = 38;
    v.cutoutWidth = 125;
    v.lyricLines = 1;
    v.state = IKStateLyric;
    v.showsProgress = YES;
    v.progress = 0.7;
    [v setLyric:@"当前句" title:@"歌名" lineDuration:8 elapsed:4 playing:NO];
    [v layoutIfNeeded];
    UIView *row1 = [v valueForKey:@"row1"], *row2 = [v valueForKey:@"row2"];
    UIView *track = [row1 valueForKey:@"track"], *track2 = [row2 valueForKey:@"track"];
    UIView *ring = [v valueForKey:@"ring"], *outline = [v valueForKey:@"ringTrack"];
    UIView *ringBox = [v valueForKey:@"ringBox"], *ringHolder = [v valueForKey:@"ringHolder"];
    UIView *content = [v valueForKey:@"content"], *wedge = [v valueForKey:@"ringWedge"];
    check([[row1 valueForKey:@"text"] isEqual:@"当前句"] && row2.hidden, "one lyric row");
    check(v.showsLyricText && v.hiddenTextRows == 2, "diagnostics report a visible first lyric row and a hidden second row");
    check(v.cover.bounds.size.width == 38, "single row cover");

    CGFloat W = v.bounds.size.width;
    v.lyricAlignment = 0;
    [v layoutIfNeeded];
    check(near(track.frame.origin.x, 0, 0.01), "left alignment starts at the row");
    v.lyricAlignment = 2;
    [v layoutIfNeeded];
    check(near(CGRectGetMaxX(track.frame), row1.bounds.size.width, 0.01), "right alignment ends at the row");
    v.lyricAlignment = 1;
    [v layoutIfNeeded];
    check(near(textCenter(row1, track), W / 2, 0.5), "center alignment uses the shell midline, not the text area");
    check(CGRectGetMinX(row1.frame) > 40 && !near(CGRectGetMidX(row1.frame), W / 2, 5),
          "fixture: the text area itself is off-center because of the cover");

    // 自定义：左右偏移、到边停住、上下偏移不进开孔那条
    v.lyricAlignment = 3;
    v.lyricOffsetX = 40;
    [v layoutIfNeeded];
    check(near(textCenter(row1, track), W / 2 + 40, 0.5), "custom offset moves the text center");
    v.lyricOffsetX = -200;
    [v layoutIfNeeded];
    check(near(track.frame.origin.x, 0, 0.01), "custom offset stops beside the cover");
    v.lyricOffsetX = 300;
    [v layoutIfNeeded];
    check(near(CGRectGetMaxX(track.frame), row1.bounds.size.width, 0.01), "custom offset stops at the right edge");
    v.lyricOffsetX = 0;
    CGFloat baseY = CGRectGetMinY(row1.frame);
    v.lyricOffsetY = 4;
    [v layoutIfNeeded];
    check(near(CGRectGetMinY(row1.frame), baseY + 4, 0.01), "custom offset moves the text down");
    v.lyricOffsetY = 12;
    [v layoutIfNeeded];
    check(CGRectGetMaxY(row1.frame) <= v.bounds.size.height - 3 + 0.01, "text never leaves the shell bottom");
    v.lyricOffsetY = -12;
    [v layoutIfNeeded];
    check(CGRectGetMinY(row1.frame) >= 38 + 1 - 0.01, "text never moves into the cutout band");
    v.lyricOffsetY = 0;
    v.lyricAlignment = 2;
    v.lyricOffsetX = 80;
    [v layoutIfNeeded];
    check(near(CGRectGetMaxX(track.frame), row1.bounds.size.width, 0.01), "offsets only apply to the custom position");
    v.lyricOffsetX = 0;

    NSString *longLine = [@"长歌词" stringByPaddingToLength:90 withString:@"长歌词" startingAtIndex:0];
    for (NSInteger choice = 0; choice <= 3; choice++) {
        v.lyricAlignment = choice;
        [v setLyric:longLine title:@"歌名" lineDuration:8 elapsed:0 playing:NO];
        [v layoutIfNeeded];
        check(track.bounds.size.width > row1.bounds.size.width && fabs(track.frame.origin.x)<0.01,
              "overflowing lyrics start at the first character for every alignment");
        [v setLyric:longLine title:@"歌名" lineDuration:8 elapsed:8 playing:NO];
        check(fabs(CGRectGetMaxX(track.frame) - row1.bounds.size.width)<0.01, "last character visible at line end");
    }

    // ---- 进度环：用视图描边画，几何跟着胶囊 ----
    CGRect expectRing = CGRectInset(v.bounds, 0.5, 0.5);
    check(CGRectEqualToRect(ring.frame, expectRing) && CGRectEqualToRect(outline.frame, expectRing),
          "ring hugs the shell edge");
    check(near(ring.layer.cornerRadius, v.layer.cornerRadius - 0.5, 0.01) && near(v.layer.cornerRadius, 36, 0.01),
          "ring corner follows the shell corner");
    check(ringBox.alpha == 1 && ringHolder.alpha == 1 && ring.maskView == wedge && ((CAShapeLayer *)wedge.layer).path,
          "progress ring visible and masked");
    check(near(wedge.center.x, expectRing.size.width / 2, 0.01) && near(wedge.center.y, expectRing.size.height / 2, 0.01),
          "wedge mask centered on the ring");
    NSArray *subs = v.subviews;
    check([subs indexOfObject:ringHolder] < [subs indexOfObject:content], "ring stays behind the cover and text");

    // ---- 双行 ----
    v.lyricAlignment = 1;
    v.lyricLines = 2;
    v.frame = CGRectMake(0,0,381,94);
    [v setLyric:@"当前句" title:@"歌名" lineDuration:8 elapsed:4 playing:NO];
    [v layoutIfNeeded];
    check(!row2.hidden && [[row1 valueForKey:@"text"] isEqual:@"歌名"] && [[row2 valueForKey:@"text"] isEqual:@"当前句"], "title above lyric");
    check(v.cover.bounds.size.width == 54 && CGRectGetMinX(row2.frame)>CGRectGetMaxX(v.cover.frame), "two row cover clears lyrics");
    check(near(textCenter(row1, track), W / 2, 0.5) && near(textCenter(row2, track2), W / 2, 0.5),
          "both rows center on the shell midline");

    // ---- 形变：环在同一个动画块里跟着胶囊，内容逐帧排版 ----
    [v beginFollowingShell];
    v.showsProgress = NO;
    v.showsProgress = YES;
    check(ringBox.alpha == 1 && !ringBox.hidden && !ring.hidden, "ring stays visible while the shell resizes");
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.4 options:0 animations:^{
        v.frame = CGRectMake(60, 0, 260, 40);
        [v layoutIfNeeded];
    } completion:nil];
    check(hasAnimation(v.layer, @"bounds") && hasAnimation(v.layer, @"cornerRadius"), "fixture: shell animates in the block");
    check(hasAnimation(ring.layer, @"bounds") && hasAnimation(outline.layer, @"bounds") &&
          hasAnimation(ring.layer, @"cornerRadius") && hasAnimation(wedge.layer, @"position"),
          "ring geometry animates in the same block as the shell");
    CAAnimation *shellAnim = animationWithPrefix(v.layer, @"bounds"), *ringAnim = animationWithPrefix(ring.layer, @"bounds");
    check(shellAnim && ringAnim && [shellAnim class] == [ringAnim class] && near(shellAnim.duration, ringAnim.duration, 1e-6) &&
          near(shellAnim.beginTime, ringAnim.beginTime, 1e-3),
          "ring uses the same spring timing as the shell");
    if ([shellAnim isKindOfClass:[CASpringAnimation class]]) {
        CASpringAnimation *a = (CASpringAnimation *)shellAnim, *b = (CASpringAnimation *)ringAnim;
        check(a.stiffness == b.stiffness && a.damping == b.damping && a.mass == b.mass, "identical spring parameters");
    }
    check(CGRectEqualToRect(ring.frame, CGRectMake(0.5, 0.5, 259, 39)) && near(v.layer.cornerRadius, 20, 0.01),
          "ring and corner target the new shell");
    for (int i = 0; i <= 60; i++) {
        CGFloat f = i/60.;
        CGSize shell = CGSizeMake(119+262*f,31+63*f);
        [v layoutContentForSize:shell];
        check(CGRectEqualToRect(ring.frame, CGRectMake(0.5, 0.5, 259, 39)), "per-frame content layout leaves the ring to the animation");
        check(v.cover.hidden || CGRectGetMaxX(v.cover.frame)<=(shell.width-v.cutoutWidth)/2-6, "cover clears cutout");
        check(row2.hidden || CGRectGetMaxY(row2.frame)+5<=shell.height, "show only complete rows");
    }
    [v layoutContentForSize:CGSizeMake(198,51)];
    check(v.cover.hidden && row1.hidden && row2.hidden, "reported screenshot size");
    [v stopShellAnimations];
    check(!hasAnimation(v.layer, @"bounds") && !hasAnimation(ring.layer, @"bounds") && !hasAnimation(wedge.layer, @"position"),
          "stopping the shell also stops the ring");
    [v endFollowingShell];
    v.frame = CGRectMake(0, 0, 381, 94);
    [v layoutIfNeeded];
    check(!ring.hidden && ringBox.alpha == 1 && CGRectEqualToRect(ring.frame, CGRectInset(v.bounds, 0.5, 0.5)),
          "ring back on the settled shell");

    // ---- 进度环开关、内容淡出 ----
    v.showsProgress = NO;
    check(ringBox.alpha == 0, "progress off hides the ring");
    v.showsProgress = YES;
    v.contentAlpha = 0;
    check(ringHolder.alpha == 0 && content.alpha == 0, "ring fades with the content");
    v.contentAlpha = 1;
    [v crossfadeContent];
    check(content.alpha == 0 && v.contentAlpha == 0 && ringHolder.alpha == 1,
          "crossfade hides the old content but keeps the ring for its own fade");
    v.contentAlpha = 1;

    v.state = IKStateMusicCompact;
    [v layoutIfNeeded];
    check(row1.hidden && row2.hidden && !v.cover.hidden, "compact only displays music decorations");
    v.state = IKStateNotif;
    v.lyricAlignment = 3;
    v.lyricOffsetX = 60;
    [v setNotifTitle:@"发送者" message:@"正文"];
    [v layoutIfNeeded];
    check([[row1 valueForKey:@"alignment"] integerValue]==0 && [[row2 valueForKey:@"alignment"] integerValue]==0 &&
          near(track.frame.origin.x, 0, 0.01),
          "notification text keeps its own alignment");

    // ---- 悬挂歌词（覆盖模式）：方形封面、右边音柱、开孔下沿一行居中小字 ----
    v.lyricAlignment = 0;
    v.lyricOffsetX = 0;
    v.lyricLines = 1;
    v.frame = CGRectMake(0, 0, 262, 56.67);
    v.state = IKStateLyricHang;
    [v layoutIfNeeded];
    check(!v.cover.squared && near(v.cover.layer.cornerRadius, 13.5, 0.01),
          "hang keeps the round spinning disc while cover spinning is on");
    v.hangSquareCover = YES;   // “封面转动”关掉时才是不转的方形专辑图
    [v setLyric:@"Where am I without you" title:@"歌名" lineDuration:8 elapsed:2 playing:NO];
    [v layoutIfNeeded];
    UIView *bars = [v valueForKey:@"barsView"];
    check(!v.cover.hidden && !bars.hidden && !row1.hidden && row2.hidden, "hang shows cover, bars and one row");
    check(v.cover.squared && near(v.cover.layer.cornerRadius, round(27 * 0.22), 0.01) && v.cover.bounds.size.width == 27,
          "hang uses a rounded-square artwork");
    check(near(CGRectGetMidY(v.cover.frame), v.bounds.size.height / 2, 0.01) &&
          near(CGRectGetMidY(bars.frame), v.bounds.size.height / 2, 0.01), "artwork and bars centered vertically");
    check(near(CGRectGetMinY(row1.frame), 38 - 1, 0.01) && CGRectGetMaxY(row1.frame) <= v.bounds.size.height - 2,
          "hang lyric sits on the cutout's lower edge");
    check(CGRectGetMinX(row1.frame) >= CGRectGetMaxX(v.cover.frame) && CGRectGetMaxX(row1.frame) <= CGRectGetMinX(bars.frame),
          "hang lyric stays between artwork and bars");
    check([[row1 valueForKey:@"alignment"] integerValue] == 1 && near(textCenter(row1, track), v.bounds.size.width / 2, 0.5),
          "hang lyric centers on the shell midline even with left alignment chosen");
    check(((UILabel *)[row1 valueForKey:@"baseLabel"]).font.pointSize < 14, "hang lyric uses a small font");
    v.lyricAlignment = 3;
    v.lyricOffsetX = 10;
    [v layoutIfNeeded];
    check(near(textCenter(row1, track), v.bounds.size.width / 2 + 10, 0.5), "hang honors the custom offset");
    v.lyricOffsetX = 120;
    [v layoutIfNeeded];
    check(near(CGRectGetMaxX(track.frame), row1.bounds.size.width, 0.01), "hang offset stops before the bars");
    v.lyricAlignment = 0;
    v.lyricOffsetX = 0;
    [v layoutContentForSize:CGSizeMake(200, 45)];
    check(row1.hidden, "hang text hidden while the shell is too short");
    check(v.showsLyricText && v.hiddenTextRows == 3, "diagnostics distinguish loaded lyrics from text hidden by layout");
    [v layoutIfNeeded];
    v.state = IKStateMusicCompact;
    v.frame = CGRectMake(0, 0, 260, 39.67);
    [v layoutIfNeeded];
    check(!v.cover.squared && near(v.cover.layer.cornerRadius, 13.5, 0.01), "compact goes back to the round disc");
    v.hangSquareCover = NO;

    // ---- 录屏 ----
    UIView *dot = [v valueForKey:@"recordDot"];
    UILabel *recLabel = [v valueForKey:@"recordLabel"];
    check(dot.hidden && recLabel.hidden, "no record marks while not recording");
    v.recording = YES;
    [v layoutIfNeeded];
    check(!dot.hidden && recLabel.hidden && CGRectGetMaxX(dot.frame) <= CGRectGetMinX(bars.frame) &&
          near(CGRectGetMidY(dot.frame), CGRectGetMidY(bars.frame), 0.01), "recording dot beside the bars while music plays");
    v.state = IKStateRecord;
    v.recordElapsed = 83.4;
    [v layoutIfNeeded];
    check(!dot.hidden && !recLabel.hidden && v.cover.hidden && bars.hidden && row1.hidden, "record state shows dot and timer only");
    check([recLabel.text isEqualToString:@"01:23"], "record timer text");
    check(CGRectGetMaxX(dot.frame) <= (v.bounds.size.width - v.cutoutWidth) / 2 &&
          CGRectGetMinX(recLabel.frame) >= (v.bounds.size.width + v.cutoutWidth) / 2, "record marks stay outside the cutout");
    v.recordElapsed = 3725;
    check([recLabel.text isEqualToString:@"1:02:05"], "record timer over an hour");
    v.recording = NO;
    v.state = IKStateMusicCompact;
    [v layoutIfNeeded];
    check(dot.hidden, "dot gone after recording stops");

    // ---- 流光描边和呼吸背光 ----
    UIView *host = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 200)];
    [host addSubview:v];
    UIView *glow = [v valueForKey:@"glowBorderView"], *glowMask = [v valueForKey:@"glowMask"], *spinner = [v valueForKey:@"glowSpinner"];
    UIView *backlight = [v valueForKey:@"backlight"];
    NSArray<UIView *> *casters = [v valueForKey:@"casters"];
    v.frame = CGRectMake(85, 10, 260, 40);
    v.alpha = 1;
    v.contentAlpha = 1;
    v.showsProgress = YES;
    [v layoutIfNeeded];
    check(glow.alpha == 0 && backlight.alpha == 0, "glow is off by default");
    check(backlight.superview == host && [host.subviews indexOfObject:backlight] < [host.subviews indexOfObject:v] &&
          CGRectEqualToRect(backlight.frame, v.frame), "backlight sits behind the island in its superview");
    check(CGRectEqualToRect(ring.frame, CGRectInset(v.bounds, 0.5, 0.5)), "ring at the edge while the glow border is off");
    v.glowColors = @[UIColor.redColor, UIColor.greenColor, UIColor.blueColor];
    v.glowBorder = YES;
    v.glowBacklight = YES;
    [v layoutIfNeeded];
    check(glow.alpha == 1 && backlight.alpha == 1 && glow.maskView == glowMask, "glow border and backlight show when enabled");
    check(CGRectEqualToRect(glowMask.frame, v.bounds) && near(glowMask.layer.cornerRadius, v.layer.cornerRadius, 0.01) &&
          glowMask.layer.borderWidth == 2.5, "glow mask is a border ring hugging the shell");
    check(near(spinner.center.x, 130, 0.01) && near(spinner.center.y, 20, 0.01), "conic gradient is centered on the shell");
    check(CGRectEqualToRect(ring.frame, CGRectInset(v.bounds, 3.5, 3.5)) && near(ring.layer.cornerRadius, v.layer.cornerRadius - 3.5, 0.01),
          "progress ring moves inside the glow border");
    CAGradientLayer *gradient = [v valueForKey:@"glowGradient"];
    check(gradient.colors.count == 4 && CFEqual((__bridge CFTypeRef)gradient.colors.firstObject, (__bridge CFTypeRef)gradient.colors.lastObject),
          "gradient closes on its first color");
    BOOL inside = YES;
    for (UIView *caster in casters) {
        CGRect f = caster.frame;
        if (CGRectGetMinX(f) < 12 - 0.01 || CGRectGetMaxX(f) > 260 - 12 + 0.01 || CGRectGetMaxY(f) > 40 - 4 + 0.01 || CGRectGetMinY(f) < 40 * 0.5) inside = NO;
        if (caster.layer.shadowOpacity < 0.5 || !caster.layer.shadowColor) inside = NO;
    }
    check(casters.count == 3 && inside, "backlight casters hide behind the lower half of the shell and cast shadows");
    check(v.backlightRadius == 32 && casters.firstObject.layer.shadowRadius == 24, "start with twice the previous breathing radius");
    v.backlightRadius = 48;
    [v layoutIfNeeded];
    check(casters.firstObject.layer.shadowRadius == 36 && near(CGRectGetMinX(casters.firstObject.frame), 6, 0.01),
          "larger backlight widens the source and spreads the light farther");
    [v beginFollowingShell];
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0 options:0 animations:^{
        v.frame = CGRectMake(35, 10, 360, 95);
        [v layoutIfNeeded];
    } completion:nil];
    check(hasAnimation(backlight.layer, @"bounds") && hasAnimation(glowMask.layer, @"bounds") && hasAnimation(glowMask.layer, @"cornerRadius") &&
          hasAnimation(spinner.layer, @"position") && hasAnimation(casters[0].layer, @"bounds"),
          "glow border, mask, gradient and backlight animate in the same block as the shell");
    check(CGRectEqualToRect(backlight.frame, v.frame), "backlight targets the new shell frame");
    [v stopAnimations];
    check(!hasAnimation(backlight.layer, @"bounds") && !hasAnimation(glowMask.layer, @"bounds") && !hasAnimation(spinner.layer, @"position"),
          "stopping the shell also stops the glow geometry");
    v.contentAlpha = 0;
    check(glow.alpha == 0 && backlight.alpha == 0, "glow fades with the content");
    v.contentAlpha = 1;
    v.alpha = 0;
    check(backlight.alpha == 0, "backlight hides with the island");
    v.alpha = 1;
    v.glowBorder = NO;
    v.glowBacklight = NO;
    [v layoutIfNeeded];
    check(glow.alpha == 0 && backlight.alpha == 0 && CGRectEqualToRect(ring.frame, CGRectInset(v.bounds, 0.5, 0.5)), "turning glow off restores the ring");

    // ---- 通知入场只有一遍，开始前不可见 ----
    UIView *iconView = [v valueForKey:@"iconView"];
    v.state = IKStateNotif;
    [v layoutIfNeeded];
    [v playNotifEntranceAfter:0.12];
    CAAnimation *pop = [iconView.layer animationForKey:@"notificationEntrance"], *fade = [iconView.layer animationForKey:@"notificationEntranceFade"];
    check([pop isKindOfClass:CASpringAnimation.class] && [pop.fillMode isEqual:kCAFillModeBackwards] && [fade.fillMode isEqual:kCAFillModeBackwards],
          "notification icon springs in and stays invisible until its start");
    check([((CABasicAnimation *)pop).fromValue doubleValue] < 0.6 && [((CABasicAnimation *)fade).fromValue doubleValue] == 0,
          "icon starts small and transparent");
    check([row1.layer animationForKey:@"notificationEntrance"] && [row2.layer animationForKey:@"notificationEntranceFade"] &&
          [row2.layer animationForKey:@"notificationEntrance"].beginTime > [row1.layer animationForKey:@"notificationEntrance"].beginTime,
          "notification text slides in staggered");
    // ---- 贴合原生岛（0.6.9）：原生岛 177.67 × 36.67，胶囊四周各外扩 4.5，开孔上沿在 4.5、下沿在 41.17 ----
    CGFloat fitW = 177.67 + 9, fitBand = 4.5 + 36.67, fitSide = (fitW - 126) / 2;
    IKIslandView *f = [[IKIslandView alloc] initWithFrame:CGRectMake(0, 0, fitW, 36.67 + 9)];
    f.coversCutout = YES;
    f.cutoutWidth = 126;
    f.fitInset = 4.5;
    f.cutoutBand = fitBand;
    f.state = IKStateMusicCompact;
    [f layoutIfNeeded];
    UIView *fBars = [f valueForKey:@"barsView"], *fRing = [f valueForKey:@"ringHolder"], *fRow = [f valueForKey:@"row1"], *fDot = [f valueForKey:@"recordDot"];
    check(!f.cover.hidden && !fBars.hidden, "fitted compact still shows cover and bars in the narrow sides");
    check(CGRectGetMinX(f.cover.frame) >= 3 && CGRectGetMaxX(f.cover.frame) <= fitSide - 3 &&
          CGRectGetMinX(fBars.frame) >= fitW - fitSide + 3 && CGRectGetMaxX(fBars.frame) <= fitW - 3,
          "fitted cover and bars stay out of the cutout and off the rim");
    check(near(CGRectGetMidY(f.cover.frame), (36.67 + 9) / 2, 0.01) && near(CGRectGetMidY(fBars.frame), (36.67 + 9) / 2, 0.01) &&
          near(f.layer.cornerRadius, (36.67 + 9) / 2, 0.01), "fitted compact is a pill centred on the native row");
    check(!fRing.hidden, "fitted keeps the progress ring while the glow border is off");
    f.glowBorder = YES;
    [f setNeedsLayout];
    [f layoutIfNeeded];
    check(fRing.hidden, "fitted with the glow border hides the progress ring that would sit on the native outline");
    f.glowBorder = NO;
    f.frame = CGRectMake(0, 0, fitW, fitBand + 22);
    f.state = IKStateLyricHang;
    f.lyricLines = 1;
    [f setLyric:@"贴合时的一行歌词" title:@"歌名" lineDuration:8 elapsed:1 playing:NO];
    [f layoutIfNeeded];
    check(!fRow.hidden && CGRectGetMinY(fRow.frame) >= fitBand + 2.9 && CGRectGetMaxY(fRow.frame) <= f.bounds.size.height - 2 &&
          near(CGRectGetMidX(fRow.frame), fitW / 2, 0.01), "fitted hang puts the lyric below the native outline, centred");
    check(near(CGRectGetMidY(f.cover.frame), (4.5 + fitBand) / 2, 0.01) && CGRectGetMaxY(f.cover.frame) <= fitBand - 3 &&
          near(f.layer.cornerRadius, (fitBand + 4.5) / 2, 0.01), "fitted hang keeps cover on the native row and corners concentric with it");
    f.recording = YES;
    [f layoutIfNeeded];
    check(fBars.hidden && !fDot.hidden && near(CGRectGetMidX(fDot.frame), CGRectGetMidX(fBars.frame), 0.01) &&
          [f recordDotHit:CGPointMake(CGRectGetMidX(fDot.frame) + 10, CGRectGetMidY(fDot.frame))] && ![f recordDotHit:CGPointMake(14, 60)],
          "fitted while recording: the red dot replaces the bars and can be hit");
    f.recording = NO;
    check(![f recordDotHit:CGPointMake(CGRectGetMidX(fDot.frame), CGRectGetMidY(fDot.frame))], "no dot target when not recording");
    f.frame = CGRectMake(0, 0, 154, fitBand + 22);
    [f layoutIfNeeded];
    check(!fRow.hidden && CGRectGetMaxY(fRow.frame) <= f.bounds.size.height - 2,
          "a narrow fitted island still has room for the complete lyric below the cutout");
    CGRect calibratedCutout = CGRectMake(55, 2, 126, 35);
    CGRect nativePill = CGRectMake(16, 13, 177.67, 38);
    CGRect shell = CGRectInset(nativePill, -4.5, -4.5);
    CGFloat bottom = IKHangCutoutBottom(calibratedCutout, nativePill);
    f.cutoutBand = bottom - CGRectGetMinY(shell);
    shell.size.height = f.cutoutBand + 22;
    f.frame = shell;
    [f layoutIfNeeded];
    check(bottom == CGRectGetMaxY(nativePill) && !fRow.hidden &&
          CGRectGetMinY(shell) + CGRectGetMinY(fRow.frame) >= CGRectGetMaxY(nativePill) + 2.9,
          "fitted lyric clears the real native outline even when its bottom is below the calibrated cutout");
    NSDictionary *geometry = [f playbackGeometryForLyricRow:1];
    check([geometry[@"fitted"] isEqual:@YES] && [geometry[@"capsule"] count] == 4 && [geometry[@"row"] count] == 4 &&
          [geometry[@"textWidth"] doubleValue] > 0, "layout report contains fitted capsule, row and measured text width");
    f.fitInset = 0;
    f.cutoutBand = 38.17;
    f.state = IKStateMusicCompact;
    f.frame = CGRectMake(0, 0, 260, 39.67);
    [f layoutIfNeeded];
    check(near(f.cover.frame.origin.x, 5, 0.01) && f.cover.bounds.size.width == 27 && !fRing.hidden && !fBars.hidden &&
          near(f.layer.cornerRadius, 39.67 / 2, 0.01), "turning fit off restores the regular compact layout");
    // ---- 逐字填色（0.7.1）：两个字，第一个唱 0–1 秒，第二个唱 2–3.5 秒，中间停住 ----
    IKIslandView *k = [[IKIslandView alloc] initWithFrame:CGRectMake(0, 0, 381, 78)];
    k.coversCutout = YES;
    k.cutoutBand = 38;
    k.cutoutWidth = 125;
    k.lyricLines = 1;
    k.state = IKStateLyric;
    k.lyricEffect = 1;
    NSArray *words = @[@{@"start":@0, @"end":@1, @"location":@0, @"length":@1}, @{@"start":@2, @"end":@3.5, @"location":@1, @"length":@1}];
    [k setLyric:@"上句" title:@"歌名" words:words lineDuration:3.5 elapsed:1.5 playing:NO];
    [k layoutIfNeeded];
    UIView *kRow = [k valueForKey:@"row1"];
    CALayer *kMask = [kRow valueForKey:@"fillMask"];
    check(kMask && near(kMask.transform.m11, 0.5, 0.06), "paused between two words: the first character is filled, the second is not");
    [k setLyric:@"上句" title:@"歌名" words:words lineDuration:3.5 elapsed:0 playing:YES];
    [k layoutIfNeeded];
    CAKeyframeAnimation *fill = (CAKeyframeAnimation *)[kMask animationForKey:@"ik.fill"];
    check(fill && CAFrameRateRangeIsEqualToRange(fill.preferredFrameRateRange, CAFrameRateRangeDefault),
          "continuous karaoke fill keeps the system frame rate");
    check([fill isKindOfClass:CAKeyframeAnimation.class] && fill.values.count == 4 && near(fill.duration, 3.5, 0.01) &&
          near([fill.keyTimes[1] doubleValue], 1 / 3.5, 0.01) && near([fill.keyTimes[2] doubleValue], 2 / 3.5, 0.01) &&
          near([fill.values[1] doubleValue], 0.5, 0.06) && near([fill.values[2] doubleValue], 0.5, 0.06) && [fill.values[3] doubleValue] == 1,
          "playing: the fill follows each character's time and holds between them");
    [kMask removeAnimationForKey:@"ik.fill"];
    [k setLyric:@"上句" title:@"歌名" words:words lineDuration:3.5 elapsed:0.05 playing:YES];
    check([kMask animationForKey:@"ik.fill"] && [[[k playbackGeometryForLyricRow:1] objectForKey:@"lyricTiming"] isEqual:@"word"],
          "the next sample restores a lost fill animation at the word clock");
    [k setLyric:@"上句" title:@"歌名" words:words lineDuration:3.5 elapsed:2.75 playing:YES];
    [k layoutIfNeeded];
    fill = (CAKeyframeAnimation *)[kMask animationForKey:@"ik.fill"];
    check(fill.values.count == 2 && near([fill.values[0] doubleValue], 0.75, 0.06) && near(fill.duration, 0.75, 0.01), "resuming inside the second character continues from there");
    NSArray *overlap = @[@{@"start":@0, @"end":@1, @"location":@0, @"length":@1},
                         @{@"start":@1, @"end":@3.5, @"location":@1, @"length":@1}];
    [k setLyric:@"上句" title:@"歌名" words:overlap lineDuration:2 elapsed:1.5 playing:NO];
    check(near(kMask.transform.m11, 0.60, 0.04), "at 2.5 seconds the overlapping word is only 20 percent filled");
    [k setLyric:@"上句" title:@"歌名" words:overlap lineDuration:2 elapsed:1.5 playing:YES];
    fill = (CAKeyframeAnimation *)[kMask animationForKey:@"ik.fill"];
    check(near(fill.duration, 0.5, 0.01) && near([fill.values.lastObject doubleValue], 0.70, 0.04),
          "the animation stops at the next line without accelerating the outgoing word");
    [k invalidateLyricProgress];
    [k setLyric:@"上句" title:@"歌名" words:overlap lineDuration:2 elapsed:1.6 playing:YES];
    fill = (CAKeyframeAnimation *)[kMask animationForKey:@"ik.fill"];
    check(fill && near(fill.duration, 0.4, 0.02), "a 0.1 second manual adjustment rephases the active animation");
    NSArray *partial = @[@{@"start":@0, @"end":@1, @"location":@0, @"length":@1}];
    [k setLyric:@"上句" title:@"歌名" words:partial lineDuration:3.5 elapsed:2 playing:NO];
    check(near(kMask.transform.m11, 0.5, 0.06), "missing word times must not fabricate a sweep over the suffix");
    [k setLyric:@"上，！ " title:@"歌名" words:partial lineDuration:3.5 elapsed:1 playing:NO];
    check(near(kMask.transform.m11, 1, 0.01), "untimed punctuation and whitespace tail finishes with the last timed word");
    [k setLyric:@"上，句 " title:@"歌名" words:partial lineDuration:3.5 elapsed:2 playing:NO];
    check(kMask.transform.m11 < 0.6, "a tail containing sung text still holds without invented timing");
    [k setLyric:@"上句" title:@"歌名" words:@[] lineDuration:3.5 elapsed:2 playing:NO];
    check(kMask.transform.m11 < 0.01, "explicit unknown word timing stays unfilled");
    check([[[k playbackGeometryForLyricRow:1] objectForKey:@"lyricTiming"] isEqual:@"wordUnknown"],
          "diagnostics distinguish missing word times from line timing");
    [k setLyric:@"上句" title:@"歌名" lineDuration:3.5 elapsed:0 playing:YES];
    [k layoutIfNeeded];
    fill = (CAKeyframeAnimation *)[kMask animationForKey:@"ik.fill"];
    check(fill.values.count == 2 && [fill.values[0] doubleValue] <= 0.001 && [fill.values[1] doubleValue] == 1 && near(fill.duration, 3.5, 0.01),
          "without character times the fill is one straight line");
    check([[[k playbackGeometryForLyricRow:1] objectForKey:@"lyricTiming"] isEqual:@"line"], "identify line-timed fill");
    [k setLyric:@"上句" title:@"歌名" lineDuration:0 elapsed:0 playing:YES];
    check([[[k playbackGeometryForLyricRow:1] objectForKey:@"lyricTiming"] isEqual:@"currentOnly"] &&
          ![kMask animationForKey:@"ik.fill"], "untimed current text has no fabricated word progress");
    // ---- 横屏时飞过屏幕的消息（0.7.11）----
    UIView *portraitContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 430, 932)];
    IKFlyByStage *stage = [IKFlyByStage new];
    [portraitContainer addSubview:stage];
    [stage layoutInContainer:portraitContainer orientation:UIInterfaceOrientationLandscapeRight];
    check(near(stage.bounds.size.width, 932, 0.01) && near(stage.bounds.size.height, 430, 0.01) && near(stage.center.x, 215, 0.01) &&
          near(stage.center.y, 466, 0.01) && near(atan2(stage.transform.b, stage.transform.a), M_PI_2, 1e-6),
          "a container that stayed portrait gets a stage rotated to landscape");
    [stage layoutInContainer:portraitContainer orientation:UIInterfaceOrientationLandscapeLeft];
    check(near(atan2(stage.transform.b, stage.transform.a), -M_PI_2, 1e-6), "landscape left rotates the other way");
    UIView *landscapeContainer = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 932, 430)];
    IKFlyByStage *flat = [IKFlyByStage new];
    [landscapeContainer addSubview:flat];
    [flat layoutInContainer:landscapeContainer orientation:UIInterfaceOrientationLandscapeRight];
    check(CGAffineTransformIsIdentity(flat.transform) && near(flat.bounds.size.width, 932, 0.01), "a container that already rotated is used as is");
    IKFlyByItem *(^banner)(BOOL) = ^IKFlyByItem *(BOOL wait) {
        return [flat flyIcon:nil round:NO title:@"Sender" message:@"Message" titleColor:nil messageColor:nil
                    duration:7 awaitingPortrait:wait];
    };
    IKFlyByItem *held = banner(YES);
    IKFlyByItem *ready = banner(NO);
    check(held.pending && !ready.pending && ready.superview == flat, "a ready newcomer uses a free lane beside a waiting portrait");
    IKFlyByItem *earlyPortrait = banner(YES);
    [flat updateIcon:[UIImage systemImageNamed:@"person.fill"] round:YES forItem:earlyPortrait];
    check(held.pending && !earlyPortrait.pending && earlyPortrait.superview == flat,
          "a later queued portrait can take off when its own image arrives");
    IKFlyByItem *thirdReady = banner(NO);
    IKFlyByItem *fourthReady = banner(NO);
    check(!thirdReady.pending && fourthReady.pending, "an eligible item still observes lane spacing");
    [ready setValue:@0 forKey:@"clearsLaneAt"];
    [flat pumpAt:CACurrentMediaTime()];
    check(held.pending && !fourthReady.pending && fourthReady.lane == ready.lane, "a released lane selects the oldest eligible item");
    CFTimeInterval due = [[held valueForKey:@"portraitDeadline"] doubleValue];
    [thirdReady setValue:@(due) forKey:@"clearsLaneAt"];
    [flat pumpAt:due];
    check(!held.pending && held.lane == thirdReady.lane, "the original waiting portrait becomes eligible at its own deadline");
    [flat removeAllItems];
    IKFlyByItem *oldestPortrait = banner(YES);
    for (int i = 0; i < 6; i++) banner(YES);
    check(!oldestPortrait.pending && oldestPortrait.superview == flat && flat.droppedCount == 0 &&
          [[flat valueForKey:@"waiting"] count] == 6, "use a spare lane before evicting a waiting portrait at capacity");
    [flat removeAllItems];
    for (int i = 0; i < 3; i++) banner(NO);
    CFTimeInterval laneOpens = CACurrentMediaTime() + 0.2;
    for (IKFlyByItem *item in [flat valueForKey:@"items"]) [item setValue:@(laneOpens) forKey:@"clearsLaneAt"];
    IKFlyByItem *head = banner(YES);
    IKFlyByItem *following = banner(NO);
    check(head.pending && following.pending && near([[flat valueForKey:@"scheduledPumpTime"] doubleValue], laneOpens, 0.01),
          "an eligible arrival moves the wake-up to the earliest lane opening");
    [flat pumpAt:laneOpens];
    check(head.pending && !following.pending, "the earlier wake-up serves the ready banner");
    [flat removeAllItems];
    CAGradientLayer *edge = (CAGradientLayer *)stage.layer.mask;
    check(!stage.userInteractionEnabled && [edge isKindOfClass:CAGradientLayer.class] && edge.locations.count == 4 &&
          near(edge.frame.size.width, 932, 0.01) && near(edge.startPoint.y, edge.endPoint.y, 1e-6),
          "the stage ignores touches and fades towards both sides");
    IKFlyByItem *first = [stage flyIcon:nil round:YES title:@"小明" message:@"今晚一起吃饭吗？" titleColor:nil messageColor:nil duration:7];
    CABasicAnimation *flying = (CABasicAnimation *)[first.layer animationForKey:@"ik.fly"];
    // 最宽的那种横幅 7 秒飞过整个屏幕，所有横幅都用这个速度
    CGFloat fw = first.bounds.size.width, widest = MIN(932 * 0.62, 460), speed = (932 + widest) / 7;
    check(first.superview == stage && first.lane == 0 && first.isLive && !first.pending && near(first.bounds.size.height, 38, 0.01) &&
          fw > 80 && fw < widest && !first.userInteractionEnabled, "one message is a short pill in the first lane");
    check([flying isKindOfClass:CABasicAnimation.class] && near([flying.fromValue doubleValue], 932 + fw / 2, 0.01) &&
          near([flying.toValue doubleValue], -fw / 2, 0.01) && near(first.center.x, -fw / 2, 0.01),
          "it flies from beyond the right edge to beyond the left edge");
    NSString *longText = [@"" stringByPaddingToLength:200 withString:@"很长的一条消息" startingAtIndex:0];
    IKFlyByItem *second = [stage flyIcon:nil round:NO title:@"小红" message:[longText stringByAppendingString:@"\n第二行"] titleColor:nil messageColor:nil duration:7];
    CABasicAnimation *flyingWide = (CABasicAnimation *)[second.layer animationForKey:@"ik.fly"];
    check(second.lane == 1 && near(second.center.y - first.center.y, 46, 0.01) && near(second.bounds.size.width, widest, 0.5),
          "a message arriving while the first is still entering takes the next lane, and long text is capped");
    check(near((932 + fw) / flying.duration, speed, 0.01) && near((932 + second.bounds.size.width) / flyingWide.duration, speed, 0.01) &&
          flying.duration < flyingWide.duration && near(flyingWide.duration, 7, 0.01),
          "every banner moves at the same speed, so a wide one cannot catch a narrow one ahead of it");
    UIView *firstIcon = [first valueForKey:@"iconView"], *secondIcon = [second valueForKey:@"iconView"];
    UILabel *secondMessage = [second valueForKey:@"messageLabel"];
    check(near(firstIcon.layer.cornerRadius, 14, 0.01) && near(secondIcon.layer.cornerRadius, 7, 0.01), "sender avatars are round, app icons are rounded squares");
    check(CGRectGetMaxX(secondMessage.frame) <= second.bounds.size.width - 13.9 && ![secondMessage.text containsString:@"\n"],
          "long text stays inside the pill on one line");
    [second setIcon:[UIImage new] round:YES];
    check(near(secondIcon.layer.cornerRadius, 14, 0.01), "a late avatar replaces the icon in flight");
    // 三行都占着：第四条排队，不挤进别人的行；排队的最多 6 条，再多就丢掉排得最久的
    IKFlyByItem *third = [stage flyIcon:nil round:NO title:@"三" message:@"第三条" titleColor:nil messageColor:nil duration:7];
    IKFlyByItem *fourth = [stage flyIcon:nil round:NO title:@"四" message:@"第四条" titleColor:nil messageColor:nil duration:7];
    check(third.lane == 2 && fourth.pending && fourth.lane == -1 && !fourth.superview && fourth.isLive && ![fourth.layer animationForKey:@"ik.fly"],
          "with all three lanes busy the next banner waits instead of overlapping one");
    [fourth setIcon:[UIImage new] round:YES];
    check(near(((UIView *)[fourth valueForKey:@"iconView"]).layer.cornerRadius, 14, 0.01), "a waiting banner still takes a late avatar");
    NSMutableArray<IKFlyByItem *> *queued = [NSMutableArray array];
    for (int i = 0; i < 6; i++)
        [queued addObject:[stage flyIcon:nil round:NO title:@"排队" message:[NSString stringWithFormat:@"第 %d 条", i + 5] titleColor:nil messageColor:nil duration:3]];
    NSArray *waiting = [stage valueForKey:@"waiting"];
    check(waiting.count == 6 && !fourth.isLive && stage.droppedCount == 1 && waiting.firstObject == queued[0] && queued[5].pending,
          "the queue is bounded: the one that waited longest is dropped");
    [stage pumpAt:CACurrentMediaTime() + 60];
    waiting = [stage valueForKey:@"waiting"];
    CABasicAnimation *flyingQueued = (CABasicAnimation *)[queued[0].layer animationForKey:@"ik.fly"];
    check(waiting.count == 3 && queued[0].lane == 0 && queued[1].lane == 1 && queued[2].lane == 2 && !queued[0].pending && queued[3].pending &&
          queued[0].superview == stage, "when lanes free up the waiting banners take off in order, one per lane");
    check(near((932 + queued[0].bounds.size.width) / flyingQueued.duration, speed, 0.01),
          "banners that waited keep the shared speed even if the requested duration changed meanwhile");
    [stage removeAllItems];
    check(stage.subviews.count == 0 && !first.superview && ![first.layer animationForKey:@"ik.fly"] && !queued[5].isLive &&
          [[stage valueForKey:@"waiting"] count] == 0, "removing clears flying and waiting banners");

    // ---- 审查 #289：清空后旧的定时任务作废；新来的先让排队的占空行；排队的起飞、每条的结束都有回调 ----
    NSMutableArray<IKFlyByItem *> *endedItems = [NSMutableArray array], *launchedFromQueue = [NSMutableArray array];
    stage.itemEnded = ^(IKFlyByItem *item) { [endedItems addObject:item]; };
    stage.queuedItemLaunched = ^(IKFlyByItem *item) { [launchedFromQueue addObject:item]; };
    NSMutableArray<IKFlyByItem *> *batchOne = [NSMutableArray array];
    for (int i = 0; i < 5; i++)
        [batchOne addObject:[stage flyIcon:nil round:NO title:@"批次一" message:longText titleColor:nil messageColor:nil duration:12]];
    check(batchOne[3].pending && batchOne[4].pending && [[stage valueForKey:@"scheduledPumpTime"] doubleValue],
          "two banners wait and a wake-up is scheduled for them");
    NSUInteger generation = [[stage valueForKey:@"pumpGeneration"] unsignedIntegerValue];
    [stage removeAllItems];
    check(![[stage valueForKey:@"scheduledPumpTime"] doubleValue] && [[stage valueForKey:@"pumpGeneration"] unsignedIntegerValue] == generation + 1 &&
          endedItems.count == 5, "clearing cancels the stale wake-up and reports each banner as ended once");
    [endedItems removeAllObjects];
    NSMutableArray<IKFlyByItem *> *batchTwo = [NSMutableArray array];
    for (int i = 0; i < 5; i++)
        [batchTwo addObject:[stage flyIcon:nil round:NO title:@"批次二" message:@"短" titleColor:nil messageColor:nil duration:5]];
    check(batchTwo[3].pending && [[stage valueForKey:@"scheduledPumpTime"] doubleValue] && launchedFromQueue.count == 0,
          "the new batch gets its own wake-up instead of waiting behind the cancelled one");
    // 三行都已经空出来了（把在飞的三条标成尾巴早已进场），这时又来一条
    for (int i = 0; i < 3; i++) [batchTwo[i] setValue:@0 forKey:@"clearsLaneAt"];
    IKFlyByItem *newcomer = [stage flyIcon:nil round:NO title:@"新来的" message:@"短" titleColor:nil messageColor:nil duration:5];
    check(!batchTwo[3].pending && batchTwo[3].lane == 0 && !batchTwo[4].pending && batchTwo[4].lane == 1 && !newcomer.pending && newcomer.lane == 2,
          "banners already waiting take the free lanes first and the newcomer takes what is left");
    check(launchedFromQueue.count == 2 && launchedFromQueue[0] == batchTwo[3] && launchedFromQueue[1] == batchTwo[4],
          "only banners that had waited report a take-off from the queue");
    NSMutableArray<IKFlyByItem *> *overflow = [NSMutableArray array];
    for (int i = 0; i < 7; i++)
        [overflow addObject:[stage flyIcon:nil round:NO title:@"溢出" message:@"短" titleColor:nil messageColor:nil duration:5]];
    check(endedItems.count == 1 && endedItems[0] == overflow[0] && !overflow[0].isLive && overflow[6].pending,
          "a banner dropped from a full queue is reported as ended");
    [stage removeAllItems];
    check(endedItems.count == 1 + 6 + 6, "clearing reports the six flying and six waiting banners");
    stage.itemEnded = nil;
    stage.queuedItemLaunched = nil;

    // ---- 审查 #292：不改状态、不手动发事件，让定时任务真的到期 ----
    IKFlyByStage *live = [IKFlyByStage new];
    [portraitContainer addSubview:live];
    [live layoutInContainer:portraitContainer orientation:UIInterfaceOrientationLandscapeRight];
    __block NSUInteger endedCount = 0, queueLaunches = 0;
    live.itemEnded = ^(IKFlyByItem *item) { endedCount++; };
    live.queuedItemLaunched = ^(IKFlyByItem *item) { queueLaunches++; };
    // 第一批用最快的速度（约 0.7 秒后有空行），三条在飞、一条排队，随即清空；它留下的定时任务还在路上
    for (int i = 0; i < 4; i++) [live flyIcon:nil round:NO title:@"第一批" message:longText titleColor:nil messageColor:nil duration:2];
    [live removeAllItems];
    check(endedCount == 4, "clearing reports the first batch as ended");
    // 第二批很慢（空行要等 4 秒多）：第一批的任务到期时这里没有空行，也不该被它动到
    NSMutableArray<IKFlyByItem *> *slow = [NSMutableArray array];
    for (int i = 0; i < 4; i++) [slow addObject:[live flyIcon:nil round:NO title:@"第二批" message:longText titleColor:nil messageColor:nil duration:12]];
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.2, false);
    check([[live valueForKey:@"stalePumpsIgnored"] unsignedIntegerValue] == 1 && slow[3].pending && queueLaunches == 0 &&
          [[live valueForKey:@"scheduledPumpTime"] doubleValue], "the cancelled wake-up comes due and exits without touching the new batch");
    [live removeAllItems];
    endedCount = 0;
    // 一条短横幅自己飞完：从舞台上拿掉，只报一次结束
    IKFlyByItem *quick = [live flyIcon:nil round:NO title:@"快" message:@"短" titleColor:nil messageColor:nil duration:2];
    CABasicAnimation *quickFly = (CABasicAnimation *)[quick.layer animationForKey:@"ik.fly"];
    check(quickFly.beginTime > 0 && fabs([quick.layer convertTime:CACurrentMediaTime() fromLayer:nil] - quickFly.beginTime) < 0.1,
          "the flight is anchored to the same instant the lane timing uses");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, quickFly.duration + 0.6, false);
    check(endedCount == 1 && !quick.superview && !quick.isLive && [[live valueForKey:@"items"] count] == 0,
          "a banner that flies to the end is removed and reported as ended exactly once");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.3, false);
    check(endedCount == 1, "no second end event follows");
    // 排队的那条等到空行后自己起飞（等的是真的定时任务）
    NSMutableArray<IKFlyByItem *> *timed = [NSMutableArray array];
    for (int i = 0; i < 4; i++) [timed addObject:[live flyIcon:nil round:NO title:@"到点" message:longText titleColor:nil messageColor:nil duration:2]];
    check(timed[3].pending && queueLaunches == 0, "the fourth waits for a lane");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.1, false);
    // 这个舞台不在窗口里，跑过一轮事件循环后图层上的动画对象就取不到了；起飞的时刻从放行时刻反推
    // （放行时刻 = 起飞时刻 + 自己的宽度加间隔 ÷ 速度）
    CGFloat timedSpeed = [[live valueForKey:@"speed"] doubleValue];
    CFTimeInterval tookOffAt = [[timed[3] valueForKey:@"clearsLaneAt"] doubleValue] - (timed[3].bounds.size.width + 36) / timedSpeed;
    check(queueLaunches == 1 && !timed[3].pending && timed[3].lane == 0 && timed[3].superview == live &&
          [[live valueForKey:@"waiting"] count] == 0 && ![[live valueForKey:@"scheduledPumpTime"] doubleValue],
          "when its lane frees up the waiting banner takes off on its own");
    // 它起飞的时刻不早于前一条的尾巴进场并留出间隔的时刻，也不是提前算好的将来时刻
    check(tookOffAt >= [[timed[0] valueForKey:@"clearsLaneAt"] doubleValue] - 0.001 && tookOffAt <= CACurrentMediaTime(),
          "it does not start before the banner ahead has cleared the lane");
    // 第二批留下的那个定时任务（按 4 秒多算的）也在这期间到期了：同样只是退出
    check([[live valueForKey:@"stalePumpsIgnored"] unsignedIntegerValue] == 2, "the second cancelled wake-up also just exits");
    [live removeAllItems];
    // 一批里起飞的几条：动画的起点就是算放行时间用的那个时刻；回调等整批都起飞了才来
    NSMutableArray<IKFlyByItem *> *batch = [NSMutableArray array];
    for (int i = 0; i < 6; i++) [batch addObject:[live flyIcon:nil round:NO title:@"一批" message:longText titleColor:nil messageColor:nil duration:7]];
    __block NSUInteger airborneAtFirstCallback = NSNotFound;
    live.queuedItemLaunched = ^(IKFlyByItem *item) {
        if (airborneAtFirstCallback == NSNotFound) airborneAtFirstCallback = !batch[3].pending + !batch[4].pending + !batch[5].pending;
    };
    CFTimeInterval pumpTime = CACurrentMediaTime() + 30;
    CGFloat batchSpeed = [[live valueForKey:@"speed"] doubleValue];
    [live pumpAt:pumpTime];
    BOOL anchored = YES;
    for (int i = 3; i < 6; i++) {
        CABasicAnimation *batchFly = (CABasicAnimation *)[batch[i].layer animationForKey:@"ik.fly"];
        CFTimeInterval clears = [[batch[i] valueForKey:@"clearsLaneAt"] doubleValue];
        anchored = anchored && batchFly && fabs(batchFly.beginTime - [batch[i].layer convertTime:pumpTime fromLayer:nil]) < 1e-6 &&
                   fabs(clears - pumpTime - (batch[i].bounds.size.width + 36) / batchSpeed) < 1e-6;
    }
    check(anchored && batch[3].lane == 0 && batch[4].lane == 1 && batch[5].lane == 2,
          "every banner of a batch starts its flight at the instant its lane timing is counted from");
    check(airborneAtFirstCallback == 3, "take-off callbacks run after the whole batch is airborne, not between take-offs");
    [live removeAllItems];

    // ---- 审查 #300：清理按动画起点算；飞完的横幅不再算在场；新来的那条先起飞、再回调 ----
    NSMutableArray<IKFlyByItem *> *endedLate = [NSMutableArray array];
    live.itemEnded = ^(IKFlyByItem *item) { [endedLate addObject:item]; };
    live.queuedItemLaunched = nil;
    // 三条在飞、一条排队；把三行标成已经空出来，再用 1 秒前的时刻让排队的起飞：
    // 相当于取了时刻之后主线程被拖了 1 秒才提交动画
    NSMutableArray<IKFlyByItem *> *late = [NSMutableArray array];
    for (int i = 0; i < 4; i++) [late addObject:[live flyIcon:nil round:NO title:@"迟" message:longText titleColor:nil messageColor:nil duration:2]];
    for (int i = 0; i < 3; i++) [late[i] setValue:@0 forKey:@"clearsLaneAt"];
    CFTimeInterval stamped = CACurrentMediaTime() - 1.0;
    [live pumpAt:stamped];
    NSTimeInterval lateDuration = ((CABasicAnimation *)[late[3].layer animationForKey:@"ik.fly"]).duration;
    check(!late[3].pending && near(lateDuration, 2, 0.01) && near([[late[3] valueForKey:@"endsAt"] doubleValue], stamped + lateDuration, 1e-6) &&
          late[3].isLive, "a banner committed late still ends when its flight ends, counted from the stamped instant");
    // 它的飞行在 1 秒后结束、1.2 秒后清理；另外三条是现在起飞的，要到 2.2 秒后。等 1.6 秒：只有它结束了
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1.6, false);
    check(endedLate.count == 1 && endedLate.firstObject == late[3] && !late[3].superview && late[0].superview == live,
          "it is cleaned up at the end of its own flight, not a whole flight after the late commit");
    [live removeAllItems];
    [endedLate removeAllObjects];
    // 时刻取得比整个飞行时间还早：横幅挂上舞台时就已经算飞完了，不再算在场，随后马上被清理
    NSMutableArray<IKFlyByItem *> *over = [NSMutableArray array];
    for (int i = 0; i < 4; i++) [over addObject:[live flyIcon:nil round:NO title:@"过" message:longText titleColor:nil messageColor:nil duration:2]];
    for (int i = 0; i < 3; i++) [over[i] setValue:@0 forKey:@"clearsLaneAt"];
    [live pumpAt:CACurrentMediaTime() - 5];
    check(over[3].superview == live && !over[3].isLive && over[0].isLive,
          "a banner whose flight time is over no longer counts as on stage, even before it is cleaned up");
    CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.2, false);
    check(endedLate.count == 1 && endedLate.firstObject == over[3] && !over[3].superview, "and it is cleaned up right away, reported once");
    [live removeAllItems];
    [endedLate removeAllObjects];
    // 新消息到的时候有两条在排队、三行都空着：两条排队的和新来的都起飞之后，才轮到排队那两条的回调
    NSMutableArray<IKFlyByItem *> *ahead = [NSMutableArray array];
    for (int i = 0; i < 5; i++) [ahead addObject:[live flyIcon:nil round:NO title:@"先" message:@"短" titleColor:nil messageColor:nil duration:7]];
    for (int i = 0; i < 3; i++) [ahead[i] setValue:@0 forKey:@"clearsLaneAt"];
    __block NSUInteger onStageAtFirstCallback = NSNotFound, callbacks = 0;
    __weak IKFlyByStage *weakLive = live;
    live.queuedItemLaunched = ^(IKFlyByItem *item) {
        callbacks++;
        if (onStageAtFirstCallback == NSNotFound) onStageAtFirstCallback = [[weakLive valueForKey:@"items"] count];
    };
    IKFlyByItem *lastIn = [live flyIcon:nil round:NO title:@"后" message:@"短" titleColor:nil messageColor:nil duration:7];
    check(callbacks == 2 && onStageAtFirstCallback == 6 && !lastIn.pending && lastIn.lane == 2 && ahead[3].lane == 0 && ahead[4].lane == 1,
          "the newcomer takes off before the queue's take-off callbacks run");
    [live removeAllItems];
    live.itemEnded = nil;
    live.queuedItemLaunched = nil;

    // ---- 用户 #305：飞过时的动画（彗星 / 纸飞机 / 跳跳）----
    IKFlyByStage *fun = [IKFlyByStage new];
    [portraitContainer addSubview:fun];
    [fun layoutInContainer:portraitContainer orientation:UIInterfaceOrientationLandscapeRight];
    check(fun.style == IKFlyStylePlain, "a stage starts with the plain style");
    // 审查 #313：认不出的样式值按简洁处理，不带装饰也不带小动作
    fun.style = (IKFlyStyle)9;
    IKFlyByItem *unknown = [fun flyIcon:nil round:NO title:@"未知" message:@"样式" titleColor:nil messageColor:nil duration:7];
    check(fun.style == IKFlyStylePlain && unknown.style == IKFlyStylePlain && unknown.layer.sublayers.count == 3 &&
          ![((UIView *)[unknown valueForKey:@"iconView"]).layer animationForKey:@"ik.pop"], "an unknown style value falls back to plain");
    fun.style = (IKFlyStyle)-1;
    check(fun.style == IKFlyStylePlain, "so does a negative one");
    [fun removeAllItems];
    CGFloat funSpeed = (932 + widest) / 7;
    UIColor *orange = [UIColor colorWithRed:1 green:0.5 blue:0 alpha:1], *green = [UIColor colorWithRed:0 green:0.8 blue:0.2 alpha:1];
    // 彗星：光尾和星屑在身后，飞到光尾也出了屏幕才算完，同一行多等一条光尾的长度
    fun.style = IKFlyStyleComet;
    CFTimeInterval cometStart = CACurrentMediaTime();
    IKFlyByItem *comet = [fun flyIcon:nil round:NO title:@"彗星" message:@"带光尾" titleColor:orange messageColor:nil duration:7];
    CABasicAnimation *cometFly = (CABasicAnimation *)[comet.layer animationForKey:@"ik.fly"];
    CGFloat cw = comet.bounds.size.width, cometTrail = [[comet valueForKey:@"trail"] doubleValue];
    CAGradientLayer *tail = [comet valueForKey:@"tailLayer"];
    CAAnimation *flutter = [tail animationForKey:@"ik.flutter"];
    check(flutter && CAFrameRateRangeIsEqualToRange(flutter.preferredFrameRateRange, CAFrameRateRangeDefault),
          "continuous flight decoration leaves pacing to Core Animation");
    CAEmitterLayer *sparks = [comet valueForKey:@"sparkLayer"];
    check(comet.style == IKFlyStyleComet && [[comet valueForKey:@"lead"] doubleValue] == 0 && cometTrail >= 84 && tail.superlayer == comet.layer &&
          sparks.superlayer == comet.layer && CGRectGetMaxX(tail.frame) > cw + 80 && CGRectGetMinX(tail.frame) < cw &&
          sparks.emitterPosition.x >= cw && sparks.emitterCells.count == 1 && sparks.emitterCells.firstObject.contents,
          "a comet banner carries a tail and sparks behind it");
    check(near([cometFly.fromValue doubleValue], 932 + cw / 2, 0.01) && near([cometFly.toValue doubleValue], -cw / 2 - cometTrail, 0.01) &&
          near((932 + cw + cometTrail) / cometFly.duration, funSpeed, 0.01), "it keeps the shared speed and flies until its tail has left the screen");
    check(near([[comet valueForKey:@"clearsLaneAt"] doubleValue] - cometStart, (cw + cometTrail + 36) / funSpeed, 0.05),
          "its lane is held until the tail is in as well, plus the gap");
    check(CGColorEqualToColor((__bridge CGColorRef)tail.colors.firstObject, [orange colorWithAlphaComponent:0.85].CGColor) &&
          CGColorEqualToColor(comet.layer.shadowColor, orange.CGColor) && comet.layer.shadowOpacity > 0.3, "without a tint the glow takes the title colour");
    comet.tint = green;
    check(CGColorEqualToColor((__bridge CGColorRef)tail.colors.firstObject, [green colorWithAlphaComponent:0.85].CGColor) &&
          CGColorEqualToColor(comet.layer.shadowColor, green.CGColor) && sparks.emitterCells.firstObject.color, "a tint recolours the glow, the tail and the sparks");
    CALayer *cometIcon = ((UIView *)[comet valueForKey:@"iconView"]).layer;
    CAKeyframeAnimation *cometPop = (CAKeyframeAnimation *)[cometIcon animationForKey:@"ik.pop"];
    check(cometPop && cometPop.preferredFrameRateRange.preferred == IKMotionFrameRate(UIScreen.mainScreen.maximumFramesPerSecond, NSProcessInfo.processInfo.thermalState).preferred,
          "the same banner requests the thermal-aware rate for its entrance");
    check([tail animationForKey:@"ik.flutter"] && cometPop && cometPop.beginTime > cometFly.beginTime && cometPop.beginTime < cometFly.beginTime + cometFly.duration,
          "the tail flutters and the icon pops once it has come into view");
    // 纸飞机：飞机和线在前面，所以起点更靠右；横幅和飞机各自起伏，幅度小于行距
    fun.style = IKFlyStylePlane;
    IKFlyByItem *towed = [fun flyIcon:nil round:NO title:@"纸飞机" message:@"牵着横幅" titleColor:nil messageColor:nil duration:7];
    CABasicAnimation *towedFly = (CABasicAnimation *)[towed.layer animationForKey:@"ik.fly"];
    CGFloat tw = towed.bounds.size.width, towedLead = [[towed valueForKey:@"lead"] doubleValue];
    CALayer *paper = [towed valueForKey:@"planeLayer"];
    CAShapeLayer *rope = [towed valueForKey:@"ropeLayer"];
    check(towed.style == IKFlyStylePlane && towed.lane == 1 && towedLead >= 46 && [[towed valueForKey:@"trail"] doubleValue] == 0 &&
          paper.superlayer == towed.layer && CGRectGetMaxX(paper.frame) <= -19 && CGRectGetMinX(paper.frame) >= -towedLead && paper.sublayers.count == 2 &&
          rope.superlayer == towed.layer && CGRectGetMinX(CGPathGetBoundingBox(rope.path)) < CGRectGetMaxX(paper.frame) && CGRectGetMaxX(CGPathGetBoundingBox(rope.path)) >= 0,
          "a paper plane flies ahead of the banner and a line ties them together");
    check(near([towedFly.fromValue doubleValue], 932 + tw / 2 + towedLead, 0.01) && near([towedFly.toValue doubleValue], -tw / 2, 0.01) &&
          near((932 + tw + towedLead) / towedFly.duration, funSpeed, 0.01), "the plane starts beyond the right edge too, at the shared speed");
    CABasicAnimation *bob = (CABasicAnimation *)[towed.layer animationForKey:@"ik.bob"], *planeBob = (CABasicAnimation *)[paper animationForKey:@"ik.bob"];
    check(bob.autoreverses && bob.repeatCount > 1e6 && fabs([bob.fromValue doubleValue]) <= 2 && fabs([bob.toValue doubleValue]) <= 2 &&
          planeBob && [paper animationForKey:@"ik.tilt"] && [rope animationForKey:@"ik.rope"] && near(bob.beginTime, towedFly.beginTime, 1e-6),
          "banner and plane bob gently, well inside the gap between lanes, and the line follows the plane");
    // 跳跳：跳的高度小于行距；节拍对着同一个时钟
    fun.style = IKFlyStyleBounce;
    IKFlyByItem *hopper = [fun flyIcon:nil round:NO title:@"跳跳" message:@"一路小跳" titleColor:nil messageColor:nil duration:7];
    CAKeyframeAnimation *hop = (CAKeyframeAnimation *)[hopper.layer animationForKey:@"ik.hop.transform.translation.y"];
    CAKeyframeAnimation *squash = (CAKeyframeAnimation *)[hopper.layer animationForKey:@"ik.hop.transform.scale.y"];
    double highest = 0, flattest = 1;
    for (NSNumber *value in hop.values) highest = MIN(highest, value.doubleValue);
    for (NSNumber *value in squash.values) flattest = MIN(flattest, value.doubleValue);
    CALayer *hopperIcon = ((UIView *)[hopper valueForKey:@"iconView"]).layer;
    check(hopper.style == IKFlyStyleBounce && hopper.lane == 2 && [[hopper valueForKey:@"lead"] doubleValue] == 0 && [[hopper valueForKey:@"trail"] doubleValue] == 0 &&
          hop.repeatCount > 1e6 && highest < -3 && highest > -8 && flattest < 0.95 && flattest > 0.8 &&
          [hopper.layer animationForKey:@"ik.hop.transform.scale.x"] && [hopperIcon animationForKey:@"ik.wiggle"],
          "a bouncing banner hops less than the gap between lanes, squashes when it lands and its icon wiggles");
    CABasicAnimation *hopperFly = (CABasicAnimation *)[hopper.layer animationForKey:@"ik.fly"];
    check(near([hopperFly.fromValue doubleValue], 932 + hopper.bounds.size.width / 2, 0.01) && [hopperFly.timingFunction isEqual:cometFly.timingFunction] &&
          near((932 + hopper.bounds.size.width) / hopperFly.duration, funSpeed, 0.01), "the hop rides on the same straight flight");
    // 第四条排队；样式换回简洁后新来的没有任何装饰，在场的三条不受影响
    fun.style = IKFlyStylePlain;
    IKFlyByItem *plainLater = [fun flyIcon:nil round:NO title:@"简洁" message:@"排队" titleColor:nil messageColor:nil duration:7];
    check(plainLater.pending && plainLater.style == IKFlyStylePlain && plainLater.layer.sublayers.count == 3 && comet.style == IKFlyStyleComet &&
          towed.style == IKFlyStylePlane, "the style applies to banners that arrive afterwards only");
    // 彗星那一行放行的那一刻让排队的起飞：它的前端刚到右边缘，彗星的光尾末端离它正好一个间隔
    CFTimeInterval cometClears = [[comet valueForKey:@"clearsLaneAt"] doubleValue];
    [fun pumpAt:cometClears];
    CABasicAnimation *laterFly = (CABasicAnimation *)[plainLater.layer animationForKey:@"ik.fly"];
    double cometTailEnd = [cometFly.fromValue doubleValue] - funSpeed * (cometClears - cometStart) + cw / 2 + cometTrail;
    double laterFront = [laterFly.fromValue doubleValue] - plainLater.bounds.size.width / 2;
    check(plainLater.lane == 0 && ![plainLater.layer animationForKey:@"ik.bob"] && ![((UIView *)[plainLater valueForKey:@"iconView"]).layer animationForKey:@"ik.pop"] &&
          near(laterFront, 932, 0.01) && near(laterFront - cometTailEnd, 36, 2.5), "the next banner in a comet's lane keeps the gap behind the tail");
    [fun removeAllItems];
    // 两条不同时刻起飞的跳跳，起跳的时刻差整数个节拍
    fun.style = IKFlyStyleBounce;
    NSMutableArray<IKFlyByItem *> *chorus = [NSMutableArray array];
    for (int i = 0; i < 4; i++) [chorus addObject:[fun flyIcon:nil round:NO title:@"合" message:@"跳" titleColor:nil messageColor:nil duration:7]];
    for (int i = 0; i < 3; i++) [chorus[i] setValue:@0 forKey:@"clearsLaneAt"];
    [fun pumpAt:CACurrentMediaTime() + 0.37];
    double beatA = ((CAAnimation *)[chorus[0].layer animationForKey:@"ik.hop.transform.translation.y"]).beginTime;
    double beatB = ((CAAnimation *)[chorus[3].layer animationForKey:@"ik.hop.transform.translation.y"]).beginTime;
    double beats = (beatB - beatA) / hop.duration;
    check(!chorus[3].pending && fabs(beats - round(beats)) < 1e-6, "banners that took off at different moments hop on the same beat");
    [fun removeAllItems];
    fun.style = IKFlyStyleEcho;
    IKFlyByItem *echo = [fun flyIcon:nil round:NO title:@"声波" message:@"现在出发" titleColor:nil messageColor:nil duration:7];
    CAShapeLayer *arc = [echo valueForKey:@"echoArc"];
    CAReplicatorLayer *waves = (CAReplicatorLayer *)arc.superlayer;
    CABasicAnimation *flight = (CABasicAnimation *)[echo.layer animationForKey:@"ik.fly"];
    check([waves isKindOfClass:CAReplicatorLayer.class] && waves.instanceCount == 3 &&
          waves.instanceDelay > 0 && [arc animationForKey:@"ik.echo"], "launch three staggered sound waves");
    check(waves.masksToBounds && near(CGRectGetMinX(waves.frame), echo.bounds.size.width, 0.01) &&
          near(-[flight.toValue doubleValue] - echo.bounds.size.width / 2, waves.bounds.size.width, 0.01),
          "reserve the entire clipped wave trail through the end of the flight");
    CFTimeInterval endsAt = [[echo valueForKey:@"endsAt"] doubleValue];
    fun.liquidGlass = YES;
    IKGlassSurface *bannerGlass = [echo valueForKey:@"glassSurface"];
    [bannerGlass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    check([bannerGlass.materialStatus isEqual:@"staticBanner"] && ![bannerGlass valueForKey:@"native"] &&
          ![bannerGlass valueForKey:@"lens"], "the masked flying stage uses no live backdrop");
    fun.glassTintPercent = 36;
    check(bannerGlass.tintPercent == 36, "update a flying item without rebuilding it");
    check([echo.subviews.firstObject isKindOfClass:IKGlassSurface.class] && echo.live &&
          [[echo valueForKey:@"endsAt"] doubleValue] == endsAt && [arc animationForKey:@"ik.echo"],
          "switch an in-flight banner to glass without interrupting its flight or sound waves");
    IKFlyByItem *queuedEcho = nil;
    for (int i = 0; i < 3; i++) queuedEcho = [fun flyIcon:nil round:NO title:@"排队" message:nil titleColor:nil messageColor:nil duration:7];
    check(queuedEcho.pending && ![queuedEcho valueForKey:@"glassSurface"], "a queued message retains no idle backdrop");
    [fun pumpAt:[[echo valueForKey:@"clearsLaneAt"] doubleValue] + 0.01];
    check(!queuedEcho.pending && [queuedEcho.subviews.firstObject isKindOfClass:IKGlassSurface.class], "apply the active material on takeoff");
    fun.liquidGlass = NO;
    check(![echo valueForKey:@"glassSurface"] && ![queuedEcho valueForKey:@"glassSurface"], "restore both classic banners in place");
    [fun removeAllItems];
    fun.style = IKFlyStyleRandom;
    IKFlyStyle previous = IKFlyStylePlain;
    for (int i = 0; i < 16; i++) {
        IKFlyByItem *item = [fun flyIcon:nil round:NO title:nil message:@"随机" titleColor:nil messageColor:nil duration:7];
        check(item.style != previous && item.style != IKFlyStyleRandom && item.style != IKFlyStylePlain,
              "random chooses a concrete decoration and never repeats it consecutively");
        previous = item.style;
        [fun removeAllItems];
    }

    UIView *parent = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 390, 844)];
    IKIslandView *island = [[IKIslandView alloc] initWithFrame:CGRectMake(45, 10, 300, 76)];
    [parent addSubview:island];
    UIView *foreground = [island valueForKey:@"content"];
    check(![island valueForKey:@"glassSurface"] && [island.backgroundColor isEqual:UIColor.blackColor],
          "classic appearance starts with a black shell and no live backdrop");
    island.liquidGlass = YES;
    island.coversCutout = YES;
    island.nativeIslandFrame = CGRectMake(120, 14, 150, 36);
    [island layoutIfNeeded];
    IKGlassSurface *glass = [island valueForKey:@"glassSurface"];
    UIView *occluder = [island valueForKey:@"nativeCover"];
    check(occluder.hidden && CGColorGetAlpha((occluder.backgroundColor ?: UIColor.clearColor).CGColor) == 0 &&
          !CGRectIsEmpty(glass.nativeCapsule), "the physical cutout has a sampling exclusion without a painted black pill");
    island.hasNativeActivity = YES;
    [island layoutIfNeeded];
#if __has_include("YcLDD-Swift.h")
    UITextField *shield = (id)occluder.subviews.firstObject;
    if (shield) {
        check([shield isKindOfClass:UITextField.class] && shield.secureTextEntry &&
              CGRectEqualToRect(shield.frame, occluder.bounds) && ![foreground isDescendantOfView:shield],
              "secure capture covers only the active system activity backing");
        printf("Capture shield: secure field installed over the activity only\n");
    } else {
        check(occluder.backgroundColor == nil && !occluder.subviews.count, "an unsupported canvas leaves the backing transparent");
        printf("Capture shield: transparent fallback on this host\n");
    }
#endif
    check(glass && !glass.userInteractionEnabled && !island.opaque && CGRectEqualToRect(glass.frame, island.bounds) &&
          [island.subviews indexOfObject:glass] < [island.subviews indexOfObject:foreground],
          "glass occupies only the shell below the original sharp content");
    check([island.subviews indexOfObject:occluder] > [island.subviews indexOfObject:glass] &&
          [island.subviews indexOfObject:occluder] < [island.subviews indexOfObject:foreground] &&
          CGRectEqualToRect(glass.nativeCapsule, occluder.frame), "native black cover over glass, content over the cover");
    check(!occluder.hidden && CGRectEqualToRect([island convertRect:occluder.frame toView:parent], island.nativeIslandFrame),
          "cover the system activity in the original coordinate space");
    [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [glass layoutIfNeeded];
    BOOL native = [glass nativeEffect] != nil;
    check([glass.materialStatus isEqual:native ? @"nativeClear" : @"displacementConfigured"], "select the system material when available");
    printf("System material selected: %s\n", glass.materialStatus.UTF8String);
    if (native) {
        UIVisualEffectView *original = [glass valueForKey:@"native"];
        CAShapeLayer *mask = (id)original.maskView.layer;
        check(mask && !glass.layer.mask &&
              !CGPathContainsPoint(mask.path, NULL, CGPointMake(150, 4), true) &&
              CGPathContainsPoint(mask.path, NULL, CGPointMake(32, 4), true),
              "only the native effect view receives its exclusion mask");
        [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
        [glass layoutIfNeeded];
        check(original && original == [glass valueForKey:@"native"] && [glass.materialStatus isEqual:@"nativeClear"],
              "keep the installed native material at serious temperature");
        [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateCritical];
        [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateSerious];
        [glass layoutIfNeeded];
        check([[glass valueForKey:@"native"] isKindOfClass:UIVisualEffectView.class] &&
              ![glass valueForKey:@"resample"], "recover directly into native glass while still serious");
        [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
        IKGlassOptics adjusted = glass.optics;
        adjusted.thickness = 10;
        glass.optics = adjusted;
        [glass layoutIfNeeded];
        check(![glass valueForKey:@"native"], "a custom thickness selects the adjustable material");
        IKGlassOptics reset = IKDefaultGlassOptics();
        reset.dispersion = -0.0;
        glass.optics = reset;
        [glass layoutIfNeeded];
        check([[glass valueForKey:@"native"] isKindOfClass:UIVisualEffectView.class],
              "restoring numeric defaults returns to the native material including signed zero");
    }
    verifyContinuousBackdrop();
    verifyNativeSamplingExclusion();
    IKLegacyGlass *legacy = [[IKLegacyGlass alloc] initWithFrame:CGRectMake(0, 0, 240, 60)];
    [legacy updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [legacy layoutIfNeeded];
    IKGlassOptics dispersedMap = legacy.optics;
    dispersedMap.dispersion = 1;
    legacy.optics = dispersedMap;
    [legacy layoutIfNeeded];
    NSArray *mapFilters = [[legacy valueForKey:@"lens"] layer].filters;
    check(mapFilters.count == 2 && [mapFilters[1] valueForKey:@"inputMaskImage"] == installedMap(legacy),
          "channel separation uses the edge displacement map with a neutral centre");
    legacy.optics = IKDefaultGlassOptics();
    [legacy layoutIfNeeded];
    verifyMovingLight(legacy);
    verifyOpticalResponse(legacy);
    verifyBevelLight(legacy);
    verifyStripeRefraction(legacy, YES);
    id map = installedMap(legacy);
    [legacy setNeedsLayout]; [legacy layoutIfNeeded];
    check(map == installedMap(legacy), "reuse the map at an unchanged size");
    __block NSUInteger materialChanges = 0;
    id observer = [NSNotificationCenter.defaultCenter addObserverForName:IKGlassMaterialDidChange object:legacy queue:nil
                                                              usingBlock:^(NSNotification *note) { materialChanges++; }];
    UIView *carrier = [legacy valueForKey:@"lens"];
    check([carrier isKindOfClass:HUDBackdropView.class] && carrier.layer.filters.count == 1,
          "install displacement on the live sampling layer itself");
    legacy.geometryTransition = YES;
    legacy.frame = CGRectMake(0, 0, 220, 50);
    [legacy layoutIfNeeded];
    CGImageRef movingMap = (__bridge CGImageRef)installedMap(legacy);
    check(!carrier.hidden && movingMap && map != installedMap(legacy) &&
          CGImageGetWidth(movingMap) == 220 && CGImageGetHeight(movingMap) == 50 &&
          CGRectEqualToRect(carrier.frame, legacy.bounds), "moving displacement uses a field sized for the current shell");
    map = installedMap(legacy);
    legacy.refractionWidth = 10;
    [legacy layoutIfNeeded];
    check(!carrier.hidden && map != installedMap(legacy),
          "apply the slider even before an interrupted resize completes");
    legacy.geometryTransition = NO;
    [legacy layoutIfNeeded];
    [legacy ripple];
    CAKeyframeAnimation *wave = (id)[legacy.layer animationForKey:@"ik.glass.ripple"];
    if (wave) check(wave.preferredFrameRateRange.preferred == IKMotionFrameRate(UIScreen.mainScreen.maximumFramesPerSecond, NSProcessInfo.processInfo.thermalState).preferred,
                    "the installed ripple animation carries the display rate preference");
    BOOL insideShell = YES;
    CGFloat minX = 1, minY = 1;
    for (NSValue *value in wave.values) {
        CATransform3D scale = value.CATransform3DValue;
        CGFloat insetX = (1 - scale.m11) * legacy.bounds.size.width / 2;
        CGFloat insetY = (1 - scale.m22) * legacy.bounds.size.height / 2;
        insideShell &= insetX >= 0 && insetY >= 0 && insetX <= 2.5 && insetY <= 2.5;
        minX = MIN(minX, scale.m11);
        minY = MIN(minY, scale.m22);
    }
    check(UIAccessibilityIsReduceMotionEnabled() ? wave == nil :
          (insideShell && minX < 1 && minY < 1 && wave.duration < 1 &&
           CATransform3DIsIdentity([wave.values.firstObject CATransform3DValue]) &&
           CATransform3DIsIdentity([wave.values.lastObject CATransform3DValue])),
          "both oscillating edges stay within 2.5 points of the foreground and settle at identity");
    [legacy stopGeometryAnimations];
    check(![legacy.layer animationForKey:@"ik.glass.ripple"], "a cancelled transition releases its spring");
    check(materialChanges == 0, "resizing the active filter emits no material change events");
    [NSNotificationCenter.defaultCenter removeObserver:observer];
    verifyStripeRefraction(legacy, NO);
    UIView *settingsPreview = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 480, 160)];
    [settingsPreview addSubview:legacy];
    legacy.refractionWidth = 8;
    legacy.refractionWidth = 2;
    [legacy layoutIfNeeded];
    check(![legacy.layer animationForKey:@"ik.glass.ripple"],
          "changing the preview band updates optics without shaking");
    verifyStripeRefraction(legacy, NO);
    legacy.frame = CGRectMake(0, 0, 300, 90);
    legacy.refractionWidth = 20;
    [legacy layoutIfNeeded];
    check(legacy.refractionWidth == 20, "wider shells accept a 20 pt refraction band");
    verifyStripeRefraction(legacy, NO);
    legacy.refractionWidth = 6;
    legacy.tintPercent = 50;
    UIView *tintView = [legacy valueForKey:@"tint"];
    check(near(CGColorGetAlpha(tintView.backgroundColor.CGColor), 0.5, 0.001),
          "the chosen tint is applied above the lens");
    legacy.frame = CGRectMake(0, 0, 460, 40);
    [legacy layoutIfNeeded];
    verifyStripeRefraction(legacy, NO);
    legacy.frame = CGRectMake(0, 0, 36, 36);
    [legacy layoutIfNeeded];
    verifyStripeRefraction(legacy, NO);
    [legacy updateLensForReducedTransparency:YES thermalState:NSProcessInfoThermalStateNominal];
    check(![legacy valueForKey:@"lens"] && [legacy.materialStatus isEqual:@"reduced"], "release filter backing for solid mode");
    [legacy updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [legacy layoutIfNeeded];
    check([legacy.materialStatus isEqual:@"displacementConfigured"], "rebuild the displacement map after accessibility mode clears");
    island.glowBorder = YES;
    island.glowBacklight = YES;
    [island layoutIfNeeded];
    check([[island valueForKey:@"glowBorderView"] alpha] == 0 && [[island valueForKey:@"backlightBreather"] layer].mask,
          "keep the coloured outline and the backlight out of the glass centre");
    CALayer *haloMask = [[island valueForKey:@"backlightBreather"] layer].mask;
    check(haloMask.actions[@"path"] == NSNull.null && haloMask.actions[@"position"] == NSNull.null &&
          haloMask.actions[@"bounds"] == NSNull.null, "disable implicit motion on the halo cutout");
    UILabel *glassLabel = [island valueForKey:@"appLabel"];
    check(!glassLabel.layer.shadowOpacity &&
          !foreground.layer.shadowOpacity, "app name stays free of dark backing");
    island.lyricLines = 2;
    [island setNotifTitle:@"Sender" message:@"Message"];
    UILabel *title = [island valueForKeyPath:@"row1.baseLabel"];
    UILabel *lyric = [island valueForKeyPath:@"row2.baseLabel"];
    UILabel *highlight = [island valueForKeyPath:@"row2.topLabel"];
    check(!title.layer.shadowOpacity && !lyric.layer.shadowOpacity, "notification rows also stay free of shadow");
    [island setLyric:@"Line" title:@"Song" lineDuration:3 elapsed:1 playing:YES];
    [island setLyric:@"Next" title:@"Song" lineDuration:3 elapsed:0 playing:YES];
    UILabel *departing = [island valueForKeyPath:@"row2.ghost"];
    check(!title.layer.shadowOpacity && !lyric.layer.shadowOpacity && !highlight.layer.shadowOpacity &&
          !departing.layer.shadowOpacity, "remove shadows from both music rows, karaoke and outgoing text");
    UIView *songRow = [island valueForKey:@"row1"];
    songRow.frame = CGRectMake(0, 0, 200, 24);
    [songRow layoutIfNeeded];
    check(songRow.subviews.count == 1 && songRow.subviews.firstObject == [songRow valueForKey:@"track"] &&
          CGColorGetAlpha((title.backgroundColor ?: UIColor.clearColor).CGColor) == 0,
          "music text and its row have no backing plate");
    [island setNotifTitle:@"Next sender" message:@"Message"];
    [island setTitle:@"Song" subtitle:@"Artist" playing:YES];
    check(!title.layer.shadowOpacity && !lyric.layer.shadowOpacity, "plain music metadata also clears notification shadows");
    island.pressed = YES;
    check(CGAffineTransformIsIdentity(foreground.transform), "pressing glass keeps the text at its original size");
    island.pressed = NO;
    [island beginFollowingShell];
    check(glass.geometryTransition, "the production resize entry starts the material transition");
    [island stopAnimations];
    check(!glass.geometryTransition, "interrupting a resize restores the material");
    island.outlineOnly = YES;
    [island layoutIfNeeded];
    check(glass.hidden && occluder.hidden, "calibration shows only the outline in glass mode");
    island.nativeIslandFrame = CGRectZero;
    island.outlineOnly = NO;
    island.bounds = CGRectMake(0, 0, 120, 30);
    [island layoutIfNeeded];
    check(!glass.hidden && occluder.hidden && near(glass.layer.cornerRadius, 15, 0.01) &&
          CGRectEqualToRect(glass.frame, island.bounds), "the hanging glass fits a compact shell without covering the system island");
    [glass updateLensForReducedTransparency:YES thermalState:NSProcessInfoThermalStateNominal];
    check([glass.materialStatus isEqual:@"reduced"] && ![glass valueForKey:@"lens"] && ![glass valueForKey:@"native"] && CGColorGetAlpha(glass.backgroundColor.CGColor) == 1,
          "Reduce Transparency releases the backdrop and uses a solid surface");
    [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateCritical];
    check([glass.materialStatus isEqual:@"thermal"] && ![glass valueForKey:@"lens"] && ![glass valueForKey:@"native"] && CGColorGetAlpha(glass.backgroundColor.CGColor) < 1,
          "thermal pressure leaves thin glass without live sampling");
    [glass updateLensForReducedTransparency:NO thermalState:NSProcessInfoThermalStateNominal];
    [glass layoutIfNeeded];
    check([glass.materialStatus isEqual:native ? @"nativeClear" : @"displacementConfigured"], "the lens returns when thermal pressure clears");
    island.liquidGlass = NO;
    check(!glass.superview && !occluder.superview && [island valueForKey:@"content"] == foreground &&
          [island.backgroundColor isEqual:UIColor.blackColor], "switching back releases the material and keeps content intact");
    NSLog(@"UIKit layout: %lu checks passed", (unsigned long)checks);
    return 0;
} }
