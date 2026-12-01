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

// 局部衬底只放在玻璃音乐文字背后，左右各留 6 pt 供渐变过渡。
@interface IKMusicTextBackdrop : UIView
@end

// 材质放在文字和控件的下方。状态只描述所选的渲染路径。
FOUNDATION_EXPORT NSNotificationName const IKGlassMaterialDidChange;
@interface IKGlassSurface : UIView
- (instancetype)initWithFrame:(CGRect)frame staticMaterial:(BOOL)staticMaterial;
@property (nonatomic) CGFloat cornerLimit;
@property (nonatomic) CGFloat tintPercent;
@property (nonatomic) CGFloat refractionWidth;
@property (nonatomic) BOOL geometryTransition;
@property (nonatomic, readonly, nullable) NSString *materialStatus;
- (void)stopGeometryAnimations;
- (void)ripple;
@end

NS_ASSUME_NONNULL_END
