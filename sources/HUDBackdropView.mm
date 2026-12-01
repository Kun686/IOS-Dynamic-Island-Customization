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

// The flat middle needs just one span. Reserve the vertices for the curved ends
// and the steep outer part of the lens profile.
static const CGFloat IKBandDepth[] = {0, 0.10, 0.25, 0.50, 0.75, 1};
static const CGFloat IKBandOffset[] = {1, 0.867, 0.4, 0.0625, 0.0025, 0};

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
    CGFloat delta = band * (IKBandOffset[i - 1] + fraction * (IKBandOffset[i] - IKBandOffset[i - 1]));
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
    HUDBackdropView *_lens;
    UIVisualEffectView *_native;
    UIView *_tint;
    IKGlassHighlight *_highlight;
    UIView *_edge;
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
        _tintPercent = staticMaterial ? 55 : 12;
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
            if (backdrop != CALayer.class && [backdrop instancesRespondToSelector:@selector(setMeshTransform:)] &&
                [factory respondsToSelector:@selector(meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:)]) {
                @try {
                    _lens = [HUDBackdropView new];
                    _lens.opaque = NO;
                    _lens.backgroundColor = UIColor.clearColor;
                    _lens.layer.actions = @{@"meshTransform":NSNull.null};
                    if ([_lens.layer respondsToSelector:@selector(setInverseMeshed:)])
                        [_lens.layer setInverseMeshed:NO];
                    CAFilter *saturation = [CAFilter filterWithName:kCAFilterColorSaturate];
                    [saturation setValue:@1.015 forKey:@"inputAmount"];
                    if (saturation) _lens.layer.filters = @[saturation];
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
    if (self.geometryTransition) _lens.hidden = YES;
    [self setNeedsLayout];
}

- (void)setTintPercent:(CGFloat)tint {
    tint = isfinite(tint) ? MIN(60, MAX(0, tint)) : (_staticMaterial ? 55 : 12);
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
    if (!_lens) return;
    if (transition) {
        [_lens.layer removeAnimationForKey:@"ik.glass.resume"];
        _lens.hidden = YES;
    }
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
    if (_lens && !self.geometryTransition && shortSide > 0 && (!CGSizeEqualToSize(_meshSize, rect.size) || _meshRadius != radius)) {
        CGFloat band = MIN(self.refractionWidth, shortSide / 4);
        _lens.frame = rect;
        @try {
            id mesh = IKMakeGlassMesh(NSClassFromString(@"CAMeshTransform"), rect.size, radius, band);
            if (mesh) {
                [_lens.layer setMeshTransform:mesh];
                _meshSize = rect.size;
                _meshRadius = radius;
            }
        } @catch (__unused NSException *exception) {}
        if (!CGSizeEqualToSize(_meshSize, rect.size) || _meshRadius != radius) {
            [_lens removeFromSuperview];
            _lens = nil;
            _meshSize = CGSizeZero;
            [self reportMaterial:@"unavailable"];
        }
    }
    if (_lens && !self.geometryTransition && shortSide > 0) {
        if (_lens.hidden) {
            _lens.hidden = NO;
            if (!UIAccessibilityIsReduceMotionEnabled()) {
                CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
                fade.fromValue = @0;
                fade.toValue = @1;
                fade.duration = 0.15;
                [_lens.layer addAnimation:fade forKey:@"ik.glass.resume"];
            }
        }
        [self reportMaterial:@"meshConfigured"];
    }
    _tint.frame = rect;
    _highlight.frame = rect;
    _edge.frame = rect;
    _edge.layer.cornerRadius = radius;
}

- (void)stopGeometryAnimations {
    [self.layer removeAllAnimations];
    for (UIView *view in self.subviews) [view.layer removeAllAnimations];
    [_edge.layer removeAllAnimations];
}
@end
