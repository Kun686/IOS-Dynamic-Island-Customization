#import <UIKit/UIKit.h>
#import "IKCoverLayout.h"

extern NSString *const IKSystemIslandDidChangeNotification;
// 一条横屏横幅不再显示（飞完、队满被丢、被清空）时发出，userInfo 里 token 是它的编号。通知源据此解除这条通知的补图关联
#define IKNotificationPresentationDidEndNotification @"IKNotificationPresentationDidEnd"

// 飞行横幅和岛上的通知使用独立的令牌范围。补图和展示日志沿用创建时的路由。
static const NSTimeInterval IKNotificationPreviewLeaseSeconds = 8;
static const NSUInteger IKFlyTokenBase = (NSUInteger)1 << 40;

// 系统岛此刻的实际位置，来自 SpringBoard 的 SBSSystemApertureLayoutMonitor。
// 覆盖模式用它决定胶囊至少要多宽；系统岛展开（长按、来电等）时胶囊让开。
// 系统里没有这个类，或者连接被拒绝时，frames 一直是 nil，控制器改按最宽的情况留宽度
@interface IKSystemIslandMonitor : NSObject
+ (instancetype)shared;
- (void)start;
- (void)stop;
@property (nonatomic, copy, readonly) NSArray<NSValue *> *frames;
// SpringBoard 的回调入口（在它自己的队列上）；模拟器里的验证 App 也用它来模拟系统岛的变化
- (void)systemApertureLayoutDidChange:(NSArray *)frames;
@end

// 状态机：决定岛现在显示什么。优先级：通知 > 音乐 > 隐藏
@class IKIslandView;
@interface IKController : NSObject
+ (instancetype)shared;
// 宿主（悬浮 HUD 进程的根视图）准备好后调用一次。container 应铺满屏幕、背景透明
- (void)attachToContainerView:(UIView *)container;

// 宿主在横屏等不适合显示时置为 YES，岛会收起；设置后需调用 refresh
@property (nonatomic) BOOL suspended;
// 屏幕方向，由宿主在方向变化时设置。横屏时岛不显示；打开了“横屏时消息飞过屏幕”的话，通知改成从屏幕上方飞过
@property (nonatomic) UIInterfaceOrientation orientation;
@property (nonatomic, weak) UIView *landscapeContainer;
- (void)refresh;

// 可见胶囊和珠子接收触摸，其余区域继续走系统事件路径。
- (UIView *)touchTargetAtPoint:(CGPoint)point fromView:(UIView *)source;

// 该应用的通知是否由岛接管
- (BOOL)shouldTakeBundle:(NSString *)bundleID;
- (BOOL)acceptsOrdinaryPreview:(NSString *)bundleID;
// A consumed preview, including one suppressed during capture, needs no avatar.
- (BOOL)consumeBeadPreview:(NSString *)bundle title:(NSString *)title subtitle:(NSString *)subtitle
                  message:(NSString *)message bulletinID:(NSString *)bulletinID token:(NSUInteger *)token;
// avatar：发送者头像，没有就传 nil，会改用应用图标
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID
                           appName:(NSString *)appName
                             title:(NSString *)title
                           message:(NSString *)message
                            avatar:(UIImage *)avatar;
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID
                           appName:(NSString *)appName
                             title:(NSString *)title
                           message:(NSString *)message
                            avatar:(UIImage *)avatar
                    avatarIsSender:(BOOL)avatarIsSender;
// A landscape item can wait briefly for a known, authorized sender link before entering the screen.
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait;
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait bulletinID:(NSString *)bulletinID;
- (NSUInteger)showNotificationWithBundle:(NSString *)bundleID appName:(NSString *)appName
                                  title:(NSString *)title subtitle:(NSString *)subtitle message:(NSString *)message avatar:(UIImage *)avatar
                         avatarIsSender:(BOOL)avatarIsSender awaitingPortrait:(BOOL)awaitingPortrait bulletinID:(NSString *)bulletinID;
// Returns YES when the removal matches the live delivery, including a single-feed removal.
- (BOOL)removeNotificationForBundle:(NSString *)bundleID bulletinID:(NSString *)bulletinID fromSingleFeed:(BOOL)singleFeed;
- (void)setPreviewScreenLocked:(BOOL)locked;
// 更新当前通知的图片，保持原有停留时间和入场动画。
- (BOOL)isCurrentNotificationToken:(NSUInteger)token;
- (BOOL)updateNotificationImage:(UIImage *)image isSender:(BOOL)isSender token:(NSUInteger)token;
- (BOOL)updateNotificationAvatar:(UIImage *)avatar
                        forBundle:(NSString *)bundleID
                            title:(NSString *)title
                          message:(NSString *)message
                            token:(NSUInteger)token;
- (void)updateNotificationAvatar:(UIImage *)avatar
                        forBundle:(NSString *)bundleID
                            title:(NSString *)title
                          message:(NSString *)message;
@end
