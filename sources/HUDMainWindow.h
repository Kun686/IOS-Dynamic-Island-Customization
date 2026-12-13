//
//  HUDMainWindow.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void IKApplyWindowPassthrough(UIView *host, BOOL passthrough);

// A banner may be attached long after the window was registered.
static inline BOOL IKLayerTreeAcceptsTouches(CALayer *layer, BOOL accepts) {
    SEL setter = NSSelectorFromString(@"setAllowsHitTesting:");
    BOOL supported = [layer respondsToSelector:setter];
    if (supported) {
        void (*setHitTesting)(id, SEL, BOOL) = (void (*)(id, SEL, BOOL))[layer methodForSelector:setter];
        setHitTesting(layer, setter, accepts);
    }
    for (CALayer *child in layer.sublayers) IKLayerTreeAcceptsTouches(child, accepts);
    return supported;
}

@interface HUDMainWindow : UIWindow
@property (nonatomic) BOOL landscapePassthrough;
@end

@interface HUDLandscapeWindow : HUDMainWindow
@end

NS_ASSUME_NONNULL_END
