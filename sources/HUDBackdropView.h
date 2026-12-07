//
//  HUDBackdropView.h
//  TrollSpeed
//
//  Created by Lessica on 2024/1/25.
//

#import <UIKit/UIKit.h>
#import "IKGlassOptics.h"

NS_ASSUME_NONNULL_BEGIN

@interface HUDBackdropView : UIView

@end

// 材质放在文字和控件的下方。状态只描述所选的渲染路径。
FOUNDATION_EXPORT NSNotificationName const IKGlassMaterialDidChange;
@interface IKGlassSurface : UIView
- (instancetype)initWithFrame:(CGRect)frame staticMaterial:(BOOL)staticMaterial;
@property (nonatomic) CGFloat cornerLimit;
@property (nonatomic) CGFloat tintPercent;
@property (nonatomic) IKGlassOptics optics;
@property (nonatomic) CGFloat refractionWidth;
// System capsule in the surface's coordinates. CGRectZero for isolated previews.
@property (nonatomic) CGRect nativeCapsule;
@property (nonatomic) BOOL geometryTransition;
@property (nonatomic, readonly) NSProcessInfoThermalState thermalState;
@property (nonatomic) CGFloat surfaceStrain; // signed rate of stretch, normalized to -1...1
@property (nonatomic, readonly, nullable) NSString *materialStatus;
@property (nonatomic, readonly, nullable) NSString *fallbackReason;
// UIKit spring transitions provide the presentation geometry on each display tick.
- (void)updateMaterialEdgesForSize:(CGSize)size cornerRadius:(CGFloat)radius;
- (void)stopGeometryAnimations;
- (void)ripple;
@end

NS_ASSUME_NONNULL_END
