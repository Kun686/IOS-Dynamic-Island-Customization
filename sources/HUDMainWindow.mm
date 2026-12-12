//
//  HUDMainWindow.mm
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import "HUDMainWindow.h"
#import "IKController.h"
#import "IKPrefs.h"

void IKApplyWindowPassthrough(UIView *host, BOOL passthrough) {
    // 横幅是另一进程的可见图层。除了 UIKit，还要让窗口服务器跳过整个窗口。
    host.userInteractionEnabled = !passthrough;
    SEL setter = NSSelectorFromString(@"setAllowsHitTesting:");
    CALayer *layer = host.layer;
    BOOL supported = [layer respondsToSelector:setter];
    if (supported) {
        auto setHitTesting = (void (*)(id, SEL, BOOL))[layer methodForSelector:setter];
        setHitTesting(layer, setter, !passthrough);
    }
    [IKPrefs log:[NSString stringWithFormat:@"touch passthrough=%d supported=%d", passthrough, supported]];
}

@implementation HUDMainWindow

+ (BOOL)_isSystemWindow { return YES; }
- (BOOL)_isWindowServerHostingManaged { return NO; }
- (void)setLandscapePassthrough:(BOOL)passthrough {
    if (_landscapePassthrough == passthrough) return;
    _landscapePassthrough = passthrough;
    IKApplyWindowPassthrough(self, passthrough);
}
- (BOOL)_ignoresHitTest { return self.landscapePassthrough; }
- (BOOL)_isSecure { return YES; }
- (BOOL)_shouldCreateContextAsSecure { return YES; }

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.landscapePassthrough) return nil;
    IKController *controller = [IKController shared];
    // 窗口铺满屏幕，但只有可见的自定义胶囊可以成为触摸目标。
    // 其他位置返回 nil，保持系统灵动岛和屏幕其他区域的事件路径。
    return [controller touchTargetAtPoint:point fromView:self];
}

@end
