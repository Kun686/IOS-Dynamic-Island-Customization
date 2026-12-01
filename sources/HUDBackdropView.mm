//
//  HUDBackdropView.mm
//  TrollSpeed
//

#import "HUDBackdropView.h"
#import "IKGlassMesh.h"
#import "../headers/CAFilter.h"
#import <vector>

#if __has_include(<UIKit/UIGlassEffect.h>)
#import <UIKit/UIGlassEffect.h>
#endif

@interface CALayer (IKGlassCompositing)
- (void)setInverseMeshed:(BOOL)enabled;
- (void)setMeshTransform:(id<IKGlassMesh>)mesh;
@end

@implementation HUDBackdropView
+ (Class)layerClass { return NSClassFromString(@"CABackdropLayer") ?: CALayer.class; }
@end

@implementation IKMusicTextBackdrop
+ (Class)layerClass { return CAGradientLayer.class; }
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.opaque = NO;
        CAGradientLayer *layer = (CAGradientLayer *)self.layer;
        id clear = (id)[UIColor colorWithWhite:0 alpha:0].CGColor;
        id ink = (id)[UIColor colorWithWhite:0 alpha:0.56].CGColor;
        layer.colors = @[clear, ink, ink, clear];
        layer.startPoint = CGPointMake(0, 0.5);
        layer.endPoint = CGPointMake(1, 0.5);
        layer.masksToBounds = YES;
    }
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CAGradientLayer *layer = (CAGradientLayer *)self.layer;
    CGFloat fade = MIN(0.5, 6 / MAX(1, CGRectGetWidth(self.bounds)));
    layer.locations = @[@0, @(fade), @(1 - fade), @1];
    layer.cornerRadius = MIN(5, CGRectGetHeight(self.bounds) / 2);
}
@end

// The flat middle needs just one span. Reserve the vertices for the curved ends
// and the steep outer part of the lens profile.
static const CGFloat IKBandDepth[] = {0, 0.10, 0.25, 0.50, 0.75, 1};

// Snell's law on the slope of a rounded (quartic) rim. Bound the grazing
// displacement to the band width; the centre faces the viewer head-on.
static CGFloat IKRefractedOffset(CGFloat t) {
    CGFloat u = 1 - t, u3 = u * u * u;
    CGFloat incidence = atan2(u3, pow(1 - u3 * u, 0.75));
    CGFloat transmitted = asin(sin(incidence) / 1.333);
    CGFloat thickness = 2.65 * (1 - t * t * (3 - 2 * t));
    return MIN(1, thickness * tan(incidence - transmitted));
}

static std::vector<CGFloat> IKMeshAxis(CGFloat length, CGFloat radius, CGFloat band) {
    std::vector<CGFloat> axis;
    for (CGFloat depth : IKBandDepth) axis.push_back(depth * band);
    CGFloat cap = MIN(length / 2, MAX(radius, band));
    NSUInteger steps = MIN(36, (NSUInteger)ceil((cap - band) / 1.5));
    for (NSUInteger i = 1; i <= steps; i++)
        axis.push_back(band + (cap - band) * i / steps);
    for (NSInteger i = (NSInteger)axis.size() - 1; i >= 0; i--) {
        CGFloat opposite = length - axis[i];
        if (opposite > axis.back() + 0.0001) axis.push_back(opposite);
    }
    return axis;
}

static CGPoint IKGlassSample(CGPoint point, CGSize size, CGFloat radius, CGFloat band) {
    CGFloat dx = point.x - size.width / 2, dy = point.y - size.height / 2;
    CGFloat qx = fabs(dx) - (size.width / 2 - radius);
    CGFloat qy = fabs(dy) - (size.height / 2 - radius);
    CGFloat x = MAX(qx, 0), y = MAX(qy, 0), length = hypot(x, y);
    CGFloat depth = radius - (length + MIN(MAX(qx, qy), 0));
    if (depth >= band) return point;
    CGFloat t = MAX(depth / band, 0);
    NSUInteger i = 1;
    while (i < 5 && t > IKBandDepth[i]) i++;
    CGFloat fraction = (t - IKBandDepth[i - 1]) / (IKBandDepth[i] - IKBandDepth[i - 1]);
    static const CGFloat offsets[] = {1, IKRefractedOffset(0.1), IKRefractedOffset(0.25),
                                      IKRefractedOffset(0.5), IKRefractedOffset(0.75), 0};
    CGFloat delta = band * (offsets[i - 1] + fraction * (offsets[i] - offsets[i - 1]));
    CGFloat nx = length > 0 ? x / length : (qx > qy ? 1 : 0);
    CGFloat ny = length > 0 ? y / length : (qx > qy ? 0 : 1);
    // Convex water-drop profile: the rim shows a point toward the inside
    // of the drop. The sampled position converges to the output position.
    return CGPointMake(point.x - copysign(nx, dx) * delta, point.y - copysign(ny, dy) * delta);
}

static id<IKGlassMesh> IKMakeGlassMesh(Class<IKGlassMesh> factory, CGSize size, CGFloat radius, CGFloat band) {
    auto xs = IKMeshAxis(size.width, radius, band);
    auto ys = IKMeshAxis(size.height, radius, band);
    std::vector<IKGlassVertex> vertices;
    std::vector<IKGlassFace> faces;
    vertices.reserve(xs.size() * ys.size());
    faces.reserve((xs.size() - 1) * (ys.size() - 1));
    for (CGFloat y : ys) {
        for (CGFloat x : xs) {
            CGPoint sample = IKGlassSample(CGPointMake(x, y), size, radius, band);
            vertices.push_back({{sample.x / size.width, sample.y / size.height},
                                {x / size.width, y / size.height, 0}});
        }
    }
    uint32_t columns = (uint32_t)xs.size();
    for (uint32_t row = 0; row + 1 < ys.size(); row++) {
        for (uint32_t col = 0; col + 1 < columns; col++) {
            uint32_t a = row * columns + col;
            faces.push_back({{a, a + 1, a + columns + 1, a + columns}, {}});
        }
    }
    return [factory meshTransformWithVertexCount:vertices.size() vertices:vertices.data()
                                       faceCount:faces.size() faces:faces.data() depthNormalization:@"none"];
}

NSNotificationName const IKGlassMaterialDidChange = @"IKGlassMaterialDidChange";

@interface IKGlassHighlight : UIView
@end
@implementation IKGlassHighlight
+ (Class)layerClass { return CAGradientLayer.class; }
@end

@implementation IKGlassSurface {
    // Warp a surface containing an untransformed backdrop. A mesh directly
    // on a backdrop can deform its geometry without warping the sampled pixels.
    UIView *_lens;
    UIVisualEffectView *_native;
    UIView *_tint;
    IKGlassHighlight *_highlight;
    UIView *_edge;
    CAShapeLayer *_caustic;
    CGSize _meshSize;
    CGFloat _meshRadius;
    BOOL _staticMaterial;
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
        _meshRadius = -1;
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
        _caustic = [CAShapeLayer layer];
        _caustic.fillColor = nil;
        _caustic.strokeColor = [UIColor colorWithWhite:1 alpha:0.42].CGColor;
        _caustic.actions = @{@"path":NSNull.null, @"lineWidth":NSNull.null};
        if (!staticMaterial) [_edge.layer addSublayer:_caustic];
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
    if ([_materialStatus isEqual:status]) return;
    _materialStatus = [status copy];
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

- (void)updateLensForReducedTransparency:(BOOL)reduced thermalState:(NSProcessInfoThermalState)thermal {
    BOOL live = !_staticMaterial && !reduced && thermal < NSProcessInfoThermalStateSerious;
    if (!live) {
        [_native removeFromSuperview];
        [_lens removeFromSuperview];
        _native = nil;
        _lens = nil;
        _meshSize = CGSizeZero;
        _meshRadius = -1;
        [self reportMaterial:reduced ? @"reduced" : (_staticMaterial ? @"staticBanner" : @"thermal")];
    } else if (!_native && !_lens) {
        UIVisualEffect *effect = [self nativeEffect];
        if (effect) {
            _native = [[UIVisualEffectView alloc] initWithEffect:effect];
            [self insertSubview:_native atIndex:0];
            [self reportMaterial:@"nativeClear"];
        } else {
            Class backdrop = HUDBackdropView.layerClass;
            Class factory = NSClassFromString(@"CAMeshTransform");
            if (backdrop != CALayer.class && [CALayer instancesRespondToSelector:@selector(setMeshTransform:)] &&
                [factory respondsToSelector:@selector(meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:)]) {
                @try {
                    HUDBackdropView *sample = [HUDBackdropView new];
                    sample.opaque = NO;
                    sample.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                    _lens = [UIView new];
                    _lens.opaque = NO;
                    _lens.backgroundColor = UIColor.clearColor;
                    _lens.layer.actions = @{@"meshTransform":NSNull.null};
                    if ([_lens.layer respondsToSelector:@selector(setInverseMeshed:)])
                        [_lens.layer setInverseMeshed:NO];
                    CAFilter *saturation = [CAFilter filterWithName:kCAFilterColorSaturate];
                    [saturation setValue:@1.015 forKey:@"inputAmount"];
                    if (saturation) sample.layer.filters = @[saturation];
                    [_lens addSubview:sample];
                    [self insertSubview:_lens atIndex:0];
                } @catch (__unused NSException *exception) { _lens = nil; }
            }
            if (!_lens) [self reportMaterial:@"unavailable"];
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

- (void)setRefractionWidth:(CGFloat)width {
    width = isfinite(width) ? MIN(10, MAX(2, width)) : 6;
    if (_refractionWidth == width) return;
    _refractionWidth = width;
    _meshSize = CGSizeZero;
    [self setNeedsLayout];
}

- (void)setGeometryTransition:(BOOL)transition {
    if (_geometryTransition == transition) return;
    _geometryTransition = transition;
    if (transition) [self ripple];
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
        if (_native && _meshRadius != radius) {
            _native.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:radius];
            _meshRadius = radius;
        }
    }
#endif
    _lens.frame = rect;
    // Normalized coordinates stretch with the spring. Rebuild once at rest,
    // or immediately if this is the first layout or the slider has changed.
    if (_lens && shortSide > 0 && (!self.geometryTransition || CGSizeEqualToSize(_meshSize, CGSizeZero)) &&
        (!CGSizeEqualToSize(_meshSize, rect.size) || _meshRadius != radius)) {
        CGFloat band = MIN(self.refractionWidth, shortSide / 4);
        @try {
            id mesh = IKMakeGlassMesh(NSClassFromString(@"CAMeshTransform"), rect.size, radius, band);
            if (mesh) {
                [_lens.layer setMeshTransform:mesh];
                _meshSize = rect.size;
                _meshRadius = radius;
                [self reportMaterial:@"sampledMesh"];
            }
        } @catch (__unused NSException *exception) {}
        if (!CGSizeEqualToSize(_meshSize, rect.size) || _meshRadius != radius) {
            [_lens removeFromSuperview];
            _lens = nil;
            _meshSize = CGSizeZero;
            [self reportMaterial:@"unavailable"];
        }
    }
    _tint.frame = rect;
    _highlight.frame = rect;
    _edge.frame = rect;
    _edge.layer.cornerRadius = radius;
    if (_lens && shortSide > 0) {
        CGFloat band = MIN(self.refractionWidth, shortSide / 4);
        CGFloat depth = band * 0.38;
        _caustic.lineWidth = MAX(0.5, band * 0.14);
        _caustic.path = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(rect, depth, depth)
                                                  cornerRadius:MAX(0, radius - depth)].CGPath;
    } else {
        _caustic.path = nil;
    }
}

- (void)ripple {
    if ((!_lens && !_native) || self.hidden || UIAccessibilityIsReduceMotionEnabled()) return;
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
        CGFloat x = 1 + MIN(0, displacement) * MIN(0.10, 18 / w);
        CGFloat y = 1 - MAX(0, displacement) * MIN(0.13, 6 / h);
        [values addObject:[NSValue valueWithCATransform3D:CATransform3DMakeScale(x, y, 1)]];
    }
    wave.values = values;
    [self.layer addAnimation:wave forKey:@"ik.glass.ripple"];
}

- (void)stopGeometryAnimations {
    [self.layer removeAllAnimations];
    for (UIView *view in self.subviews) [view.layer removeAllAnimations];
    [_edge.layer removeAllAnimations];
}
@end
