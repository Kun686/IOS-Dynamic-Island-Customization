#import <Foundation/Foundation.h>

// 运行在播放器进程里。“从播放器内部读取整首歌词”（实验功能，默认关）用到的两部分：
//   1. 按形状从宿主对象里认出一整首带时间的歌词（只调用公开声明的属性读取方法，不改宿主对象）；
//   2. 给宿主里类名含 lyric 的类上、形如 -(void)xxxLyric…:(id) 的方法包一层，把传进来的参数交给第 1 步。
// 任何一步认不出就什么都不做，播放器照常运行。

// 认出来的候选：@{@"kind": @"text" | @"rows", @"payload": 歌词文本 或 行数组, @"type": 对象的类名}。
// rows 的每一行是 @{@"start": 原始数值（秒或毫秒，采用时再判断）, @"text": 文本, 可选 @"duration": 原始数值}
NSDictionary *IKHostLyricCandidate(id object);

// 按曲目时长把候选换算成时间轴（IKNormalizeLyricLines 的输出）。和这首歌的时长对不上时返回 nil
NSArray<NSDictionary *> *IKResolveHostCandidate(NSDictionary *candidate, double duration);

// 时间轴里有没有这一句（比较前先归一化）
BOOL IKTimelineContainsLyric(NSArray<NSDictionary *> *lines, NSString *lyric);

// 方法名是不是“收到整首歌词文本”的入口（例如 parseLrcLyricContent:、setLyricContent:、setLyric:）。
// 每句、每帧调用的（sentence、line、update……）和接收解析器对象的（parser）都不算
BOOL IKHostLyricSelector(NSString *selector);

// 扫描路径以 imagePrefix 开头的镜像（跳过本插件自己 IK 开头的类），最多包 24 个符合 IKHostLyricSelector 的方法：
// 先调原实现，参数是 24 字节到 512 KB 的字符串或数据时，把它和来源（“类名.方法名”，去掉冒号）交给 offer。
// offer 在播放器自己的线程上被调用，里面只能做很轻的事。
// 返回 @{@"classes": 类名含 lyric 的类数, @"hooks": 包住的方法数, @"names": 最多 16 个 “类名.方法名”}
NSDictionary *IKInstallHostLyricHooks(NSString *imagePrefix, void (^offer)(id text, NSString *source));

// 插件每次运行留一条记录（session.plist）：rate 是最后一次看到的播放速率，clean 表示收到过退出通知。
// 没收到退出通知、最后还在播放 = 播放中被结束（系统结束或崩溃）。暂停后被系统挂起、之后回收不算
BOOL IKSessionEndedWhilePlaying(NSDictionary *session);

// 整个插件的启动保护（0.7.16）。record 是上一次运行留下的记录（launch-guard.plist），wall 是现在的时间（1970 起的秒数）。
// 记录里的 state：loaded 已加载、还没开始工作；starting 播放器到了前台，插件开始工作（接上即时上报、定时采样）；
// stable 开始工作后活过了观察期，或者正常退到后台 / 被用户关掉；safe 这一次什么都不做。
// 上一次停在 starting = 开始工作后很快就没了。连续两次这样，返回的记录 state 为 safe：这次启动插件什么都不做，播放器照常运行；
// 歇够 IKLaunchGuardRest 秒、或者换了插件版本，再试一次（再试的那次又很快没了，马上回到 safe）。
// 返回这次启动该写下的记录
extern const double IKLaunchGuardRest;
NSDictionary *IKLaunchGuardNext(NSDictionary *record, NSString *build, double wall);

// 崩溃保护。options 是悬浮窗写进来的 @{@"hostModel": BOOL, @"epoch": 整数}，guard 是上次留下的状态记录。
// 返回这次该怎么做：@"off" 没开；@"disabled" 上次探测期间进程没有正常结束、或装着钩子连续两次播放中被结束（guard 的 kills ≥ 2），
// 不再探测（用户重新打开开关后 epoch 变化、或换了插件版本才重试）；
// @"probe" 可以探测
NSString *IKHostModelDecision(NSDictionary *options, NSDictionary *guard, NSString *build);
