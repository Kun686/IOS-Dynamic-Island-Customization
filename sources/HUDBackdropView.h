//
//  HUDBackdropView.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/25.
//

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface HUDBackdropView : UIView

@end

// 只有边带取样背景。整块材质放在文字和控件的下方。
@interface IKGlassSurface : UIView
@property (nonatomic) CGFloat cornerLimit;
- (void)stopGeometryAnimations;
@end

NS_ASSUME_NONNULL_END
