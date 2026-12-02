#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Only discrete transitions opt in. Decorative loops and playback-driven
// animations use Core Animation's default scheduling.
static inline CAFrameRateRange IKMotionFrameRate(NSInteger maximum, NSProcessInfoThermalState thermal) API_AVAILABLE(ios(15.0)) {
    float peak = maximum > 0 ? maximum : 60;
    if (thermal >= NSProcessInfoThermalStateSerious) peak = MIN(30.0f, peak);
    return CAFrameRateRangeMake(MIN(30.0f, peak), peak, peak);
}

static inline void IKAddTransition(CALayer *layer, CAAnimation *animation, NSString *key) {
    if (@available(iOS 15.0, *))
        animation.preferredFrameRateRange = IKMotionFrameRate(UIScreen.mainScreen.maximumFramesPerSecond, NSProcessInfo.processInfo.thermalState);
    [layer addAnimation:animation forKey:key];
}
