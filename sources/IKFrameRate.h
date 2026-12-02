#pragma once
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

// Prefer the built-in display's peak during motion. Core Animation can still
// select a sustainable rate for power, temperature and accessibility.
static inline CAFrameRateRange IKMotionFrameRate(NSInteger maximum) API_AVAILABLE(ios(15.0)) {
    float peak = maximum > 0 ? maximum : 60;
    return CAFrameRateRangeMake(MIN(30.0f, peak), peak, peak);
}

static inline void IKAddAnimation(CALayer *layer, CAAnimation *animation, NSString *key) {
    if (@available(iOS 15.0, *))
        animation.preferredFrameRateRange = IKMotionFrameRate(UIScreen.mainScreen.maximumFramesPerSecond);
    [layer addAnimation:animation forKey:key];
}
