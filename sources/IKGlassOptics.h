#pragma once
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>

typedef struct {
    CGFloat thickness, refractiveIndex, strength, edgeWidth, dispersion;
} IKGlassOptics;

static inline IKGlassOptics IKDefaultGlassOptics(void) {
    IKGlassOptics optics = {6, 1.333, 1, 6, 0};
    return optics;
}
