#import <UIKit/UIKit.h>
#import "HUDBackdropView.h"

typedef NS_ENUM(NSInteger, IKState) {
    IKStateHidden = 0,
    IKStateMusicCompact,
    IKStateLyric,
    IKStateNotif,
    IKStateLyricHang,   // 悬挂歌词：矮一点的胶囊，左边方形封面、右边音柱，开孔正下方一行居中的小字歌词
    IKStateRecord,      // 录屏中、没有音乐和通知时：左边闪烁的红点，右边录制时长
};

// 圆角矩形（宽 w、高 h、圆角 r）的边上，从顶部中点顺时针走过全长 p 倍的那个点相对中心的角度，
// 12 点方向为 -π/2，顺时针增大，取值 [-π/2, 3π/2]。进度环的遮罩按它张开
FOUNDATION_EXTERN CGFloat IKRingAngle(CGFloat w, CGFloat h, CGFloat r, CGFloat p);

// 圆形封面，可匀速旋转、暂停和继续
@interface IKCoverView : UIView
@property (nonatomic, strong) UIImage *image;
@property (nonatomic, strong) UIColor *accent;
// YES：显示成圆角方形的专辑图（悬挂歌词用），去掉中间的孔、转回正位且不转
@property (nonatomic) BOOL squared;
- (void)setSpinning:(BOOL)spinning period:(double)seconds;
@end

// 黑色胶囊。覆盖模式下盖在开孔上，内容只放在开孔两侧和下方
@interface IKIslandView : UIView
@property (nonatomic) BOOL liquidGlass;
@property (nonatomic, readonly, strong) IKGlassSurface *glassSurface; // 经典主题下为 nil
// 原生岛在父视图坐标系中的占位。玻璃覆盖原生岛时遮住系统自己的封面和音柱。
@property (nonatomic) CGRect nativeIslandFrame;
@property (nonatomic) BOOL hasNativeActivity;
@property (nonatomic) IKState state;
@property (nonatomic) NSInteger lyricLines;
@property (nonatomic) NSInteger lyricAlignment;   // 0 左、1 中（按整个胶囊的中线）、2 右、3 自定义
@property (nonatomic) CGFloat lyricOffsetX;       // 自定义：文字中心相对胶囊中线的偏移，正数向右
@property (nonatomic) CGFloat lyricOffsetY;       // 自定义：上下偏移，正数向下
@property (nonatomic) CGFloat cutoutWidth;
// 覆盖模式下，开孔下沿在本视图坐标里的位置；文字要放到它下面
@property (nonatomic) CGFloat cutoutBand;
@property (nonatomic) BOOL coversCutout;   // YES：盖在开孔上，内容要避让；NO：独立胶囊，自由布局
// 贴合原生岛（0.6.9）：> 0 表示胶囊现在是“原生岛四周各外扩这么多”的外形（紧凑态、悬挂歌词）。
// 这时开孔上沿在本视图里的位置就是 fitInset，封面和音柱放进开孔两侧那两小块，圆角和原生岛的圆头同心
@property (nonatomic) CGFloat fitInset;
// 点的位置是不是落在录屏小红点附近（放歌同时录屏时，点红点让开去点系统的录屏指示）
- (BOOL)recordDotHit:(CGPoint)point;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, readonly) IKCoverView *cover;

// 文字外观。歌名和歌词各用各的颜色
@property (nonatomic, strong) UIColor *lyricColor;
@property (nonatomic, strong) UIColor *lyricBaseColor; // nil uses the theme's unsung text color
@property (nonatomic, strong) UIColor *titleColor;
@property (nonatomic, strong) UIColor *artistColor;
@property (nonatomic, strong) UIColor *ringColor;
@property (nonatomic, strong) UIColor *notifTitleColor;
@property (nonatomic, strong) UIColor *notifMessageColor;
@property (nonatomic) NSInteger lyricEffect;   // 0 无；1 逐行填色；2 淡入
@property (nonatomic) CGFloat lyricFontSize;
@property (nonatomic) NSInteger lyricFontStyle; // 0 system, 1 light, 2 heavy, 3 outline

// 通知：第一行标题，第二行正文。过长时截断
- (void)setNotifTitle:(NSString *)title message:(NSString *)message;
// 播放器没有上报歌词时：第一行歌名，第二行歌手。不填色，过长时来回滚动
- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle playing:(BOOL)playing;
// 一句带时间的歌词：可见歌词一起换句，在播行在 lineDuration 内从左到右填色，
// 过长的歌词跟着填色进度向左滚动。双行时歌名与可用的歌手信息显示在歌词上方。
// lineDuration <= 0 表示没有时间信息，填色模式下只显示底色
- (void)setLyric:(NSString *)lyric title:(NSString *)title
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing;
// words：这一句里每个字的时间（相对这一句开始，秒）：start、end、location、length。有它时填色按字走，没有时整句匀速
- (void)setLyric:(NSString *)lyric title:(NSString *)title words:(NSArray<NSDictionary *> *)words
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing;
- (void)setLyric:(NSString *)lyric title:(NSString *)title artist:(NSString *)artist words:(NSArray<NSDictionary *> *)words
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing;
- (void)setUpcomingLyric:(NSString *)lyric title:(NSString *)title artist:(NSString *)artist;
- (void)setLyricContextBefore:(NSArray<NSString *> *)before after:(NSArray<NSString *> *)after;
- (void)setLyricContextBefore:(NSArray<NSString *> *)before after:(NSArray<NSString *> *)after
                   lineNumber:(NSUInteger)number playSession:(NSString *)session;
- (void)invalidateLyricProgress;

// 播放诊断使用视图的实际排版结果。低位对应第一行，第二位对应第二行。
@property (nonatomic, readonly) NSUInteger hiddenTextRows;
@property (nonatomic, readonly, getter=isTextContentVisible) BOOL textContentVisible;
@property (nonatomic, readonly) BOOL showsLyricText;
- (NSDictionary *)playbackGeometryForLyricRow:(NSUInteger)row;

// round：YES 时按头像显示成圆形，NO 时按应用图标显示成圆角方形
- (void)setNotifIcon:(UIImage *)icon appName:(NSString *)app round:(BOOL)round;
- (void)setBarsAnimating:(BOOL)on;

// 悬挂歌词里的封面：YES 是不转的圆角方形专辑图，NO 是和其他状态一样会转的圆形唱片
@property (nonatomic) BOOL hangSquareCover;

// 流光描边：沿胶囊边缘旋转的渐变描边（画在胶囊里面、贴着边）。
// 呼吸背光：胶囊下方一团模糊的光，一呼一吸；它画在胶囊外面，是放在胶囊父视图里、跟着胶囊走的另一个视图。
// glowColors 是这两样用的颜色（2–6 个），glowSeconds 是描边转一圈的秒数
@property (nonatomic) BOOL glowBorder;
@property (nonatomic) BOOL glowBacklight;
@property (nonatomic) CGFloat backlightRadius;   // 呼吸最亮时的阴影半径，16…48 pt
@property (nonatomic, copy) NSArray<UIColor *> *glowColors;
@property (nonatomic) double glowSeconds;

// 录屏：recording 为 YES 时，音乐状态的胶囊里在音柱左边多一个闪烁的小红点；
// IKStateRecord 状态显示红点和 recordElapsed（秒）格式化成的时长
@property (nonatomic) BOOL recording;
@property (nonatomic) NSTimeInterval recordElapsed;

// 播放进度环：沿胶囊边缘从顶部中点顺时针走，走满一圈表示这首歌播完。
// 胶囊形变时环跟着胶囊一起变（同一个动画），开关时淡入淡出
@property (nonatomic) BOOL showsProgress;
@property (nonatomic) CGFloat progress; // 0...1

// 通知出现时的过渡：图标从小弹到位，文字依次上滑淡入。delay 秒之后开始，开始前各元素保持不可见
- (void)playNotifEntrance;
- (void)playNotifEntranceAfter:(NSTimeInterval)delay;

// 封面、文字、音柱和进度环的透明度，不影响黑色胶囊本身。收进开孔之前先把内容隐去
@property (nonatomic) CGFloat contentAlpha;
// 校准用：只画描边，不填充，方便和真正的系统岛对齐
@property (nonatomic) BOOL outlineOnly;
// 停掉胶囊和内容层上还在跑的形变、透明度动画（不影响歌词填色和封面旋转）
- (void)stopAnimations;
// 只停胶囊外形（和跟着它的进度环）的形变动画，透明度渐变照常走完
- (void)stopShellAnimations;
// Retarget the live glass shell, retaining its current deformation and velocity.
- (void)prepareForGlassStyleChange;
- (void)morphGlassToFrame:(CGRect)frame NS_SWIFT_NAME(morphGlass(to:));
- (void)cancelGlassMorph;
- (void)beginFollowingShell;
- (void)endFollowingShell;
- (void)hideContentImmediately;
// 换一类内容（音乐 ↔ 通知）前调用：旧内容留一张快照淡出，真正的内容先隐去，等过渡把新内容淡入
- (void)crossfadeContent;
// 手指按在岛上：内容压到 0.96；松开：带一点超调弹回去
@property (nonatomic) BOOL pressed;
// 点击或长按后给一个轻微回弹，确认交互已经被悬浮进程收到。
- (void)playInteractionPulse;
@end

// A local presentation of one already recognized code. The owner handles taps
// and releases the stage at the end of its return animation.
typedef NS_ENUM(NSInteger, IKCodeDisplayStyle) {
    IKCodeDisplayStyleBeads = 0, IKCodeDisplayStyleReel = 1, IKCodeDisplayStyleFilm = 2,
    IKCodeDisplayStyleNeon = 3, IKCodeDisplayStyleOrbit = 4, IKCodeDisplayStyleMatrix = 5,
    IKCodeDisplayStyleEnvelope = 6, IKCodeDisplayStyleGhost = 7, IKCodeDisplayStyleLock = 8,
    IKCodeDisplayStyleRabbit = 9, IKCodeDisplayStyleRibbon = 10, IKCodeDisplayStyleBubble = 11,
    IKCodeDisplayStylePennants = 12
};
static inline IKCodeDisplayStyle IKCodeStyleForValue(NSInteger value) {
    return value >= IKCodeDisplayStyleBeads && value <= IKCodeDisplayStylePennants ? (IKCodeDisplayStyle)value : IKCodeDisplayStyleBeads;
}
typedef NS_ENUM(NSInteger, IKCodePlacement) {
    IKCodePlacementAutomatic, IKCodePlacementBelowIsland, IKCodePlacementTopCorner
};
static inline IKCodePlacement IKCodePlacementForValue(NSInteger value) {
    return value == IKCodePlacementBelowIsland || value == IKCodePlacementTopCorner ? (IKCodePlacement)value : IKCodePlacementAutomatic;
}
@interface IKCodeBeadsView : UIView
- (instancetype)initWithCode:(NSString *)code tint:(UIColor *)tint classic:(BOOL)classic
                    duration:(NSTimeInterval)duration reduceMotion:(BOOL)reduceMotion;
- (instancetype)initWithCode:(NSString *)code tint:(UIColor *)tint classic:(BOOL)classic
                    duration:(NSTimeInterval)duration reduceMotion:(BOOL)reduceMotion style:(IKCodeDisplayStyle)style;
@property (nonatomic, readonly) IKCodeDisplayStyle style;
@property (nonatomic, readonly, copy) NSString *code;
@property (nonatomic, copy) void (^onTap)(void);
@property (nonatomic, copy) BOOL (^onOpenSource)(void);
@property (nonatomic, copy) void (^onEnd)(void);
@property (nonatomic, copy) BOOL (^canBegin)(void);
@property (nonatomic) CGFloat islandBottom;
@property (nonatomic) CGFloat islandCenterX;
@property (nonatomic) CGRect occupiedIsland;
@property (nonatomic) IKCodePlacement placement;
// The inline animation sample ends with a preview receipt.
@property (nonatomic) BOOL demonstratesCopy;
- (void)layoutInContainer:(UIView *)container orientation:(UIInterfaceOrientation)orientation;
- (void)start;
- (void)showCopied;
- (void)showCopyInProgress;
- (void)showCopyReceipt:(NSString *)message;
- (void)showCopyFailure;
- (void)showCopyIssue:(NSString *)message;
- (void)offerForegroundCopy:(NSString *)message;
- (void)retract;
- (void)clear;
@end

#pragma mark - 横屏时飞过屏幕的消息（0.7.11）

// 一条飞过屏幕的消息：半透明的胶囊，左边头像或应用图标，右边“标题  正文”一行
// 横幅飞过时的动画（用户 #305）。不管哪一种，横幅都是从右到左匀速飞，装饰和小动作加在这上面，
// 所以“同一行不追尾、三行排队”的算法不变，只是把装饰占的长度也算进去
typedef NS_ENUM(NSInteger, IKFlyStyle) {
    IKFlyStylePlain = 0,   // 简洁：只是飞过去（0.7.11 到 0.7.15 的样子）
    IKFlyStyleComet = 1,   // 彗星：横幅发着光，身后拖一条渐隐的光尾，带几粒星屑
    IKFlyStylePlane = 2,   // 纸飞机：一架小纸飞机用细线牵着横幅飞，飞机和横幅各自轻轻起伏
    IKFlyStyleBounce = 3,  // 跳跳：一路小跳着过去，落地时压扁一下、图标晃一晃；同时在场的几条一起跳
    IKFlyStyleRandom = 4,  // 保留旧偏好里的“每条随机”
    IKFlyStyleEcho = 5,    // 声波：横幅尾部送出逐渐舒展、消失的弧线
};

@interface IKFlyByItem : UIView
@property (nonatomic, readonly) IKFlyStyle style;
// 彗星的光、光尾和星屑的颜色。nil 时用标题的颜色
@property (nonatomic, strong) UIColor *tint;
@property (nonatomic, readonly) NSInteger lane;      // 第几行（0 起）；还在排队时是 -1
@property (nonatomic, readonly) BOOL pending;        // 等头像或空行，尚未起飞
@property (nonatomic, readonly, getter=isLive) BOOL live;   // 在排队或者在飞：晚到的头像还能换上去
@property (nonatomic) NSUInteger token;              // 控制器给这条消息的编号，舞台不用它
- (void)setIcon:(UIImage *)icon round:(BOOL)round;
@end

// 横屏时岛不显示，消息改成从屏幕上方飞过（用户 #278）：从右边进、左边出，匀速；
// 舞台带一层左右渐变的遮罩，所以每一条靠近两侧边缘时是渐渐透明的。舞台不接收触摸，不挡游戏和视频的操作
@interface IKFlyByStage : UIView
@property (nonatomic) CGFloat topInset;
@property (nonatomic) BOOL liquidGlass;
@property (nonatomic) CGFloat glassTintPercent;
// 之后新来的横幅用哪种动画（默认 IKFlyStylePlain）。已经在飞的和排队的不变
@property (nonatomic) IKFlyStyle style;
// 按屏幕方向摆好舞台。container 没有跟着屏幕转（宽 < 高）时舞台自己转 90°，里面的坐标按横屏算
- (void)layoutInContainer:(UIView *)container orientation:(UIInterfaceOrientation)orientation;
// 放出一条。所有横幅用同一个速度（最宽的那种横幅 duration 秒飞过整个屏幕），所以同一行里后面的追不上前面的。
// 前一条的尾巴还没完全进场时排到下一行，最多三行；三行都占着就排队等空行，队里最多 6 条，再多就丢掉排得最久的。
// 舞台没有宽度（还没摆好）时返回 nil
- (IKFlyByItem *)flyIcon:(UIImage *)icon round:(BOOL)round title:(NSString *)title message:(NSString *)message
              titleColor:(UIColor *)titleColor messageColor:(UIColor *)messageColor duration:(NSTimeInterval)duration;
- (IKFlyByItem *)flyIcon:(UIImage *)icon round:(BOOL)round title:(NSString *)title message:(NSString *)message
              titleColor:(UIColor *)titleColor messageColor:(UIColor *)messageColor duration:(NSTimeInterval)duration
        awaitingPortrait:(BOOL)awaitingPortrait;
- (void)updateIcon:(UIImage *)image round:(BOOL)round forItem:(IKFlyByItem *)item;
- (void)removeAllItems;
@property (nonatomic, readonly) NSUInteger droppedCount;   // 因为队满被丢掉的条数（累计）
// 排队的横幅真正起飞时调用（直接起飞的不调用，flyIcon 的返回值已经说明了）
@property (nonatomic, copy) void (^queuedItemLaunched)(IKFlyByItem *item);
// 一条横幅不再显示时调用，每条只调一次：飞完、队满被丢、被 removeAllItems 清掉
@property (nonatomic, copy) void (^itemEnded)(IKFlyByItem *item);
@end
