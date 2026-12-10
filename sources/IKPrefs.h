#import <UIKit/UIKit.h>
#import "IKGlassOptics.h"

#define IKPrefsPath @"/var/mobile/Library/Preferences/com.islandkit.prefs.plist"
#define IKPrefsHUDChangedDarwin "com.islandkit.prefs/hud-changed"
#define IKPrefsChangedDarwin "com.islandkit.prefs/changed"
// 设置界面点了某个过渡动画：悬浮进程用当前配置把“出现 → 停留 → 收起”演示一遍
#define IKDemoTransitionDarwin "com.islandkit.demo/transition"
#define IKBeadCopyTestDarwin "com.islandkit.beads/copy-test"

// Identifiers in this preference are case-insensitive, including on migration.
static inline NSArray<NSString *> *IKBeadSourceIDs(void) {
    return @[@"com.apple.mobilesms", @"com.apple.mobilemail", @"com.google.gmail",
             @"com.microsoft.office.outlook", @"com.tencent.qqmail", @"com.netease.mailmaster"];
}
#define IKDataDir @"/var/mobile/Library/IslandKit"
#define IKForegroundCopyDirectory [NSURL fileURLWithPath:[IKDataDir stringByAppendingPathComponent:@"CodeCopy"] isDirectory:YES]
#define IKPlaybackDirectoryName "Playback"

// 系统各层在 SpringBoard 里的场景层级（iOS 16.6 的 SpringBoard.framework 里读到的常量）：
//   系统岛的内容（专辑图、波形等）    10000002
//   开孔处的黑色遮罩和隐私指示灯      11000002
// 悬浮窗用 10000010 就已经在系统岛内容之上、遮罩之下。
#define IKWindowLevelStandard   10000010.0
#define IKWindowLevelHigher    100000000.0
#define IKWindowLevelHighest  2147483000.0

typedef struct {
    CGFloat top, left, bottom, right;
    CGFloat x, y;
} IKCapsuleAdjustment;

@interface IKPrefs : NSObject
+ (instancetype)shared;
- (void)reload;

@property (nonatomic) BOOL enabled;
@property (nonatomic) BOOL notifEnabled;
@property (nonatomic) BOOL beadsEnabled, beadHaptics, beadHideCaptured, beadTapCopy;
@property (nonatomic) BOOL beadCopyInForeground;
@property (nonatomic, readonly) BOOL beadCopyVerified;
@property (nonatomic, copy) NSSet<NSString *> *beadSources;
@property (nonatomic) NSInteger beadStay, beadColorMode, codeStyle;
@property (nonatomic) NSInteger codePlacement;
@property (nonatomic, strong) UIColor *beadColor;
@property (nonatomic) BOOL lyricEnabled;
@property (nonatomic) BOOL spinEnabled;
@property (nonatomic) BOOL pauseStopsSpin;
@property (nonatomic) NSInteger lyricLines;      // 1 或 2
@property (nonatomic) BOOL showPastLyrics;
@property (nonatomic) NSInteger lyricAlignment;  // 0 左、1 中（按整个胶囊的中线）、2 右、3 自定义
@property (nonatomic) CGFloat lyricOffsetX;      // 自定义：文字中心相对胶囊中线的左右偏移，正数向右
@property (nonatomic) CGFloat lyricOffsetY;      // 自定义：上下偏移，正数向下
// 默认播放样式（plist 键 defaultMusicView）：0 歌词态；1 紧凑态；2 悬挂歌词（贴在岛下沿的一行小字）
@property (nonatomic) NSInteger musicStyle;
@property (nonatomic) BOOL defaultCompact;       // musicStyle == 1
@property (nonatomic) BOOL recordIndicator;
@property (nonatomic) BOOL landscapeFly;         // 横屏时消息从屏幕上方渐变透明飞过（默认开）
@property (nonatomic) NSInteger landscapeFlyStyle;   // 0 简洁 / 1 彗星 / 2 纸飞机 / 3 跳跳 / 4 每条随机 / 5 声波
@property (nonatomic) double landscapeFlyOpacity;    // 整条横幅的不透明度，0…100
@property (nonatomic) BOOL liquidGlass;
@property (nonatomic) CGFloat glassTintPercent;
@property (nonatomic) CGFloat landscapeGlassTintPercent;
@property (nonatomic) IKGlassOptics glassOptics;
// Values contain IKCapsuleAdjustment in points, relative to automatic layout.
@property (nonatomic, copy) NSDictionary<NSString *, NSValue *> *capsuleLayouts;
// 贴合原生岛：覆盖模式下系统岛显示自己的音乐活动时，紧凑态和悬挂歌词改成和它同心的外形（默认开）
@property (nonatomic) BOOL fitSystemIsland;      // 录屏时在岛上提示（默认开）
@property (nonatomic) BOOL netLyrics;            // 联网匹配逐句歌词时间轴（0.6.8 起默认关，用户要的是播放器原生同步）
@property (nonatomic) BOOL netUpcomingLyrics;
@property (nonatomic) BOOL wechatLinkedAvatar;
@property (nonatomic) BOOL wechatWorkLinkedAvatar;
@property (nonatomic, copy) NSString *douyinAvatarHost;
@property (nonatomic) BOOL wechatAutoAvatar;     // 微信：自动向系统要发送者头像（默认开）
// 流光描边和呼吸背光
@property (nonatomic) BOOL glowBorder;           // 沿胶囊边缘旋转的渐变描边（默认关）
@property (nonatomic) BOOL glowBacklight;        // 胶囊下方一呼一吸的弥散背光（默认关）
@property (nonatomic) CGFloat backlightRadius;
@property (nonatomic) NSInteger glowPreset;      // 0 极光 / 1 霓虹 / 2 日落 / 3 冰蓝 / 4 彩虹 / 5 跟随封面
@property (nonatomic) double glowSeconds;        // 描边转一圈用时，2…12 秒，默认 5
@property (nonatomic) double spinSeconds;        // 转一圈用时
@property (nonatomic) double notifDuration;      // 通知停留秒数
@property (nonatomic, copy) NSSet<NSString *> *notifApps;
@property (nonatomic, strong) UIColor *accent;
@property (nonatomic, strong) UIColor *notifTitleColor;
@property (nonatomic, strong) UIColor *notifMessageColor;

// 开孔（系统岛待机时的黑色胶囊）在竖屏坐标里的位置和大小。默认按机型识别，可在设置里微调
@property (nonatomic) CGFloat islandTop;
@property (nonatomic) CGFloat cutoutWidth;
@property (nonatomic) CGFloat cutoutHeight;

// 覆盖模式下，胶囊比开孔多出来的量：宽、高各自的总和（两侧平分），以及整体上下偏移
@property (nonatomic) CGFloat coverExtraWidth;   // 默认 3
@property (nonatomic) CGFloat coverExtraHeight;  // 默认 3
@property (nonatomic) CGFloat coverOffsetY;      // 默认 0。只在覆盖模式下起作用
// 覆盖模式的紧凑态按自己的排版在开孔两侧各伸出多少，默认 66（只能在 plist 里改）。
// 实际宽度还会被加宽到盖住系统岛，见 IKController 的 coverWidthNeededForHeight:
@property (nonatomic) CGFloat coverCompactSide;
// 校准：在这个时刻（Unix 时间）之前，悬浮进程在开孔位置画出覆盖范围的描边
@property (nonatomic) double calibrateUntil;

// 过渡动画。0 回弹下落；1 柔和滑入；2 淡入；3 缩放弹出；4 果冻
@property (nonatomic) NSInteger transitionStyle;
// 悬浮窗层级。0 自动（覆盖模式用最高、下挂模式用标准）；1 更高；2 最高。
// 改动后悬浮进程会立即按新层级重新挂载窗口
@property (nonatomic) NSInteger windowLevelBoost;
+ (double)windowLevelFromFile;

// 往 /var/mobile/Library/IslandKit/island.log 追加一行诊断信息
+ (void)log:(NSString *)message;

// 悬浮进程自己改一个配置项（例如点按切换后的播放样式）：写回配置文件，并发 IKPrefsHUDChangedDarwin 让设置 App 跟着刷新。
// 悬浮进程是 root，原子写会换成一个归 root 的新文件，设置 App（mobile）就再也写不进去，所以写完把属主和权限改回原样
+ (BOOL)writeValue:(id)value forKey:(NSString *)key;

// 显示位置。0：挂在系统岛下方（默认，不遮挡系统岛和状态栏时间）；1：盖在系统岛上
@property (nonatomic) NSInteger placement;
@property (nonatomic) BOOL progressRing;         // 播放进度沿胶囊边缘走一圈

// 颜色模式。0：用强调色；1：跟随专辑封面；2：自定义；3：默认白色（只用于歌名）
@property (nonatomic) NSInteger lyricColorMode;
@property (nonatomic) NSInteger lyricBaseColorMode;
@property (nonatomic, strong) UIColor *lyricBaseColor;
@property (nonatomic) NSInteger titleColorMode;
@property (nonatomic) NSInteger artistColorMode;
@property (nonatomic) NSInteger ringColorMode;
@property (nonatomic, strong) UIColor *lyricColor;   // 自定义歌词颜色
@property (nonatomic, strong) UIColor *titleColor;   // 自定义歌名颜色
@property (nonatomic, strong) UIColor *artistColor;
@property (nonatomic, strong) UIColor *ringColor;    // 自定义进度环颜色
@property (nonatomic) NSInteger lyricEffect;         // 0 无；1 逐行填色（卡拉OK式）；2 淡入
@property (nonatomic) CGFloat lyricFontSize;         // 默认 16
@property (nonatomic) NSInteger lyricFontStyle;
@property (nonatomic) double lyricShift;             // 歌词时间微调（秒）：正数让歌词提前，−2…2，默认 0
@property (nonatomic) CGFloat belowTop;          // 下挂模式的顶部位置，默认 54
@end
