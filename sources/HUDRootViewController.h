//
//  HUDRootViewController.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/24.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface HUDRootViewController: UIViewController
@property (nonatomic, copy, nullable) void (^landscapeChanged)(BOOL landscape);
+ (BOOL)passthroughMode;
- (void)resetLoopTimer;
- (void)stopLoopTimer;
@end

NS_ASSUME_NONNULL_END
