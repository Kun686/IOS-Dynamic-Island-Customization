//
//  HUDBackdropView.m
//  TrollSpeed
//
//  Created by Lessica on 2024/1/25.
//

#import "HUDBackdropView.h"

@implementation HUDBackdropView

+ (Class)layerClass {
    return NSClassFromString(@"CABackdropLayer") ?: CALayer.class;
}

@end

@interface IKGlassHighlight : UIView
@end
@implementation IKGlassHighlight
+ (Class)layerClass { return CAGradientLayer.class; }
@end

@implementation IKGlassSurface {
    HUDBackdropView *_lens;
    UIView *_rim;
    IKGlassHighlight *_highlight;
    UIView *_edge;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.userInteractionEnabled = NO;
        self.accessibilityElementsHidden = YES;
        self.opaque = NO;
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _cornerLimit = CGFLOAT_MAX;

        _highlight = [IKGlassHighlight new];
        CAGradientLayer *light = (CAGradientLayer *)_highlight.layer;
        UIColor *clear = [UIColor colorWithWhite:1 alpha:0];
        light.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.65].CGColor, (id)clear.CGColor,
                         (id)clear.CGColor, (id)[UIColor colorWithWhite:1 alpha:0.23].CGColor];
        light.locations = @[@0, @0.33, @0.7, @1];
        _edge = [UIView new];
        _edge.layer.cornerCurve = kCACornerCurveContinuous;
        _edge.layer.borderColor = UIColor.blackColor.CGColor;
        _edge.layer.borderWidth = 1;
        _highlight.maskView = _edge;
        [self addSubview:_highlight];

        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(environmentChanged:) name:UIAccessibilityReduceTransparencyStatusDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(environmentChanged:) name:NSProcessInfoThermalStateDidChangeNotification object:nil];
        [self environmentChanged:nil];
    }
    return self;
}

- (void)environmentChanged:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self environmentChanged:nil]; });
        return;
    }
    [self updateLensForReducedTransparency:UIAccessibilityIsReduceTransparencyEnabled()
                              thermalState:NSProcessInfo.processInfo.thermalState];
}

- (void)updateLensForReducedTransparency:(BOOL)reduced thermalState:(NSProcessInfoThermalState)thermal {
    self.backgroundColor = [UIColor colorWithRed:0.045 green:0.062 blue:0.09 alpha:reduced ? 1 : 0.28];
    BOOL useLens = !reduced && thermal < NSProcessInfoThermalStateSerious &&
        [[HUDBackdropView layerClass] instancesRespondToSelector:NSSelectorFromString(@"setZoom:")];
    if (useLens && !_lens) {
        _lens = [HUDBackdropView new];
        _lens.opaque = NO;
        _lens.backgroundColor = UIColor.clearColor;
        [_lens.layer setValue:@1.075 forKey:@"zoom"];
        // Three nested strokes feather the magnified backdrop into the undistorted centre.
        // The mask stores only coverage. The compositor supplies the live background.
        _rim = [UIView new];
        for (NSNumber *width in @[@5, @3, @1.4]) {
            UIView *stroke = [UIView new];
            stroke.layer.cornerCurve = kCACornerCurveContinuous;
            stroke.layer.borderWidth = width.doubleValue;
            stroke.layer.borderColor = [UIColor colorWithWhite:0 alpha:1 / width.doubleValue].CGColor;
            [_rim addSubview:stroke];
        }
        _lens.maskView = _rim;
        [self insertSubview:_lens belowSubview:_highlight];
        [self setNeedsLayout];
    } else if (!useLens && _lens) {
        [_lens removeFromSuperview];
        _lens = nil;
        _rim = nil;
    }
}

- (void)setCornerLimit:(CGFloat)limit {
    if (_cornerLimit == limit) return;
    _cornerLimit = limit;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect rect = self.bounds;
    CGFloat radius = MAX(0, MIN(self.cornerLimit, MIN(rect.size.width, rect.size.height) / 2));
    self.layer.cornerRadius = radius;
    _lens.frame = rect;
    _rim.frame = rect;
    for (UIView *stroke in _rim.subviews) {
        stroke.frame = rect;
        stroke.layer.cornerRadius = radius;
    }
    _highlight.frame = rect;
    _edge.frame = rect;
    _edge.layer.cornerRadius = radius;
}

- (void)stopGeometryAnimations {
    [self.layer removeAllAnimations];
    [_lens.layer removeAllAnimations];
    [_rim.layer removeAllAnimations];
    for (UIView *stroke in _rim.subviews) [stroke.layer removeAllAnimations];
    [_highlight.layer removeAllAnimations];
    [_edge.layer removeAllAnimations];
}
@end
