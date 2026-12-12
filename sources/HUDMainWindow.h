//
//  HUDMainWindow.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void IKApplyWindowPassthrough(UIView *host, BOOL passthrough);

@interface HUDMainWindow : UIWindow
@property (nonatomic) BOOL landscapePassthrough;
@end

NS_ASSUME_NONNULL_END
