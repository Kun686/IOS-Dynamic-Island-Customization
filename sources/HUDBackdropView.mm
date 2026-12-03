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

// Cross-section of a spherical water cap, locally cylindrical along straight edges.
// Back-trace an orthographic ray through the curved air/water interface and the
// flat water/air base to the backdrop plane. Lengths below are in footprint radii.
static CGFloat IKDropContact(CGFloat size) {
    // A small, shallow bead grows into a fuller cap. Continue changing its
    // curvature even when the capsule limits its horizontal footprint.
    return (57 + (size - 2)) * M_PI / 180;
}

static CGFloat IKDropOffset(CGFloat depth, CGFloat contact) {
    const double n = 1.333, gap = 0.62;
    double sinNormal = (1 - depth) * sin(contact);
    double normal = asin(sinNormal);
    double thickness = (cos(normal) - cos(contact)) / sin(contact);
    double inWater = normal - asin(sinNormal / n);
    double inAir = asin(n * sin(inWater));
    return thickness * tan(inWater) + gap * tan(inAir);
}

static CGFloat IKDropFootprint(CGFloat size, CGFloat shortSide) {
    return MIN(1.6 * size, shortSide / 2);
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
static CGImageRef IKCreateDisplacementMap(CGSize size, CGFloat scale, CGFloat radius, CGFloat band, CGFloat contact) {
    size_t width = (size_t)ceil(size.width * scale), height = (size_t)ceil(size.height * scale);
    if (!width || !height || width > 4096 || height > 4096 || width * height > 1500000) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(NULL, width, height, 8, width * 4, space,
                                              (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!ctx) return NULL;
    CGFloat offsets[65];
    for (int i = 0; i <= 64; ++i) offsets[i] = IKDropOffset(i / 64.0, contact);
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
    CAGradientLayer *_rimGlint;
    CAGradientLayer *_rimShade;
    CAGradientLayer *_lowerReflection;
    CGFloat _mapScale;
    UIVisualEffectView *_native;
    IKGlassEffectMask *_nativeMask;
    CGRect _solidMaskBounds, _solidMaskHole;
    CGFloat _solidMaskRadius;
    BOOL _maskFailed;
    UIView *_tint;
    IKGlassHighlight *_highlight;
    UIView *_edge;
    CALayer *_caustic;
    CGSize _mapSize;
    CGFloat _opticalRadius;
    BOOL _staticMaterial;
    NSString *_reportedReason;
}
@synthesize fallbackReason = _fallbackReason;

- (NSString *)fallbackReason {
    return _maskFailed ? @"maskSubtract" : _fallbackReason;
}

// A directional reflection and a separate dark grazing edge. Both are
// masked to the shell; changing their width never tints the centre.
static CAGradientLayer *IKRimLight(UIColor *color, CGPoint direction) {
    CAGradientLayer *light = [CAGradientLayer layer];
    light.startPoint = direction;
    light.endPoint = CGPointMake(1 - direction.x, 1 - direction.y);
    light.colors = @[(id)color.CGColor, (id)[color colorWithAlphaComponent:0].CGColor];
    light.locations = @[@0, @0.62];
    CALayer *stroke = [CALayer layer];
    stroke.borderColor = UIColor.blackColor.CGColor;
    light.mask = stroke;
    return light;
}

// CALayer draws the border inside its bounds. Align its centre with the
// original stroke, including the inner highlight which moves with the shell.
static void IKLayoutRimStroke(CALayer *stroke, CGRect bounds, CGFloat radius, CGFloat width, CGFloat depth) {
    CGFloat inset = MAX(0, depth - width / 2);
    stroke.frame = CGRectInset(bounds, inset, inset);
    stroke.borderWidth = width;
    stroke.cornerRadius = MAX(0, radius - inset);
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
        _staticMaterial = staticMaterial;
        _tintPercent = staticMaterial ? 55 : 3;
        _refractionWidth = 6;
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
        _caustic = [CALayer layer];
        _caustic.borderColor = [UIColor colorWithWhite:1 alpha:0.42].CGColor;
        if (!staticMaterial) [_edge.layer addSublayer:_caustic];
        _highlight.maskView = _edge;
        [self addSubview:_highlight];
        if (!staticMaterial) {
            _rimGlint = IKRimLight([UIColor colorWithWhite:1 alpha:0.20], CGPointMake(0.18, 0));
            _rimShade = IKRimLight([UIColor colorWithWhite:0 alpha:0.06], CGPointMake(0.82, 1));
            _lowerReflection = IKRimLight([UIColor colorWithWhite:1 alpha:0.20], CGPointMake(0.77, 1));
            [self.layer addSublayer:_rimShade];
            [self.layer addSublayer:_lowerReflection];
            [self.layer addSublayer:_rimGlint];
        }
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
            _resample.layer.filters = @[filter];
            _resample.layer.mask = [IKSamplingMask layer];
            [self insertSubview:_resample belowSubview:_tint];
            return;
        }
    } @catch (__unused NSException *exception) {
        [_resample removeFromSuperview];
        _resample = nil;
    }
    [self reportMaterial:@"unavailable"];
}

- (void)layoutResample:(CGRect)rect radius:(CGFloat)radius footprint:(CGFloat)footprint {
    if (!_resample) return;
    if (_mapSize.width > 0 && _mapSize.height > 0) {
        CGFloat sx = rect.size.width / _mapSize.width, sy = rect.size.height / _mapSize.height;
        if ((self.geometryTransition && sx >= 0.8 && sx <= 1.25 && sy >= 0.8 && sy <= 1.25) ||
            (CGSizeEqualToSize(_mapSize, rect.size) && _opticalRadius == radius)) {
            _resample.transform = CGAffineTransformMakeScale(sx, sy);
            _resample.center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
            return;
        }
    }
    CGFloat offset = footprint * IKDropOffset(0, IKDropContact(self.refractionWidth));
    CGFloat sx = rect.size.width / (rect.size.width - 2 * offset);
    CGFloat sy = rect.size.height / (rect.size.height - 2 * offset);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    BOOL accepted = NO;
    @try {
        _resample.transform = CGAffineTransformIdentity;
        _resample.frame = rect;
        IKSamplingMask *mask = (IKSamplingMask *)_resample.layer.mask;
        mask.frame = _resample.bounds;
        mask.boundary = [UIBezierPath bezierPathWithRoundedRect:_resample.bounds cornerRadius:radius];
        CAFilter *filter = _resample.layer.filters.firstObject;
        [filter setValue:@(sy) forKey:@"inputScale"];
        [filter setValue:@(sx / sy) forKey:@"inputAspectRatio"];
        _resample.layer.filters = @[filter];
        CAFilter *installed = _resample.layer.filters.firstObject;
        accepted = fabs([[installed valueForKey:@"inputScale"] doubleValue] - sy) < 0.00001 &&
                   fabs([[installed valueForKey:@"inputAspectRatio"] doubleValue] - sx / sy) < 0.00001;
    } @catch (__unused NSException *exception) {
        accepted = NO;
    } @finally {
        [CATransaction commit];
    }
    if (accepted) {
        _mapSize = rect.size;
        _opticalRadius = radius;
        [self reportMaterial:_thermalState == NSProcessInfoThermalStateSerious ? @"thermalSurface" : @"surfaceResample"];
    } else {
        [_resample removeFromSuperview];
        _resample = nil;
        _fallbackReason = @"rimParameters";
        _maskFailed = NO;
        [self reportMaterial:@"unavailable"];
    }
}

- (void)updateLensForReducedTransparency:(BOOL)reduced thermalState:(NSProcessInfoThermalState)thermal {
    _thermalState = thermal;
    BOOL live = !_staticMaterial && !reduced && thermal < NSProcessInfoThermalStateCritical;
    UIVisualEffect *effect = live && !_native ? [self nativeEffect] : nil;
    BOOL limited = live && !_native && !effect && thermal == NSProcessInfoThermalStateSerious;
    if (!live || limited != [_fallbackReason isEqual:@"thermalSerious"]) {
        [_resample removeFromSuperview];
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
    _lowerReflection.hidden = _rimGlint.hidden = _rimShade.hidden = !live || _native != nil;
    if (!live) [self.layer removeAnimationForKey:@"ik.glass.ripple"];
    [self setNeedsLayout];
}

- (void)setTintPercent:(CGFloat)tint {
    tint = isfinite(tint) ? MIN(60, MAX(0, tint)) : (_staticMaterial ? 55 : 3);
    if (_tintPercent == tint) return;
    _tintPercent = tint;
    _tint.backgroundColor = [UIColor colorWithWhite:0.08 alpha:tint / 100];
}

- (void)setRefractionWidth:(CGFloat)width {
    width = isfinite(width) ? MIN(20, MAX(2, width)) : 6;
    if (_refractionWidth == width) return;
    _refractionWidth = width;
    _mapSize = CGSizeZero;
    [self setNeedsLayout];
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
        // Both axes of a calibrated band can stretch to 1.25x. Also allow
        // for the press ripple and a pixel of filtering at the silhouette.
        CGFloat inset = 1.25 * band + 4;
        // Independent x/y travel sweeps a box around the native shape.
        // Its expanded rounded rect retains the original corner radius.
        CGRect padded = CGRectInset(self.nativeCapsule, -inset, -inset);
        if (CGRectIntersectsRect(self.bounds, padded)) guard = padded;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Use the calibrated backdrop coordinate system. Round outward only
    // during motion: expanding the box and rounding the corner radii down
    // keeps the entire moving capsule inside the cached exclusion.
    BOOL failed = NO;
    if (_resample) {
        CGRect local = CGRectIsEmpty(guard) ? CGRectZero : [_resample convertRect:guard fromView:self];
        CGSize radius = CGSizeZero;
        if (!CGRectIsEmpty(local)) {
            radius = CGSizeMake(guardRadius * local.size.width / guard.size.width,
                                guardRadius * local.size.height / guard.size.height);
            if (self.geometryTransition) {
                const CGFloat step = 4;
                CGFloat x = floor(CGRectGetMinX(local) / step) * step, y = floor(CGRectGetMinY(local) / step) * step;
                local = CGRectMake(x, y, ceil(CGRectGetMaxX(local) / step) * step - x,
                                   ceil(CGRectGetMaxY(local) / step) * step - y);
                radius = CGSizeMake(floor(radius.width / step) * step, floor(radius.height / step) * step);
            }
        }
        IKSamplingMask *mask = (IKSamplingMask *)_resample.layer.mask;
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
    CGFloat scale = MIN(3, MAX(1, self.traitCollection.displayScale));
    if (_lens && shortSide > 0 && (!self.geometryTransition || CGSizeEqualToSize(_mapSize, CGSizeZero)) &&
        (!CGSizeEqualToSize(_mapSize, rect.size) || _opticalRadius != radius || _mapScale != scale)) {
        CGFloat band = IKDropFootprint(self.refractionWidth, shortSide);
        CGImageRef map = IKCreateDisplacementMap(rect.size, scale, radius, band, IKDropContact(self.refractionWidth));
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
    CGFloat band = IKDropFootprint(self.refractionWidth, shortSide);
    if (shortSide > 0) [self layoutResample:rect radius:radius footprint:band];
    [self layoutSamplingExclusion:MIN(self.refractionWidth, shortSide / 2)];
    BOOL detailedRim = _lens || (_resample && _thermalState < NSProcessInfoThermalStateSerious);
    _caustic.hidden = _lowerReflection.hidden = _rimGlint.hidden = _rimShade.hidden = !detailedRim || shortSide <= 0;
    if (detailedRim && shortSide > 0) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        IKLayoutRimStroke(_caustic, _edge.bounds, radius, 0.65, 0.8);
        // A narrow secondary reflection sits just inside the opposite edge.
        // Move both reflections with the aspect-ratio strain, keeping the centre clear.
        _rimGlint.startPoint = CGPointMake(0.18 + 0.14 * _surfaceStrain, 0);
        _rimGlint.endPoint = CGPointMake(1 - _rimGlint.startPoint.x, 1);
        _lowerReflection.startPoint = CGPointMake(0.77 - 0.17 * _surfaceStrain, 1);
        _lowerReflection.endPoint = CGPointMake(1 - _lowerReflection.startPoint.x, 0);
        _lowerReflection.opacity = 0.64 + 0.24 * fabs(_surfaceStrain);
        for (CAGradientLayer *light in @[_rimGlint, _rimShade, _lowerReflection]) {
            CGFloat width = light == _rimGlint ? 0.8 : 0.65;
            light.frame = rect;
            CGFloat inset = width / 2;
            if (light == _lowerReflection) {
                width = 0.6;
                inset = 0.8 + 0.2 * _surfaceStrain;
            }
            IKLayoutRimStroke(light.mask, light.bounds, radius, width, inset);
        }
        [CATransaction commit];
    }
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
    [_edge.layer removeAllAnimations];
}
@end
