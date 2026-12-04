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

static inline IKGlassOptics IKMinimumGlassOptics(void) {
    IKGlassOptics optics = {0, 1, 0, 2, 0};
    return optics;
}

static inline IKGlassOptics IKMaximumGlassOptics(void) {
    IKGlassOptics optics = {24, 1.7, 2, 20, 1};
    return optics;
}

static inline CGFloat IKBoundOptic(CGFloat value, CGFloat low, CGFloat high, CGFloat fallback) {
    return isfinite(value) ? MIN(high, MAX(low, value)) : fallback;
}

static inline IKGlassOptics IKValidatedGlassOptics(IKGlassOptics value) {
    IKGlassOptics low = IKMinimumGlassOptics(), high = IKMaximumGlassOptics(), defaults = IKDefaultGlassOptics();
    value.edgeWidth = IKBoundOptic(value.edgeWidth, low.edgeWidth, high.edgeWidth, defaults.edgeWidth);
    value.thickness = IKBoundOptic(value.thickness, low.thickness, high.thickness, defaults.thickness);
    value.refractiveIndex = IKBoundOptic(value.refractiveIndex, low.refractiveIndex, high.refractiveIndex, defaults.refractiveIndex);
    value.strength = IKBoundOptic(value.strength, low.strength, high.strength, defaults.strength);
    value.dispersion = IKBoundOptic(value.dispersion, low.dispersion, high.dispersion, defaults.dispersion);
    return value;
}

static inline BOOL IKEqualGlassOptics(IKGlassOptics a, IKGlassOptics b) {
    return a.thickness == b.thickness && a.refractiveIndex == b.refractiveIndex &&
        a.strength == b.strength && a.edgeWidth == b.edgeWidth && a.dispersion == b.dispersion;
}
