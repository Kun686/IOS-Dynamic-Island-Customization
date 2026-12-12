//
//  HUDBackdropView.mm
//  TrollSpeed
//

#import "HUDBackdropView.h"
#import "IKFrameRate.h"
#import "../headers/CAFilter.h"

#if __has_include(<UIKit/UIGlassEffect.h>)
#import <UIKit/UIGlassEffect.h>
#endif

@implementation HUDBackdropView
+ (Class)layerClass { return NSClassFromString(@"CABackdropLayer") ?: CALayer.class; }
@end

// Trace a ray through a rounded bevel. The edge has the largest surface
// normal angle; it becomes flat at the inner boundary. Distances are in pt.
static CGFloat IKBevelSlope(IKGlassOptics optics) {
    // Smoothly cover the full thickness range, keeping the calibrated 65°
    // contact angle at the default and reaching 82° at maximum thickness.
    CGFloat maxThickness = IKMaximumGlassOptics().thickness;
    CGFloat pivot = IKDefaultGlassOptics().thickness / maxThickness;
    CGFloat shape = pivot * (82.0 - 65.0) / (65.0 * (1 - pivot));
    CGFloat t = optics.thickness / maxThickness;
    CGFloat angle = 82 * t / (shape + (1 - shape) * t);
    return sin(angle * M_PI / 180);
}

static CGFloat IKRayOffset(CGFloat depth, CGFloat band, IKGlassOptics optics) {
    if (band <= 0) return 0;
    CGFloat normal = asin((1 - depth) * IKBevelSlope(optics));
    CGFloat bent = normal - asin(sin(normal) / optics.refractiveIndex);
    CGFloat travel = optics.thickness * tan(bent) * optics.strength;
    return band * tanh(travel / band);
}

// Stretch the middle texel along each straight side. The corners and the
// fade keep their calibrated width without rasterizing a screen-sized mask.
static CGImageRef IKCreateBevelMask(CGFloat radius, CGFloat band, IKGlassOptics optics, BOOL lighting) {
    size_t half = (size_t)ceil(MAX(radius, band));
    if (half > 2048 || !half) return NULL;
    size_t side = 2 * half + 1;
    CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, 0, NULL, kCGImageAlphaOnly);
    if (!ctx) return NULL;
    uint8_t *bytes = (uint8_t *)CGBitmapContextGetData(ctx);
    size_t stride = CGBitmapContextGetBytesPerRow(ctx);
    CGFloat slope = IKBevelSlope(optics);
    CGFloat f0 = pow((optics.refractiveIndex - 1) / (optics.refractiveIndex + 1), 2);
    for (size_t y = 0; y < side; ++y) for (size_t x = 0; x < side; ++x) {
        CGFloat qx = fabs((double)x - half) - (side / 2.0 - radius);
        CGFloat qy = fabs((double)y - half) - (side / 2.0 - radius);
        CGFloat depth = radius - hypot(MAX(qx, 0), MAX(qy, 0)) - MIN(MAX(qx, qy), 0);
        CGFloat t = MIN(1, MAX(0, depth / band));
        CGFloat weight = 1 - t * t * (3 - 2 * t);
        // The sample mask itself must be transparent outside the rounded rim.
        // Its corner pixels are also consumed directly by the backdrop compositor.
        if (!lighting) weight *= MIN(1, MAX(0, depth + 0.5));
        if (lighting && weight > 0) {
            CGFloat nx = MAX(qx, 0), ny = MAX(qy, 0), length = hypot(nx, ny);
            CGFloat sinTheta = (1 - t) * slope, cosTheta = sqrt(1 - sinTheta * sinTheta);
            nx = copysign(length ? nx / length : qx > qy, (double)x - half) * sinTheta;
            ny = copysign(length ? ny / length : qy >= qx, (double)y - half) * sinTheta;
            // Fixed softbox above and to the left. Schlick reflectance and a
            // specular lobe follow the same rounded normal as the refracted ray.
            CGFloat fresnel = f0 + (1 - f0) * pow(1 - cosTheta, 5);
            CGFloat specular = pow(MAX(0, -0.36 * nx - 0.48 * ny + 0.8 * cosTheta), 12);
            CGFloat opposite = MAX(0, 0.6 * nx + 0.8 * ny);
            CGFloat intensity = (8 * fresnel * (0.3 + 2 * specular) +
                                 0.8 * (optics.refractiveIndex - 1) * opposite) * MIN(1, optics.thickness);
            weight *= intensity / (1 + intensity);
            if (optics.refractiveIndex == 1) weight = 0;
        }
        bytes[y * stride + x] = (uint8_t)lround(255 * weight);
    }
    CGImageRef image = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return image;
}

// Both nine-slice images use the same displayed radius and stretch a single
// centre texel. Replacing an image must not introduce a second animation.
static BOOL IKSetBevelImage(CALayer *layer, CGFloat radius, CGFloat band, IKGlassOptics optics, BOOL lighting) {
    CGImageRef image = IKCreateBevelMask(radius, band, optics, lighting);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (image) {
        CGFloat side = CGImageGetWidth(image);
        layer.contentsCenter = CGRectMake((side - 1) / (2 * side), (side - 1) / (2 * side), 1 / side, 1 / side);
    }
    BOOL installed = image != NULL;
    layer.contents = (__bridge id)image;
    if (lighting) layer.borderWidth = installed ? 0 : 0.75;
    [CATransaction commit];
    if (image) CGImageRelease(image);
    return installed;
}

static CGPoint IKGlassSample(CGPoint point, CGSize size, CGFloat radius, CGFloat band, const CGFloat *offsets) {
    CGFloat dx = point.x - size.width / 2, dy = point.y - size.height / 2;
    CGFloat qx = fabs(dx) - (size.width / 2 - radius);
    CGFloat qy = fabs(dy) - (size.height / 2 - radius);
    CGFloat x = MAX(qx, 0), y = MAX(qy, 0), length = hypot(x, y);
    CGFloat depth = radius - (length + MIN(MAX(qx, qy), 0));
    if (depth >= band) return point;
    CGFloat t = MAX(depth / band, 0);
    CGFloat u = t * 64;
    NSUInteger i = MIN((NSUInteger)u, (NSUInteger)63);
    CGFloat delta = band * (offsets[i] + (u - i) * (offsets[i + 1] - offsets[i]));
    CGFloat nx = length > 0 ? x / length : (qx > qy ? 1 : 0);
    CGFloat ny = length > 0 ? y / length : (qx > qy ? 0 : 1);
    // Convex water-drop profile: the rim shows a point toward the inside
    // of the drop. The sampled position converges to the output position.
    return CGPointMake(point.x - copysign(nx, dx) * delta, point.y - copysign(ny, dy) * delta);
}

// The backdrop compositor owns the live input. The image we supply contains
// only an RG displacement field; it can be rebuilt without reading the screen.
static CGImageRef IKCreateDisplacementMap(CGSize size, CGFloat scale, CGFloat radius, CGFloat band, IKGlassOptics optics) {
    size_t width = (size_t)ceil(size.width * scale), height = (size_t)ceil(size.height * scale);
    if (!width || !height || width > 4096 || height > 4096 || width * height > 1500000) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
                                              (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGFloat offsets[65];
    for (int i = 0; i <= 64; ++i) offsets[i] = IKRayOffset(i / 64.0, band, optics) / band;
    uint8_t *pixels = (uint8_t *)CGBitmapContextGetData(ctx);
    for (size_t y = 0; y < height; y++) {
        CGFloat py = (y + 0.5) * size.height / height;
        for (size_t x = 0; x < width; x++) {
            CGFloat px = (x + 0.5) * size.width / width;
            CGPoint uv = IKGlassSample(CGPointMake(px, py), size, radius, band, offsets);
            *pixels++ = (uint8_t)lround(128 + 127 * (uv.x - px) / band);
            *pixels++ = (uint8_t)lround(128 + 127 * (uv.y - py) / band);
            *pixels++ = 128;
            *pixels++ = 255;
        }
    }
    CGImageRef map = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return map;
}

NSNotificationName const IKGlassMaterialDidChange = @"IKGlassMaterialDidChange";

@interface IKGlassHighlight : UIView
@end
@implementation IKGlassHighlight
+ (Class)layerClass { return CAGradientLayer.class; }
@end

// Keep the calibrated silhouette; only its visible part changes as the system
// capsule moves through it. CALayer does not support nested mask layers.
@interface IKSamplingMask : CAShapeLayer
@property (nonatomic, strong) UIBezierPath *boundary;
@property (nonatomic, readonly) BOOL subtractionFailed;
- (void)exclude:(CGRect)hole radius:(CGSize)radius;
@end

@implementation IKSamplingMask {
    CGRect _lastHole;
    CGSize _lastRadius;
    BOOL _dirty;
}
- (void)setBoundary:(UIBezierPath *)boundary {
    _boundary = boundary;
    _dirty = YES;
}
- (CGPathRef)newVisiblePathOutside:(CGPathRef)capsule CF_RETURNS_RETAINED {
    if (@available(iOS 16.0, *))
        return CGPathCreateCopyBySubtractingPath(self.boundary.CGPath, capsule, true);
    return NULL;
}
- (void)exclude:(CGRect)hole radius:(CGSize)radius {
    if (!_dirty && CGRectEqualToRect(hole, _lastHole) && CGSizeEqualToSize(radius, _lastRadius)) return;
    _dirty = NO;
    _lastHole = hole;
    _lastRadius = radius;
    _subtractionFailed = NO;
    if (CGRectIsEmpty(hole)) {
        self.path = self.boundary.CGPath;
    } else {
        CGPathRef capsule = CGPathCreateWithRoundedRect(hole, radius.width, radius.height, NULL);
        CGPathRef visible = capsule ? [self newVisiblePathOutside:capsule] : NULL;
        _subtractionFailed = visible == NULL;
        self.path = visible;
        if (visible) CGPathRelease(visible);
        if (capsule) CGPathRelease(capsule);
    }
}
@end

@interface IKGlassEffectMask : UIView
@end
@implementation IKGlassEffectMask
+ (Class)layerClass { return CAShapeLayer.class; }
@end

@implementation IKGlassSurface {
    HUDBackdropView *_lens;
    CAFilter *_displacement;
    HUDBackdropView *_resample;
    UIView *_sampleEnvelope;
    CALayer *_edgeFade;
    CGFloat _fadeRadius, _fadeWidth, _resampleColorDistance, _lastFringe, _lightRadius, _lightWidth;
    BOOL _chromaticActive, _reduced;
    CGFloat _mapScale;
    UIVisualEffectView *_native;
    IKGlassEffectMask *_nativeMask;
    CGRect _solidMaskBounds, _solidMaskHole;
    CGFloat _solidMaskRadius;
    BOOL _maskFailed;
    UIView *_tint;
    IKGlassHighlight *_highlight;
    UIView *_edge;
    CGSize _mapSize;
    CGFloat _opticalRadius;
    BOOL _staticMaterial;
    NSString *_reportedReason;
}
@synthesize fallbackReason = _fallbackReason;

- (NSString *)fallbackReason {
    return _maskFailed ? @"maskSubtract" : _fallbackReason;
}

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithFrame:frame staticMaterial:NO];
}

- (instancetype)initWithFrame:(CGRect)frame staticMaterial:(BOOL)staticMaterial {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.opaque = NO;
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _cornerLimit = CGFLOAT_MAX;
        _opticalRadius = -1;
        _lastFringe = -1;
        _staticMaterial = staticMaterial;
        _tintPercent = staticMaterial ? 55 : 3;
        _optics = IKDefaultGlassOptics();
        _tint = [UIView new];
        [self addSubview:_tint];
        _highlight = [IKGlassHighlight new];
        CAGradientLayer *light = (CAGradientLayer *)_highlight.layer;
        UIColor *clear = [UIColor colorWithWhite:1 alpha:0];
        light.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.20].CGColor, (id)clear.CGColor,
                         (id)clear.CGColor, (id)[UIColor colorWithWhite:1 alpha:0.08].CGColor];
        light.locations = @[@0, @0.35, @0.70, @1];
        _edge = [UIView new];
        _edge.layer.cornerCurve = kCACornerCurveContinuous;
        _edge.layer.borderColor = UIColor.blackColor.CGColor;
        _edge.layer.borderWidth = 0.75;
        _highlight.maskView = _edge;
        [self addSubview:_highlight];
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(environmentChanged:) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(environmentChanged:) name:NSProcessInfoThermalStateDidChangeNotification object:nil];
        [self environmentChanged:nil];
    }
    return self;
}

- (void)reportMaterial:(NSString *)status {
    NSString *reason = self.fallbackReason;
    BOOL sameReason = _reportedReason == reason || [_reportedReason isEqual:reason];
    if ([_materialStatus isEqual:status] && sameReason) return;
    _materialStatus = [status copy];
    _reportedReason = [reason copy];
    [NSNotificationCenter.defaultCenter postNotificationName:IKGlassMaterialDidChange object:self];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview && _materialStatus)
        [NSNotificationCenter.defaultCenter postNotificationName:IKGlassMaterialDidChange object:self];
}

- (void)environmentChanged:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self environmentChanged:nil]; });
        return;
    }
    [self updateLensForReducedTransparency:UIAccessibilityIsReduceTransparencyEnabled()
                              thermalState:NSProcessInfo.processInfo.thermalState];
}

- (UIVisualEffect *)nativeEffect {
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, macCatalyst 26.0, *))
        return [UIGlassEffect effectWithStyle:UIGlassEffectStyleClear];
#endif
    return nil;
}

- (CAFilter *)displacementFilter {
    return [CAFilter filterWithType:@"displacementMap"];
}

// A single live sample has continuous coordinates across the capsule, including
// text and straight lines crossing the former annular boundaries.
- (void)installResampleForReason:(NSString *)reason {
    _fallbackReason = reason;
    [_lens removeFromSuperview];
    _lens = nil;
    _displacement = nil;
    _mapSize = CGSizeZero;
    @try {
        CAFilter *filter = [CAFilter filterWithName:kCAFilterLanczosResize];
        if (filter && HUDBackdropView.layerClass != CALayer.class) {
            _resample = [HUDBackdropView new];
            _resample.opaque = NO;
            _resample.clipsToBounds = YES;
            _resample.layer.cornerCurve = self.layer.cornerCurve;
            _resample.layer.filters = @[filter];
            _sampleEnvelope = [UIView new];
            _sampleEnvelope.layer.mask = [IKSamplingMask layer];
            _resample.maskView = [UIView new];
            _resample.maskView.opaque = NO;
            _resample.maskView.contentScaleFactor = 1;
            _edgeFade = _resample.maskView.layer;
            _edgeFade.contentsGravity = kCAGravityResize;
            _fadeWidth = 0;
            _resampleColorDistance = -1;
            [_sampleEnvelope addSubview:_resample];
            [self insertSubview:_sampleEnvelope belowSubview:_tint];
            return;
        }
    } @catch (__unused NSException *exception) {
        [_resample removeFromSuperview];
        [_sampleEnvelope removeFromSuperview];
        _sampleEnvelope = nil;
        _edgeFade = nil;
        _resample = nil;
    }
    [self reportMaterial:@"unavailable"];
}

- (void)layoutResample:(CGRect)rect radius:(CGFloat)radius footprint:(CGFloat)footprint {
    if (!_resample) return;
    _sampleEnvelope.frame = rect;
    _resample.frame = _sampleEnvelope.bounds;
    _resample.layer.cornerRadius = radius;
    _resample.maskView.frame = _resample.bounds;
    if (CGSizeEqualToSize(_mapSize, rect.size) && _opticalRadius == radius && _edgeFade.contents) return;
    CGFloat w = rect.size.width, h = rect.size.height;
    // Calibrate both edge midpoints in points. Only the feathered rim uses
    // this affine approximation. Leave a finite source even for tiny shells.
    CGFloat offset = MIN(IKRayOffset(0, footprint, self.optics), 0.49 * MIN(w, h));
    CGFloat scaleY = h / (h - 2 * offset);
    CGFloat aspect = (w / (w - 2 * offset)) / scaleY;
    CGFloat distance = [self dispersionDistanceForFootprint:footprint];
    NSArray *installedFilters = _resample.layer.filters;
    BOOL reuseColor = distance == _resampleColorDistance &&
        installedFilters.count == (_chromaticActive ? 2 : 1);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    BOOL accepted = NO;
    @try {
        CAFilter *filter = installedFilters.firstObject;
        [filter setValue:@(scaleY) forKey:@"inputScale"];
        [filter setValue:@(aspect) forKey:@"inputAspectRatio"];
        _resample.layer.filters = reuseColor ? installedFilters : @[filter];
        CAFilter *installed = _resample.layer.filters.firstObject;
        accepted = _edgeFade.contents && fabs([[installed valueForKey:@"inputScale"] doubleValue] - scaleY) < 0.00001 &&
                   fabs([[installed valueForKey:@"inputAspectRatio"] doubleValue] - aspect) < 0.00001;
    } @catch (__unused NSException *exception) {
        accepted = NO;
    } @finally {
        [CATransaction commit];
    }
    if (accepted) {
        if (!reuseColor) {
            [self applyDispersionTo:_resample footprint:footprint];
            _resampleColorDistance = distance;
        }
        _mapSize = rect.size;
        _opticalRadius = radius;
        [self reportMaterial:_thermalState == NSProcessInfoThermalStateSerious ? @"thermalSurface" : @"surfaceResample"];
    } else {
        [_resample removeFromSuperview];
        [_sampleEnvelope removeFromSuperview];
        _sampleEnvelope = nil;
        _edgeFade = nil;
        _resample = nil;
        _fallbackReason = @"rimParameters";
        _maskFailed = NO;
        [self reportMaterial:@"unavailable"];
    }
}

- (CAFilter *)chromaticFilter:(NSString *)type {
    return [CAFilter filterWithType:type];
}

- (CGFloat)dispersionDistanceForFootprint:(CGFloat)footprint {
    return MIN(3, IKRayOffset(0, footprint, self.optics)) * self.optics.dispersion * MAX(1, self.traitCollection.displayScale);
}

// Install the color separation on the same live input. Missing or ignored
// channel offsets leave the base filter intact and use the single rim below.
- (void)applyDispersionTo:(HUDBackdropView *)view footprint:(CGFloat)footprint {
    _chromaticActive = NO;
    CAFilter *base = view.layer.filters.firstObject;
    if (!base || self.optics.dispersion <= 0) return;
    CGFloat distance = [self dispersionDistanceForFootprint:footprint];
    if (distance <= 0) return;
    if (view == _lens) {
        // The displacement field is neutral in the centre. Reuse it to
        // restrict color separation to the same curved portion of the lens.
        @try {
            CAFilter *colorMap = [self chromaticFilter:@"chromaticAberrationMap"];
            if ([colorMap.inputKeys containsObject:@"inputMaskImage"] && [colorMap.inputKeys containsObject:@"inputOffset"] &&
                [colorMap.inputKeys containsObject:@"inputAmount"]) {
                id map = [base valueForKey:@"inputMaskImage"];
                NSValue *offset = [NSValue valueWithCGPoint:CGPointMake(distance, distance)];
                [colorMap setValue:map forKey:@"inputMaskImage"];
                [colorMap setValue:offset forKey:@"inputOffset"];
                [colorMap setValue:@1 forKey:@"inputAmount"];
                view.layer.filters = @[base, colorMap];
                CAFilter *installed = view.layer.filters.lastObject;
                _chromaticActive = [installed valueForKey:@"inputMaskImage"] == map &&
                    [[installed valueForKey:@"inputOffset"] isEqual:offset] && [[installed valueForKey:@"inputAmount"] isEqual:@1];
            }
        } @catch (__unused NSException *error) {}
        if (!_chromaticActive) view.layer.filters = @[base];
        return;
    }
    @try {
        CAFilter *color = [self chromaticFilter:@"chromaticAberration"];
        if (![color.inputKeys containsObject:@"inputRedOffset"] || ![color.inputKeys containsObject:@"inputBlueOffset"]) return;
        NSValue *red = [NSValue valueWithCGPoint:CGPointMake(distance, 0)];
        NSValue *blue = [NSValue valueWithCGPoint:CGPointMake(-distance, 0)];
        [color setValue:red forKey:@"inputRedOffset"];
        [color setValue:blue forKey:@"inputBlueOffset"];
        [color setValue:[NSValue valueWithCGPoint:CGPointZero] forKey:@"inputGreenOffset"];
        view.layer.filters = @[base, color];
        CAFilter *installed = view.layer.filters.lastObject;
        _chromaticActive = [[installed valueForKey:@"inputRedOffset"] isEqual:red] &&
                           [[installed valueForKey:@"inputBlueOffset"] isEqual:blue];
    } @catch (__unused NSException *error) {}
    if (!_chromaticActive) view.layer.filters = @[base];
}

- (void)updateLensForReducedTransparency:(BOOL)reduced thermalState:(NSProcessInfoThermalState)thermal {
    _thermalState = thermal;
    _reduced = reduced;
    BOOL live = !_staticMaterial && !reduced && thermal < NSProcessInfoThermalStateCritical;
    IKGlassOptics defaults = IKDefaultGlassOptics();
    BOOL nativeAllowed = IKEqualGlassOptics(_optics, defaults);
    UIVisualEffect *effect = live && nativeAllowed && !_native ? [self nativeEffect] : nil;
    BOOL limited = live && !(nativeAllowed && _native) && !effect && thermal == NSProcessInfoThermalStateSerious;
    if (!live || (_native && !nativeAllowed) || (effect && (_lens || _resample)) || limited != [_fallbackReason isEqual:@"thermalSerious"]) {
        [_resample removeFromSuperview];
        [_sampleEnvelope removeFromSuperview];
        _sampleEnvelope = nil;
        _edgeFade = nil;
        _resample = nil;
        _maskFailed = NO;
        _fallbackReason = nil;
        [_native removeFromSuperview];
        [_lens removeFromSuperview];
        _native = nil;
        _nativeMask = nil;
        _lens = nil;
        _displacement = nil;
        _mapSize = CGSizeZero;
        _opticalRadius = -1;
    }
    if (!live) {
        if (!reduced && !_staticMaterial) _fallbackReason = @"thermalCritical";
        [self reportMaterial:reduced ? @"reduced" : (_staticMaterial ? @"staticBanner" : @"thermal")];
    } else if (limited) {
        if (!_resample) [self installResampleForReason:@"thermalSerious"];
    } else if (!_native && !_lens && !_resample) {
        _fallbackReason = nil;
        if (effect) {
            _native = [[UIVisualEffectView alloc] initWithEffect:effect];
            [self insertSubview:_native atIndex:0];
            [self reportMaterial:@"nativeClear"];
        } else {
            NSString *reason = @"mapFilter";
            @try {
                CAFilter *filter = [self displacementFilter];
                NSArray *keys = [filter respondsToSelector:@selector(inputKeys)] ? filter.inputKeys : nil;
                if (filter) reason = keys.count ? @"mapInputs" : @"mapKeysMissing";
                BOOL canApply = [keys containsObject:@"inputMaskImage"] &&
                    [keys containsObject:@"inputOffset"] && [keys containsObject:@"inputAmount"];
                if (filter && HUDBackdropView.layerClass != CALayer.class && canApply) {
                    _displacement = filter;
                    _lens = [HUDBackdropView new];
                    _lens.opaque = NO;
                    _lens.clipsToBounds = YES;
                    _lens.layer.cornerCurve = self.layer.cornerCurve;
                    _lens.layer.actions = @{@"filters":NSNull.null};
                    [self insertSubview:_lens atIndex:0];
                }
            } @catch (__unused NSException *exception) {
                reason = @"mapSetup";
                [_lens removeFromSuperview];
                _displacement = nil;
                _lens = nil;
            }
            if (!_lens) [self installResampleForReason:reason];
        }
    }
    self.backgroundColor = reduced ? [UIColor colorWithWhite:0.08 alpha:1] : UIColor.clearColor;
    _tint.backgroundColor = [UIColor colorWithWhite:0.08 alpha:self.tintPercent / 100];
    _tint.hidden = reduced;
    _highlight.hidden = reduced || _native;
    if (!live) [self.layer removeAnimationForKey:@"ik.glass.ripple"];
    [self setNeedsLayout];
}

- (void)setTintPercent:(CGFloat)tint {
    tint = isfinite(tint) ? MIN(60, MAX(0, tint)) : (_staticMaterial ? 55 : 3);
    if (_tintPercent == tint) return;
    _tintPercent = tint;
    _tint.backgroundColor = [UIColor colorWithWhite:0.08 alpha:tint / 100];
}

- (CGFloat)refractionWidth { return _optics.edgeWidth; }

- (void)setRefractionWidth:(CGFloat)width {
    IKGlassOptics value = _optics;
    value.edgeWidth = width;
    self.optics = value;
}

- (void)setOptics:(IKGlassOptics)value {
    value = IKValidatedGlassOptics(value);
    if (IKEqualGlassOptics(_optics, value)) return;
    _optics = value;
    _lightWidth = 0;
    _mapSize = CGSizeZero;
    [self updateLensForReducedTransparency:_reduced thermalState:_thermalState];
}

- (void)setNativeCapsule:(CGRect)capsule {
    if (CGRectEqualToRect(_nativeCapsule, capsule)) return;
    _nativeCapsule = capsule;
    [self setNeedsLayout];
}

- (void)layoutSamplingExclusion:(CGFloat)band {
    CGRect guard = CGRectZero;
    CGFloat guardRadius = MIN(self.nativeCapsule.size.width, self.nativeCapsule.size.height) / 2;
    if (!CGRectIsEmpty(self.nativeCapsule)) {
        // Keep the existing sampling clearance for the system capsule,
        // including the press ripple and the filter footprint.
        CGFloat inset = 1.25 * band + 4;
        // Independent x/y travel sweeps a box around the native shape.
        // Its expanded rounded rect retains the original corner radius.
        CGRect padded = CGRectInset(self.nativeCapsule, -inset, -inset);
        if (CGRectIntersectsRect(self.bounds, padded)) guard = padded;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // The envelope only excludes the native capsule. Its outer path can
    // extend past the sample; the visible rim is masked on the backdrop itself.
    BOOL failed = NO;
    if (_resample) {
        IKSamplingMask *mask = (IKSamplingMask *)_sampleEnvelope.layer.mask;
        CGRect coverage = _sampleEnvelope.bounds;
        if (self.geometryTransition) {
            // Grow the exclusion canvas in blocks. Shrinking it before a
            // running spring has finished could clip the displayed sample.
            coverage.size.width = MAX(mask.bounds.size.width, 64 * ceil(coverage.size.width / 64));
            coverage.size.height = MAX(mask.bounds.size.height, 32 * ceil(coverage.size.height / 32));
        }
        mask.anchorPoint = CGPointZero;
        mask.position = CGPointZero;
        mask.bounds = coverage;
        if (!mask.boundary || !CGRectEqualToRect(mask.boundary.bounds, coverage))
            mask.boundary = [UIBezierPath bezierPathWithRect:coverage];
        CGRect local = guard;
        CGSize radius = CGSizeZero;
        if (!CGRectIsEmpty(local)) {
            radius = CGSizeMake(guardRadius, guardRadius);
            if (self.geometryTransition) {
                const CGFloat step = 4;
                CGFloat x = floor(CGRectGetMinX(local) / step) * step, y = floor(CGRectGetMinY(local) / step) * step;
                // Cover the full travel within this origin bucket. A
                // translating capsule then keeps one path per bucket.
                local = CGRectMake(x, y, local.size.width + step, local.size.height + step);
                radius = CGSizeMake(floor(radius.width / step) * step, floor(radius.height / step) * step);
            }
        }
        [mask exclude:local radius:radius];
        failed = mask.subtractionFailed;
    }
    if (CGRectIsEmpty(guard)) {
        _lens.layer.mask = nil;
        if (_nativeMask) _native.maskView = nil;
        _nativeMask = nil;
    } else if (_lens || _native) {
        CAShapeLayer *mask = (CAShapeLayer *)_lens.layer.mask;
        if (_native) {
            if (!_nativeMask) _nativeMask = [IKGlassEffectMask new];
            mask = (CAShapeLayer *)_nativeMask.layer;
        } else if (!mask) {
            mask = [CAShapeLayer layer];
            _lens.layer.mask = mask;
        }
        if (!mask.path || !CGRectEqualToRect(_solidMaskBounds, self.bounds) ||
            !CGRectEqualToRect(_solidMaskHole, guard) || _solidMaskRadius != guardRadius) {
            _solidMaskBounds = self.bounds;
            _solidMaskHole = guard;
            _solidMaskRadius = guardRadius;
            if (_native) _nativeMask.frame = self.bounds;
            else mask.frame = self.bounds;
            // The outer contour contains the entire hole, including any
            // part outside the effect bounds. Even-odd fill punches it once.
            UIBezierPath *path = [UIBezierPath bezierPathWithRect:CGRectUnion(self.bounds, guard)];
            [path appendPath:[UIBezierPath bezierPathWithRoundedRect:guard cornerRadius:guardRadius]];
            mask.fillRule = kCAFillRuleEvenOdd;
            mask.path = path.CGPath;
            // UIKit copies its mask and needs a fresh assignment on resize.
            if (_native) _native.maskView = _nativeMask;
        }
    }
    [CATransaction commit];
    if (_maskFailed != failed) {
        _maskFailed = failed;
        if (_materialStatus) [self reportMaterial:_materialStatus];
    }
}

- (void)setGeometryTransition:(BOOL)transition {
    if (_geometryTransition == transition) return;
    _geometryTransition = transition;
    if (transition) [self ripple];
    [self setNeedsLayout];
}

- (void)setSurfaceStrain:(CGFloat)strain {
    strain = isfinite(strain) ? MIN(1, MAX(-1, strain)) : 0;
    if (_surfaceStrain == strain) return;
    _surfaceStrain = strain;
    [self setNeedsLayout];
}

- (void)setCornerLimit:(CGFloat)limit {
    if (_cornerLimit == limit) return;
    _cornerLimit = limit;
    [self setNeedsLayout];
}

- (void)updateMaterialEdgesForSize:(CGSize)size cornerRadius:(CGFloat)radius {
    CGFloat half = MAX(0, MIN(size.width, size.height) / 2);
    CGFloat band = MIN(self.refractionWidth, half);
    if (!(_lens || _resample) || band <= 0) {
        if (_edge.layer.contents) {
            _edge.layer.contents = nil;
            _lightWidth = 0;
            _edge.layer.borderWidth = 0.75;
        }
        return;
    }
    // Use the same half-point lattice at rest and in flight. This bounds the
    // geometric error to 0.25 pt and avoids a different mask on the last tick.
    radius = round(2 * MAX(0, MIN(half, radius))) / 2;
    band = MAX(0.5, round(2 * band) / 2);
    if (_resample && (_fadeRadius != radius || _fadeWidth != band)) {
        _fadeWidth = IKSetBevelImage(_edgeFade, radius, band, self.optics, NO) ? band : 0;
        _fadeRadius = radius;
    }
    if (_lightRadius == radius && _lightWidth == band) return;
    BOOL lit = IKSetBevelImage(_edge.layer, radius, band, self.optics, YES);
    _lightRadius = radius;
    _lightWidth = lit ? band : 0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect rect = self.bounds;
    CGFloat shortSide = MIN(rect.size.width, rect.size.height);
    CGFloat radius = MAX(0, MIN(self.cornerLimit, shortSide / 2));
    self.layer.cornerRadius = radius;
    _native.frame = rect;
#if __has_include(<UIKit/UIGlassEffect.h>)
    if (@available(iOS 26.0, macCatalyst 26.0, *)) {
        if (_native && _opticalRadius != radius) {
            _native.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:radius];
            _opticalRadius = radius;
        }
    }
#endif
    _lens.frame = rect;
    _lens.layer.cornerRadius = radius;
    // A field from the compact view has its edge in the interior of the
    // expanded sample. Generate the current footprint at point resolution
    // during motion; restore device resolution once geometry settles.
    CGFloat scale = self.geometryTransition ? 1 : MIN(3, MAX(1, self.traitCollection.displayScale));
    if (_lens && shortSide > 0 && (!CGSizeEqualToSize(_mapSize, rect.size) || _opticalRadius != radius || _mapScale != scale)) {
        CGFloat band = MIN(self.refractionWidth, shortSide / 2);
        CGImageRef map = IKCreateDisplacementMap(rect.size, scale, radius, band, self.optics);
        NSString *failure = map ? @"mapApply" : @"mapAllocation";
        @try {
            if (map) {
                _lens.layer.contentsScale = scale;
                [_displacement setValue:(__bridge id)map forKey:@"inputMaskImage"];
                NSValue *offset = [NSValue valueWithCGPoint:CGPointMake(band * scale, band * scale)];
                [_displacement setValue:offset forKey:@"inputOffset"];
                [_displacement setValue:@1 forKey:@"inputAmount"];
                _lens.layer.filters = @[_displacement];
                CAFilter *installed = _lens.layer.filters.firstObject;
                failure = @"mapReadback";
                if ([installed valueForKey:@"inputMaskImage"] == (__bridge id)map &&
                    [[installed valueForKey:@"inputOffset"] isEqual:offset] &&
                    [[installed valueForKey:@"inputAmount"] isEqual:@1]) {
                    [self applyDispersionTo:_lens footprint:band];
                    _mapSize = rect.size;
                    _opticalRadius = radius;
                    _mapScale = scale;
                    failure = nil;
                    [self reportMaterial:@"displacementConfigured"];
                }
            }
        } @catch (__unused NSException *exception) {
            failure = failure ?: @"mapApply";
        }
        if (map) CGImageRelease(map);
        if (failure) [self installResampleForReason:failure];
    }
    _tint.frame = rect;
    _highlight.frame = rect;
    _edge.frame = rect;
    _edge.layer.cornerRadius = radius;
    CGFloat band = MIN(self.refractionWidth, shortSide / 2);
    CALayer *shown = self.geometryTransition && self.layer.animationKeys.count ? self.layer.presentationLayer : nil;
    [self updateMaterialEdgesForSize:shown ? shown.bounds.size : rect.size cornerRadius:shown ? shown.cornerRadius : radius];
    if (shortSide > 0) [self layoutResample:rect radius:radius footprint:band];
    [self layoutSamplingExclusion:MIN(self.refractionWidth, shortSide / 2)];
    BOOL bevelLight = (_lens || _resample) && band > 0;
    CAGradientLayer *light = (CAGradientLayer *)_highlight.layer;
    light.startPoint = CGPointMake(0.18 + 0.12 * self.surfaceStrain, 0);
    light.endPoint = CGPointMake(1 - light.startPoint.x, 1);
    // Drive color of the existing silhouette only when RGB resampling is unavailable.
    CGFloat fringe = !_chromaticActive && (_resample || _lens) && shortSide > 0 ?
        self.optics.dispersion * MIN(1, IKRayOffset(0, band, self.optics)) : 0;
    CGFloat colorKey = bevelLight ? 2 + fringe : fringe;
    if (_lastFringe == colorKey) return;
    _lastFringe = colorKey;
    UIColor *warm = [UIColor colorWithRed:1 green:1 - 0.42 * fringe blue:1 - 0.65 * fringe alpha:bevelLight ? 0.95 : 0.24];
    UIColor *cool = [UIColor colorWithRed:1 - 0.68 * fringe green:1 - 0.18 * fringe blue:1 alpha:bevelLight ? 0.85 : 0.1];
    UIColor *shade = bevelLight ? [UIColor colorWithWhite:0.06 alpha:0.52] : UIColor.clearColor;
    light.colors = @[(id)warm.CGColor, (id)(bevelLight ? warm : UIColor.clearColor).CGColor, (id)shade.CGColor, (id)cool.CGColor];
}

- (void)ripple {
    if ((!_lens && !_native && !_resample) || self.hidden || UIAccessibilityIsReduceMotionEnabled()) return;
    CGFloat w = CGRectGetWidth(self.bounds), h = CGRectGetHeight(self.bounds);
    if (w <= 0 || h <= 0 || [self.layer animationForKey:@"ik.glass.ripple"]) return;
    // The enclosing island clips its children. Alternate inward displacements
    // on the two axes so both phases of the damped oscillation stay visible.
    CAKeyframeAnimation *wave = [CAKeyframeAnimation animationWithKeyPath:@"transform"];
    wave.duration = 0.72;
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:37];
    for (int i = 0; i <= 36; i++) {
        double t = wave.duration * i / 36;
        double displacement = i == 36 ? 0 : exp(-6.5 * t) * sin(24 * t);
        // The foreground stays still. Limit the total width/height change to 5 pt
        // so the edge can retreat at most 2.5 pt on either side.
        CGFloat x = 1 + MIN(0, displacement) * MIN(0.10, 5 / w);
        CGFloat y = 1 - MAX(0, displacement) * MIN(0.13, 5 / h);
        [values addObject:[NSValue valueWithCATransform3D:CATransform3DMakeScale(x, y, 1)]];
    }
    wave.values = values;
    IKAddTransition(self.layer, wave, @"ik.glass.ripple");
}

- (void)stopGeometryAnimations {
    [self.layer removeAllAnimations];
    for (UIView *view in self.subviews) [view.layer removeAllAnimations];
    // A style morph can interrupt a UIKit spring while the nested live
    // sample and its mask still have their own presentation geometry.
    [_resample.layer removeAllAnimations];
    [_edgeFade removeAllAnimations];
    [_edge.layer removeAllAnimations];
}
@end
