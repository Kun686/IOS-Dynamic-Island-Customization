#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#include <math.h>

typedef struct { CGRect first, second; BOOL fits; } IKCoverTextLayout;

static inline NSArray<NSNumber *> *IKDiagnosticFrame(CGRect frame) {
    if (CGRectIsNull(frame) || !isfinite(frame.origin.x) || !isfinite(frame.origin.y) ||
        !isfinite(frame.size.width) || !isfinite(frame.size.height)) return @[];
    return @[@(frame.origin.x), @(frame.origin.y), @(frame.size.width), @(frame.size.height)];
}

static const CGFloat IKNotificationMinimumWidth = 200;
static const CGFloat IKNotificationMinimumHeight = 44;

// Resize first, then translate. At the minimum, restore space on the edge(s) that
// moved inward, so dragging one edge cannot push the opposite edge past its anchor.
typedef struct { CGFloat origin, length; } IKLayoutSpan;
static inline IKLayoutSpan IKAdjustSpan(CGFloat origin, CGFloat length, CGFloat near, CGFloat far,
                                 CGFloat move, CGFloat minimum, CGFloat limit) {
    CGFloat start = MAX(0, origin - near);
    CGFloat end = MIN(limit, origin + length + far);
    CGFloat size = MIN(limit, MAX(minimum, end - start));
    CGFloat shortfall = size - (end - start);
    if (shortfall > 0) {
        CGFloat inward = MAX(0, -near) + MAX(0, -far);
        start -= shortfall * (inward > 0 ? MAX(0, -near) / inward : 0.5);
    }
    return (IKLayoutSpan){MIN(limit - size, MAX(0, start + move)), size};
}

// 胶囊的圆角大于系统岛圆头时，两侧预留圆角肩部的宽度。
static inline CGFloat IKCoverWidth(CGFloat viewportWidth, CGFloat occupiedWidth, CGFloat cutoutHeight,
                                   CGFloat extraHeight, CGFloat extraWidth, CGFloat height) {
    CGFloat radiusDelta = MIN(height / 2, 36) - cutoutHeight / 2;
    CGFloat dy = radiusDelta - MAX(0, extraHeight / 2);
    CGFloat shoulder = dy > 0 ? 2 * (radiusDelta - sqrt(MAX(0, radiusDelta * radiusDelta - dy * dy))) : 0;
    return MIN(viewportWidth - 12, occupiedWidth + shoulder + MAX(0, extraWidth));
}

// 覆盖模式的通知要包住开孔，并在其下保留标题和正文两行。设置样例与实际 HUD 共用。
static inline CGRect IKNotificationCoverFrame(CGRect proposed, CGRect cutout, CGSize viewport, CGFloat occupiedWidth,
                                              CGFloat extraHeight, CGFloat extraWidth) {
    CGFloat y = MAX(0, MIN(proposed.origin.y, CGRectGetMinY(cutout)));
    CGFloat height = MIN(viewport.height - y, MAX(proposed.size.height, CGRectGetMaxY(cutout) - y + 51));
    CGFloat requiredWidth = IKCoverWidth(viewport.width, occupiedWidth, cutout.size.height, extraHeight, extraWidth, height);
    CGFloat width = MIN(viewport.width, MAX(proposed.size.width, MAX(requiredWidth, cutout.size.width + 64)));
    CGFloat cover = MIN(width, MAX(requiredWidth, cutout.size.width + 64));
    CGFloat left = MAX(0, CGRectGetMidX(cutout) + cover / 2 - width);
    CGFloat right = MIN(viewport.width - width, CGRectGetMidX(cutout) - cover / 2);
    CGFloat x = MAX(left, MIN(right, CGRectGetMidX(proposed) - width / 2));
    return CGRectMake(x, y, width, height);
}

static inline CGFloat IKHangCutoutBottom(CGRect cutout, CGRect native) {
    return MAX(CGRectGetMaxY(cutout), CGRectGetMaxY(native));
}

// 一行里放得下的文字从哪里开始画。alignment：0 靠左、1 居中、2 靠右、3 自定义。
// anchor 是“文字中心想放在哪里”，用这一行自己的坐标：岛把胶囊的中线（自定义时再加上偏移）换算过来，
// 所以居中是相对整个胶囊、也就是屏幕中线，而不是相对封面右边剩下的那块文字区域。
// 中心对不准时（左边有封面挡着、右边到了胶囊边缘）就停在这一行的边上，文字不会被挡住。
// anchor 为 NAN（没有胶囊信息）时，居中退回到按这一行自己的宽度居中
static inline CGFloat IKTextOrigin(CGFloat width, CGFloat textWidth, NSInteger alignment, CGFloat anchor) {
    CGFloat spare = MAX(0, width - textWidth);
    if (alignment == 2) return spare;
    if (alignment != 1 && alignment != 3) return 0;
    if (isnan(anchor)) return spare / 2;
    return MAX(0, MIN(spare, anchor - textWidth / 2));
}

static inline CGRect IKCoverDisc(CGSize shell, CGFloat cutout, CGFloat band) {
    CGFloat shoulder = MAX(0, (shell.width - cutout) / 2);
    CGFloat diameter = MAX(0, MIN(56, MIN(shell.height - band - 2, shoulder - 18)));
    return CGRectMake(12, (shell.height - diameter) / 2, diameter, diameter);
}

static inline CGFloat IKCoverLyricsHeight(CGFloat band, BOOL two) {
    return band + (two ? 51 : 33);
}

static inline IKCoverTextLayout IKCoverRows(CGSize shell, CGFloat band, CGFloat leading, BOOL two) {
    CGFloat width = MAX(0, shell.width - leading - 18);
    CGRect first = CGRectMake(leading, band + 6, width, 22);
    CGRect second = CGRectMake(leading, CGRectGetMaxY(first), width, 18);
    // The bottom of the row must clear the rounded shoulder, including right-aligned glyphs.
    BOOL fits = width >= 18 && shell.height >= IKCoverLyricsHeight(band, two);
    return (IKCoverTextLayout){first, second, fits};
}
