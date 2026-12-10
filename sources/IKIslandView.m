#import "IKCoverLayout.h"
#import "IKFrameRate.h"
#import "IKIslandView.h"
#if __has_include("TrollSpeed-Swift.h")
#import "TrollSpeed-Swift.h"
#endif

static void IKGlassTextShadow(UILabel *label, BOOL glass) {
    if (!label || label.layer.shadowOpacity == (glass ? 0.85f : 0)) return;
    label.layer.shadowColor = UIColor.blackColor.CGColor;
    label.layer.shadowOpacity = glass ? 0.85 : 0;
    label.layer.shadowRadius = 3;
    label.layer.shadowOffset = CGSizeMake(0, 0.75);
}

#pragma mark - 封面

@interface IKCoverView ()
@property (nonatomic, strong) UIImageView *disc;
@property (nonatomic, strong) UIView *hole;
@property (nonatomic) BOOL spinning;
@property (nonatomic) double period;
@property (nonatomic) CGFloat restAngle;   // 停转时停在的角度，再转时从这里接着转
@end

@implementation IKCoverView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _period = 8;
        self.clipsToBounds = YES;
        _disc = [UIImageView new];
        _disc.contentMode = UIViewContentModeScaleAspectFill;
        _disc.clipsToBounds = YES;
        _disc.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
        [self addSubview:_disc];
        _hole = [UIView new];
        _hole.backgroundColor = [UIColor blackColor];
        [self addSubview:_hole];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat s = MIN(self.bounds.size.width, self.bounds.size.height);
    CGFloat corner = self.squared ? round(s * 0.22) : s / 2;
    self.layer.cornerRadius = corner;
    self.layer.cornerCurve = self.squared ? kCACornerCurveContinuous : kCACornerCurveCircular;
    self.disc.bounds = CGRectMake(0, 0, s, s);
    self.disc.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    self.disc.layer.cornerRadius = corner;
    self.hole.hidden = self.squared;
    CGFloat h = MAX(4, s * 0.16);
    self.hole.bounds = CGRectMake(0, 0, h, h);
    self.hole.center = self.disc.center;
    self.hole.layer.cornerRadius = h / 2;
    self.hole.layer.borderWidth = 1;
    self.hole.layer.borderColor = (self.accent ?: [UIColor whiteColor]).CGColor;
}

// 方形专辑图不转：停掉旋转并转回正位，下次再变回圆形时从 0 度起转
- (void)setSquared:(BOOL)squared {
    if (_squared == squared) return;
    _squared = squared;
    if (squared) {
        [self.disc.layer removeAnimationForKey:@"ik.spin"];
        self.restAngle = 0;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.disc.layer.transform = CATransform3DIdentity;
        [CATransaction commit];
    } else {
        [self applySpin];
    }
    [self setNeedsLayout];
}

- (void)setImage:(UIImage *)image {
    _image = image;
    self.disc.image = image;
}

- (void)setAccent:(UIColor *)accent {
    _accent = accent;
    [self setNeedsLayout];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self applySpin];
}

- (void)setSpinning:(BOOL)spinning period:(double)seconds {
    BOOL periodChanged = fabs(seconds - self.period) > 0.01;
    self.spinning = spinning;
    self.period = seconds;
    if (periodChanged) [self freeze]; // 换了转速：从当前角度重新起转
    [self applySpin];
}

// 停转：把当前转到的角度写进图层，再拿掉旋转动画。
// 不能用 layer.speed = 0 来暂停：图层被暂停后，UIKit 动画块里给它加的布局动画永远走不完，
// 那个动画块的完成回调也就永远不会来（之前“暂停后收起的胶囊一直留在屏幕上”就是这个原因）
- (void)freeze {
    CALayer *layer = self.disc.layer;
    if (![layer animationForKey:@"ik.spin"]) return;
    CALayer *shown = layer.presentationLayer ?: layer;
    CGFloat angle = [[shown valueForKeyPath:@"transform.rotation.z"] doubleValue];
    [layer removeAnimationForKey:@"ik.spin"];
    self.restAngle = angle;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [layer setValue:@(angle) forKeyPath:@"transform.rotation.z"];
    [CATransaction commit];
}

- (void)applySpin {
    CALayer *layer = self.disc.layer;
    if (self.squared) return;
    if (!self.spinning) { [self freeze]; return; }
    if ([layer animationForKey:@"ik.spin"] || !self.window) return;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    a.fromValue = @(self.restAngle);
    a.toValue = @(self.restAngle + M_PI * 2);
    a.duration = self.period;
    a.repeatCount = HUGE_VALF;
    a.removedOnCompletion = NO;
    [layer addAnimation:a forKey:@"ik.spin"];
}

@end

#pragma mark - 跳动的音柱

@interface IKBarsView : UIView
@property (nonatomic, strong) NSArray<CALayer *> *bars;
@property (nonatomic) BOOL animating;
@end

@implementation IKBarsView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSMutableArray *a = [NSMutableArray array];
        for (int i = 0; i < 4; i++) {
            CALayer *l = [CALayer layer];
            l.cornerRadius = 1.5;
            [self.layer addSublayer:l];
            [a addObject:l];
        }
        _bars = a;
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat h = self.bounds.size.height;
    for (NSUInteger i = 0; i < self.bars.count; i++) {
        CALayer *l = self.bars[i];
        l.bounds = CGRectMake(0, 0, 3, h);
        l.position = CGPointMake(1.5 + i * 5, h / 2);
    }
}

- (void)setColor:(UIColor *)c {
    for (CALayer *l in self.bars) l.backgroundColor = c.CGColor;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self setAnimating:self.animating];
}

- (void)setAnimating:(BOOL)animating {
    _animating = animating;
    NSArray *delays = @[@0.0, @0.3, @0.6, @0.15];
    for (NSUInteger i = 0; i < self.bars.count; i++) {
        CALayer *l = self.bars[i];
        [l removeAnimationForKey:@"ik.bar"];
        if (!animating) {
            l.transform = CATransform3DMakeScale(1, 0.35, 1);
            continue;
        }
        l.transform = CATransform3DIdentity;
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.scale.y"];
        a.fromValue = @0.35;
        a.toValue = @1.0;
        a.duration = 0.45;
        a.autoreverses = YES;
        a.repeatCount = HUGE_VALF;
        a.timeOffset = [delays[i] doubleValue];
        a.removedOnCompletion = NO;
        [l addAnimation:a forKey:@"ik.bar"];
    }
}

@end

#pragma mark - 一行文字

typedef NS_ENUM(NSInteger, IKLineChange) {
    IKLineChangeNone = 0,
    IKLineChangeFade,
    IKLineChangePush,   // 旧的一行向上滑出，新的一行从下面滑入
    IKLineChangeSeekForward,
    IKLineChangeSeekBack,
};

static UIImageView *IKLyricSnapshot(UIView *view) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:view.bounds.size];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [(view.layer.presentationLayer ?: view.layer) renderInContext:ctx.CGContext];
    }];
    return [[UIImageView alloc] initWithImage:image];
}

// Stroke width is a percentage of the glyph's point size. UIKit applies it
// to the actual fallback glyph too. It does not change the glyph advances.
static void IKSetLyricLabelText(UILabel *label, NSString *text, CGFloat stroke) {
    NSAttributedString *old = label.attributedText;
    NSNumber *oldStroke = old.length ? [old attribute:NSStrokeWidthAttributeName atIndex:0 effectiveRange:NULL] : nil;
    if ([label.text isEqual:text] && oldStroke.doubleValue == stroke) return;
    if (stroke && text.length) {
        label.attributedText = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName:label.font, NSForegroundColorAttributeName:label.textColor ?: UIColor.whiteColor,
            NSStrokeWidthAttributeName:@(stroke)
        }];
    } else {
        if (oldStroke) label.attributedText = nil;
        label.text = text;
    }
}

// 一行文字。可以带一层从左到右铺开的高亮；文字比视图宽时不截断，而是跟着进度向左滚动
@interface IKLineView : UIView
@property (nonatomic, strong) UIFont *font;
@property (nonatomic) CGFloat lyricStroke;
@property (nonatomic, strong) UIColor *textColor;
@property (nonatomic, strong) UIColor *artistColor;
@property (nonatomic, strong) UIColor *highlightColor;   // nil：这一行没有高亮层
@property (nonatomic) BOOL truncates;                    // YES：过长时截断并加省略号，不滚动
// 居中和自定义时文字中心想放的位置（本行坐标），由岛按胶囊中线换算；NAN 表示按本行自己的宽度居中
@property (nonatomic) CGFloat anchor;
@property (nonatomic, copy, readonly) NSString *text;
- (void)setText:(NSString *)text change:(IKLineChange)change;
- (void)setMusicHeading:(NSString *)title artist:(NSString *)artist;
- (void)cancelTextTransition;
// duration > 0：这一行在 duration 秒内唱完。fill 为 YES 时高亮从左到右铺开，过长的文字跟着进度向左滚动。
// duration <= 0：没有时间信息，整行直接高亮；过长时来回缓慢滚动。
// playing 为 NO 时停在当前位置
- (void)setDuration:(double)duration elapsed:(double)elapsed playing:(BOOL)playing fill:(BOOL)fill;
// words：每个字的时间（相对这一行开始，秒；start、end、location、length）。有它时填色和滚动按字的节奏走
- (void)setDuration:(double)duration elapsed:(double)elapsed playing:(BOOL)playing fill:(BOOL)fill words:(NSArray<NSDictionary *> *)words;
@end

@interface IKLineView ()
@property (nonatomic, copy) NSString *text;
@property (nonatomic) NSUInteger artistSuffixLength;
@property (nonatomic, strong) UIView *track;        // 承载两层文字，滚动时整体平移
@property (nonatomic, strong) UILabel *baseLabel;
@property (nonatomic, strong) UILabel *topLabel;    // 高亮层，叠在 baseLabel 上
@property (nonatomic, strong) CALayer *fillMask;
@property (nonatomic) CGFloat textWidth;
@property (nonatomic) NSInteger alignment;
@property (nonatomic) double duration;
@property (nonatomic) double startTime;             // 这一行开始的时刻（CACurrentMediaTime 基准）
@property (nonatomic) double pausedFraction;
@property (nonatomic) BOOL playing;
@property (nonatomic) BOOL fill;
@property (nonatomic) BOOL applied;                 // 当前参数已经变成动画了
@property (nonatomic) CGFloat appliedWidth;
@property (nonatomic) BOOL followsStyleMorph;
@property (nonatomic, weak) UIView *ghost;         // 换句时正在滑出去的旧的一句
@property (nonatomic) BOOL marqueeRunning;          // 正在跑“没有时间信息”的来回滚动
@property (nonatomic, copy) NSArray<NSDictionary *> *words;
// 填色前沿随时间走的折线：fillTimes（秒，相对行开始）→ fillValues（已填的宽度占文字宽度的比例）。按 curve* 记的参数算出来的
@property (nonatomic, copy) NSArray<NSNumber *> *fillTimes, *fillValues;
@property (nonatomic, copy) NSString *curveText;
@property (nonatomic, copy) NSArray<NSDictionary *> *curveWords;
@property (nonatomic) double curveDuration;
@property (nonatomic) CGFloat curveWidth;
@property (nonatomic) CGFloat restOffset;           // 来回滚动被打断时已经滚过去的量，之后从这里接着滚
@end

@implementation IKLineView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.clipsToBounds = YES;
        self.userInteractionEnabled = NO;
        _anchor = NAN;
        _text = @"";
        _font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
        _textColor = [UIColor whiteColor];
        _track = [UIView new];
        _baseLabel = [UILabel new];
        _topLabel = [UILabel new];
        for (UILabel *l in @[_baseLabel, _topLabel]) {
            l.font = _font;
            l.lineBreakMode = NSLineBreakByClipping;
            [_track addSubview:l];
        }
        _baseLabel.textColor = _textColor;
        _topLabel.hidden = YES;
        [self addSubview:_track];
    }
    return self;
}

- (void)setFont:(UIFont *)font {
    if ([_font isEqual:font]) return;
    _font = font;
    self.baseLabel.font = font;
    self.topLabel.font = font;
    [self applyArtistInk];
    self.fillTimes = nil; // Different glyph advances can have the same total line width.
    [self measure];
}

- (void)setTextColor:(UIColor *)textColor {
    if ([_textColor isEqual:textColor]) return;
    _textColor = textColor;
    self.baseLabel.textColor = textColor;
    [self applyArtistInk];
}

- (void)setArtistColor:(UIColor *)color {
    if ([_artistColor isEqual:color]) return;
    _artistColor = color;
    [self applyArtistInk];
}

- (void)applyArtistInk {
    if (!self.artistSuffixLength) return;
    NSMutableAttributedString *heading = [[NSMutableAttributedString alloc] initWithString:self.text
        attributes:@{NSFontAttributeName:self.font, NSForegroundColorAttributeName:self.textColor}];
    NSRange singer = NSMakeRange(heading.length - self.artistSuffixLength, self.artistSuffixLength);
    [heading addAttribute:NSForegroundColorAttributeName value:self.artistColor ?: self.textColor range:singer];
    self.baseLabel.attributedText = heading;
}

- (void)setLyricStroke:(CGFloat)stroke {
    if (_lyricStroke == stroke) return;
    _lyricStroke = stroke;
    IKSetLyricLabelText(self.baseLabel, self.text, stroke);
    IKSetLyricLabelText(self.topLabel, self.text, stroke);
}

- (void)setHighlightColor:(UIColor *)highlightColor {
    BOOL had = (_highlightColor != nil);
    _highlightColor = highlightColor;
    self.topLabel.textColor = highlightColor;
    if (had != (highlightColor != nil)) [self invalidate];
}

- (void)setTruncates:(BOOL)truncates {
    if (_truncates == truncates) return;
    _truncates = truncates;
    NSLineBreakMode mode = truncates ? NSLineBreakByTruncatingTail : NSLineBreakByClipping;
    self.baseLabel.lineBreakMode = mode;
    self.topLabel.lineBreakMode = mode;
    [self invalidate];
}

- (void)invalidate {
    self.applied = NO;
    [self setNeedsLayout];
}

- (void)setAlignment:(NSInteger)alignment {
    if (_alignment == alignment) return;
    _alignment = alignment;
    [self setNeedsLayout];
}

- (void)setAnchor:(CGFloat)anchor {
    if ((isnan(anchor) && isnan(_anchor)) || fabs(anchor - _anchor) < 0.25) return;
    _anchor = anchor;
    [self setNeedsLayout];
}

- (void)measure {
    self.textWidth = self.text.length
        ? ceil([self.text sizeWithAttributes:@{NSFontAttributeName: self.font}].width) + 1 : 0;
    // 文字或字体变了：之前滚到哪里已经没有意义，从头开始
    [self.track.layer removeAnimationForKey:@"ik.scroll"];
    self.marqueeRunning = NO;
    self.restOffset = 0;
    [self invalidate];
}

- (void)cancelTextTransition {
    [self.ghost removeFromSuperview];
    [self.track.layer removeAnimationForKey:@"ik.lineRise"];
    [self.track.layer removeAnimationForKey:@"ik.lineFade"];
}

- (void)setText:(NSString *)text change:(IKLineChange)change {
    [self setText:text change:change artistSuffixLength:0];
}

- (void)setMusicHeading:(NSString *)title artist:(NSString *)artist {
    BOOL includeArtist = artist.length && ![title isEqual:artist];
    NSString *text = title.length ? title : artist;
    if (title.length && includeArtist) text = [NSString stringWithFormat:@"%@ · %@", title, artist];
    [self setText:text change:IKLineChangeFade artistSuffixLength:includeArtist ? artist.length : 0];
}

- (void)setText:(NSString *)text change:(IKLineChange)change artistSuffixLength:(NSUInteger)artistLength {
    NSString *t = text ?: @"";
    BOOL sameText = [t isEqualToString:self.text];
    BOOL seek = change == IKLineChangeSeekForward || change == IKLineChangeSeekBack;
    if (!seek && sameText && self.artistSuffixLength == artistLength) return;
    // 换句动画全部在这一行里面完成：旧的一句画成一个临时标签，和新的一句一起做位移和淡入淡出，
    // 这一行自己裁切（clipsToBounds），所以滑出去的字不会画到行外。
    // 以前用 CATransition 的 push：悬挂歌词那一行只有 16pt 高，真机截图里旧的一句滑到了行的上方（开孔那一条里），
    // 被行的上沿切出一道横线，看起来像多了一条边缘线
    BOOL animate = (!sameText || seek) && change != IKLineChangeNone && !self.followsStyleMorph && self.window && !self.hidden;
    BOOL push = change == IKLineChangePush || seek;
    NSTimeInterval duration = seek ? 0.22 : push ? 0.3 : 0.2;
    // 位移只走半行左右，主要靠淡入淡出：行很矮（悬挂歌词 16pt）时，字被行的上沿切掉的部分就很少
    CGFloat travel = MAX(5, MIN(self.bounds.size.height * 0.5, 11));
    if (seek) travel = self.bounds.size.height * (change == IKLineChangeSeekBack ? -1 : 1);
    UIView *page = seek && animate && self.text.length && !CGRectIsEmpty(self.bounds) ? IKLyricSnapshot(self) : nil;
    [self cancelTextTransition];
    if (animate && self.text.length) {
        // Preserve the departing line's visible fill, including a partially sung word.
        UIView *ghost = page ?: (self.fill ? [self.track snapshotViewAfterScreenUpdates:NO] : nil);
        if (!ghost) {
            UILabel *label = [UILabel new];
            label.font = self.font;
            label.lineBreakMode = self.baseLabel.lineBreakMode;
            label.textColor = self.fill ? self.textColor : (self.highlightColor ?: self.textColor);
            IKSetLyricLabelText(label, self.text, self.lyricStroke);
            if (self.artistSuffixLength) label.attributedText = self.baseLabel.attributedText;
            ghost = label;
        }
        CALayer *shown = self.track.layer.presentationLayer ?: self.track.layer;
        CGFloat dx = [[shown valueForKeyPath:@"transform.translation.x"] doubleValue];
        CGSize size = self.track.bounds.size;
        ghost.frame = page ? self.bounds : CGRectMake(self.track.center.x - size.width / 2 + dx, self.track.center.y - size.height / 2, size.width, size.height);
        [self addSubview:ghost];
        self.ghost = ghost;
        UIViewAnimationOptions curve = seek ? UIViewAnimationOptionCurveEaseOut : UIViewAnimationOptionCurveEaseInOut;
        [UIView animateWithDuration:duration delay:0 options:curve animations:^{
            if (!seek) ghost.alpha = 0;
            if (push) ghost.transform = CGAffineTransformMakeTranslation(0, -travel);
        } completion:^(BOOL finished) { [ghost removeFromSuperview]; }];
    }
    if (self.artistSuffixLength) {
        self.baseLabel.attributedText = nil;
        self.baseLabel.textColor = self.textColor;
    }
    self.artistSuffixLength = artistLength;
    self.text = t;
    IKSetLyricLabelText(self.baseLabel, t, self.lyricStroke);
    [self applyArtistInk];
    IKSetLyricLabelText(self.topLabel, t, self.lyricStroke);
    [self measure];
    if (animate) {
        CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithName:seek ? kCAMediaTimingFunctionEaseOut : kCAMediaTimingFunctionEaseInEaseOut];
        if (!seek) {
            CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fade.fromValue = @0;
            fade.toValue = @1;
            fade.duration = duration;
            fade.timingFunction = ease;
            IKAddTransition(self.track.layer, fade, @"ik.lineFade");
        }
        if (push) {
            CABasicAnimation *rise = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
            rise.fromValue = @(travel);
            rise.toValue = @0;
            rise.duration = duration;
            rise.timingFunction = ease;
            IKAddTransition(self.track.layer, rise, @"ik.lineRise");
        }
    }
}

- (void)setDuration:(double)duration elapsed:(double)elapsed playing:(BOOL)playing fill:(BOOL)fill {
    [self setDuration:duration elapsed:elapsed playing:playing fill:fill words:nil];
}

- (void)setDuration:(double)duration elapsed:(double)elapsed playing:(BOOL)playing fill:(BOOL)fill words:(NSArray<NSDictionary *> *)words {
    elapsed = MAX(0, elapsed);
    double start = CACurrentMediaTime() - elapsed;
    double frac = duration > 0 ? MIN(1, elapsed / duration) : 1;
    BOOL sameWords = words == self.words || [words isEqual:self.words];
    if (self.applied && fabs(duration - self.duration) < 0.01 && playing == self.playing && fill == self.fill && sameWords) {
        // 控制器每 0.25 秒会重新送一次参数，没有实质变化就不要打断正在跑的动画
        if (duration <= 0) return;
        BOOL missingFill = playing && fill && self.highlightColor && self.textWidth > 0 &&
            elapsed + 0.01 < duration && ![self.fillMask animationForKey:@"ik.fill"];
        if (!missingFill && (playing ? fabs(start - self.startTime) < 0.3 :
                             fabs(frac - self.pausedFraction) * duration < 0.001)) return;
    }
    self.duration = duration;
    self.startTime = start;
    self.pausedFraction = frac;
    self.playing = playing;
    self.fill = fill;
    self.words = words;
    [self applyProgress];
}

// 填色前沿随时间走的折线。有每个字的时间（QRC / YRC）时按字：每个字在自己的时间段里铺过自己那几个字的宽度，
// 字与字之间停住。两句重叠时保留每个字原来的速度，过渡到下一句时再截断曲线。
// 文字、字体、时长或字的时间变了才重算（量每个字的宽度要走一遍文字排版）
- (void)rebuildFillCurve {
    NSString *text = self.text ?: @"";
    double D = self.duration;
    CGFloat tw = self.textWidth;
    if (self.fillTimes.count && [text isEqualToString:self.curveText] && fabs(D - self.curveDuration) < 1e-9 &&
        fabs(tw - self.curveWidth) < 0.5 && (self.words == self.curveWords || [self.words isEqual:self.curveWords])) return;
    NSMutableArray<NSNumber *> *times = [NSMutableArray arrayWithObject:@0], *values = [NSMutableArray arrayWithObject:@0];
    if (D > 0.01 && self.words != nil && tw > 0 && text.length) {
        NSDictionary *attrs = @{NSFontAttributeName: self.font};
        CGFloat (^fractionAt)(NSUInteger) = ^CGFloat(NSUInteger index) {
            if (index == 0) return 0;
            if (index >= text.length) return 1;
            return MAX(0, MIN(1, [[text substringToIndex:index] sizeWithAttributes:attrs].width / tw));
        };
        // 折线的时间递增，填色值不下降。保留晚于换句时间的点，才能在截断时算出正确的填色比例。
        void (^add)(double, double) = ^(double t, double v) {
            double lastT = times.lastObject.doubleValue, lastV = values.lastObject.doubleValue;
            t = MAX(0, t);
            v = MAX(lastV, MIN(1, v));
            if (t <= lastT + 1e-6) {
                if (v <= lastV + 1e-6) return;
                if (t == 0 && lastT == 0) { values[0] = @(v); return; }
                t = lastT + 0.001;
            }
            [times addObject:@(t)];
            [values addObject:@(v)];
        };
        for (NSDictionary *w in self.words) {
            NSUInteger loc = [w[@"location"] unsignedIntegerValue], len = [w[@"length"] unsignedIntegerValue];
            double s = [w[@"start"] doubleValue], e = [w[@"end"] doubleValue];
            if (!isfinite(s) || !isfinite(e) || e <= s || loc >= text.length || !len) continue;
            NSUInteger end = loc + MIN(text.length - loc, len);
            if (w == self.words.lastObject && end < text.length) {
                NSMutableCharacterSet *tail = [NSCharacterSet.punctuationCharacterSet mutableCopy];
                [tail formUnionWithCharacterSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
                if ([[text substringFromIndex:end] rangeOfCharacterFromSet:tail.invertedSet].location == NSNotFound)
                    end = text.length;
            }
            double from = fractionAt(loc), to = fractionAt(end);
            if (s < 0 && e > 0) from += (to - from) * (-s / (e - s));
            add(s, from);
            add(e, to);
        }
        // Source intervals can leave an untimed suffix. Hold at the last timed
        // glyph instead of inventing a sweep through the remaining text.
        if (times.lastObject.doubleValue < D - 1e-6) {
            [times addObject:@(D)];
            [values addObject:values.lastObject];
        }
    } else {
        [times addObject:@(MAX(D, 0.001))];
        [values addObject:@1];
    }
    self.fillTimes = times;
    self.fillValues = values;
    self.curveText = text;
    self.curveDuration = D;
    self.curveWidth = tw;
    self.curveWords = self.words;
}

// 折线在 t 秒时的值（线性插值）
- (double)fillAt:(double)t {
    NSArray<NSNumber *> *T = self.fillTimes, *V = self.fillValues;
    if (T.count < 2) return 1;
    if (t <= T[0].doubleValue) return V[0].doubleValue;
    for (NSUInteger i = 1; i < T.count; i++) {
        double t1 = T[i].doubleValue;
        if (t <= t1) {
            double t0 = T[i-1].doubleValue, v0 = V[i-1].doubleValue, v1 = V[i].doubleValue;
            return t1 > t0 ? v0 + (v1 - v0) * (t - t0) / (t1 - t0) : v1;
        }
    }
    return V.lastObject.doubleValue;
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) [self invalidate];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CGFloat lw = self.truncates ? W : self.textWidth;
    // Use center and bounds because the track may have an independent scrolling transform.
    void (^place)(void) = ^{
        self.track.bounds = CGRectMake(0, 0, lw, H);
        self.track.center = CGPointMake(IKTextOrigin(W, lw, self.alignment, self.anchor) + lw / 2, H / 2);
        self.baseLabel.frame = self.track.bounds;
        self.topLabel.frame = self.track.bounds;
    };
    // 截断的行宽度跟着胶囊走，可以随胶囊的形变一起动画；
    // 不截断的行宽度只取决于文字，换句时直接到位，不要被外层的弹簧动画带着伸缩
    if (self.truncates) place();
    else [UIView performWithoutAnimation:place];
    if (!self.applied || fabs(self.appliedWidth - W) > 0.5) [self applyProgress];
}

// 按当前的进度参数摆好高亮遮罩和滚动位置；正在播放时再加上走到这一行结束的动画
- (void)applyProgress {
    CGFloat W = self.bounds.size.width, H = self.bounds.size.height;
    CALayer *trackLayer = self.track.layer;
    if (self.marqueeRunning) {
        // 来回滚动要被打断了（暂停、宽度变化）：记下此刻滚到的位置
        CALayer *shown = trackLayer.presentationLayer;
        if (shown) self.restOffset = -[[shown valueForKeyPath:@"transform.translation.x"] doubleValue];
        self.marqueeRunning = NO;
    }
    [trackLayer removeAnimationForKey:@"ik.scroll"];
    [self.fillMask removeAnimationForKey:@"ik.fill"];

    BOOL highlight = (self.highlightColor != nil);
    if (W <= 0 || H <= 0) {
        self.topLabel.hidden = YES;
        self.applied = NO;
        return;
    }
    self.topLabel.hidden = !highlight || (self.fill && self.duration <= 0);
    self.applied = YES;
    self.appliedWidth = W;

    CGFloat tw = self.textWidth;
    CGFloat overflow = self.truncates ? 0 : MAX(0, tw - W);
    BOOL scrolls = overflow > 0.5;
    BOOL timed = self.duration > 0;
    BOOL filling = highlight && self.fill && timed && tw > 0;
    // 这一行唱到了第几秒，以及此刻填色前沿在哪里（0…1）：填色和滚动都由它决定
    double now = 0, fill = 1;
    if (timed) {
        [self rebuildFillCurve];
        now = self.playing ? CACurrentMediaTime() - self.startTime : self.pausedFraction * self.duration;
        now = MAX(0, MIN(self.duration, now));
        fill = [self fillAt:now];
    }

    // 滚动量是填色前沿的分段线性函数。填色时让前沿停在可见宽度的 55% 处，
    // 所以开头和结尾不动、中间跟着前沿走；不填色时用中间 70% 的进度匀速滚完
    double f1 = filling ? (W * 0.55) / tw : 0.15;
    double f2 = filling ? (W * 0.55 + overflow) / tw : 0.85;
    CGFloat (^offsetAt)(double) = ^CGFloat(double f) {
        if (!scrolls || f2 <= f1) return 0;
        return overflow * MAX(0, MIN(1, (f - f1) / (f2 - f1)));
    };

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (filling) {
        if (!self.fillMask) {
            self.fillMask = [CALayer layer];
            self.fillMask.backgroundColor = [UIColor blackColor].CGColor;
            self.fillMask.anchorPoint = CGPointZero;
        }
        CALayer *m = self.fillMask;
        m.position = CGPointZero;
        m.bounds = CGRectMake(0, 0, tw, H);
        m.transform = CATransform3DMakeScale(MAX(fill, 0.0001), 1, 1);
        self.topLabel.layer.mask = m;
    } else {
        self.topLabel.layer.mask = nil;
    }
    // 没有时间信息的一行停在上次滚到的位置（暂停时不跳回开头）
    CGFloat rest = (!timed && scrolls) ? MAX(0, MIN(self.restOffset, overflow)) : 0;
    if (timed || !scrolls) self.restOffset = 0;
    trackLayer.transform = CATransform3DMakeTranslation(timed ? -offsetAt(fill) : -rest, 0, 0);
    [CATransaction commit];

    if (!self.playing) return;

    if (!timed) {
        if (!scrolls) return;
        // 没有时间信息（歌名等）：停一下，匀速滚到头，停一下，再滚回来。
        // 之前滚到一半被打断的话，用 timeOffset 把动画的起点挪到那个位置，接着往前滚
        double hold = 1.6, travel = MAX(1.5, overflow / 28.0), total = hold * 2 + travel;
        CAKeyframeAnimation *s = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
        s.values = @[@0, @0, @(-overflow), @(-overflow)];
        s.keyTimes = @[@0, @(hold / total), @((hold + travel) / total), @1];
        s.duration = total;
        if (rest > 0.5) s.timeOffset = hold + travel * (rest / overflow);
        s.autoreverses = YES;
        s.repeatCount = HUGE_VALF;
        s.removedOnCompletion = NO;
        [trackLayer addAnimation:s forKey:@"ik.scroll"];
        self.marqueeRunning = YES;
        return;
    }

    double remaining = self.duration - now;
    if (remaining <= 0.001) return;
    // 从现在到这一行结束，填色前沿的折线：拐点之外再加上穿过 f1、f2 的时刻（滚动开始和停下的地方）
    NSMutableArray<NSNumber *> *ts = [NSMutableArray arrayWithObject:@(now)], *vs = [NSMutableArray arrayWithObject:@(fill)];
    NSArray<NSNumber *> *T = self.fillTimes, *V = self.fillValues;
    for (NSUInteger i = 1; i < T.count; i++) {
        double t0 = T[i-1].doubleValue, t1 = T[i].doubleValue, v0 = V[i-1].doubleValue, v1 = V[i].doubleValue;
        if (t0 >= self.duration) break;
        if (t1 > self.duration) {
            v1 = v0 + (v1 - v0) * (self.duration - t0) / (t1 - t0);
            t1 = self.duration;
        }
        if (t1 <= now) continue;
        if (scrolls && t1 > t0 && v1 > v0) {
            for (NSNumber *f in @[@(f1), @(f2)]) {
                double fv = f.doubleValue;
                if (v0 < fv && fv < v1) {
                    double tc = t0 + (fv - v0) * (t1 - t0) / (v1 - v0);
                    if (tc > ts.lastObject.doubleValue && tc < t1) { [ts addObject:@(tc)]; [vs addObject:@(fv)]; }
                }
            }
        }
        if (t1 > ts.lastObject.doubleValue) { [ts addObject:@(t1)]; [vs addObject:@(v1)]; }
    }
    if (ts.count < 2) return;
    NSMutableArray<NSNumber *> *keyTimes = [NSMutableArray array], *scales = [NSMutableArray array], *offsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < ts.count; i++) {
        double k = i + 1 == ts.count ? 1 : MAX(0, MIN(1, (ts[i].doubleValue - now) / remaining));
        [keyTimes addObject:@(k)];
        [scales addObject:@(MAX(vs[i].doubleValue, 0.0001))];
        [offsets addObject:@(-offsetAt(vs[i].doubleValue))];
    }
    if (filling) {
        CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.x"];
        a.values = scales;
        a.keyTimes = keyTimes;
        a.duration = remaining;
        a.calculationMode = kCAAnimationLinear;
        a.fillMode = kCAFillModeForwards;
        a.removedOnCompletion = NO;
        [self.fillMask addAnimation:a forKey:@"ik.fill"];
    }
    if (scrolls) {
        CAKeyframeAnimation *s = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.x"];
        s.values = offsets;
        s.keyTimes = keyTimes;
        s.duration = remaining;
        s.calculationMode = kCAAnimationLinear;
        s.fillMode = kCAFillModeForwards;
        s.removedOnCompletion = NO;
        [trackLayer addAnimation:s forKey:@"ik.scroll"];
    }
}

@end

#pragma mark - 进度环的遮罩

// 以中心为顶点的扇形，从 12 点方向顺时针张开。尺寸固定得很大（远大于胶囊），
// 所以胶囊变形时它只需要把中心对准环的中心：中心跟着同一个弹簧动画平移，扇形本身不用变
@interface IKWedgeView : UIView
@end

@implementation IKWedgeView
+ (Class)layerClass { return [CAShapeLayer class]; }
@end

static const CGFloat IKWedgeSide = 2400;
static const NSInteger IKWedgeSteps = 48;

// 圆角矩形（宽 w、高 h、圆角 r）的边上，从顶部中点顺时针走过全长 p 倍的那个点，
// 相对矩形中心的角度（弧度，12 点方向为 -π/2，顺时针增大，取值 [-π/2, 3π/2]）
CGFloat IKRingAngle(CGFloat w, CGFloat h, CGFloat r, CGFloat p) {
    w = MAX(w, 1); h = MAX(h, 1);
    r = MAX(0, MIN(r, MIN(w, h) / 2));
    p = MAX(0, MIN(1, p));
    CGFloat a = w / 2 - r, b = h - 2 * r, c = w - 2 * r, q = M_PI_2 * r;
    CGFloat lengths[9] = { a, q, b, q, c, q, b, q, a };
    CGFloat total = 0;
    for (int i = 0; i < 9; i++) total += lengths[i];
    CGFloat s = p * total, x = w / 2, y = 0;
    for (int i = 0; i < 9; i++) {
        CGFloat len = lengths[i];
        CGFloat t = (i == 8 || s <= len) ? (len > 0 ? MIN(1, s / len) : 1) : -1;
        if (t < 0) { s -= len; continue; }
        CGFloat ang;
        switch (i) {
            case 0: x = w / 2 + a * t; y = 0; break;
            case 1: ang = -M_PI_2 + M_PI_2 * t; x = w - r + r * cos(ang); y = r + r * sin(ang); break;
            case 2: x = w; y = r + b * t; break;
            case 3: ang = M_PI_2 * t; x = w - r + r * cos(ang); y = h - r + r * sin(ang); break;
            case 4: x = w - r - c * t; y = h; break;
            case 5: ang = M_PI_2 + M_PI_2 * t; x = r + r * cos(ang); y = h - r + r * sin(ang); break;
            case 6: x = 0; y = h - r - b * t; break;
            case 7: ang = M_PI + M_PI_2 * t; x = r + r * cos(ang); y = r + r * sin(ang); break;
            default: x = r + a * t; y = 0; break;
        }
        break;
    }
    if (p >= 1) return M_PI * 1.5;
    CGFloat angle = atan2(y - h / 2, x - w / 2);
    if (angle < -M_PI_2 - 1e-6) angle += 2 * M_PI;
    // 走到最后一小段（回到 12 点左侧）时 atan2 会接近 -π/2，按整圈处理
    if (p > 0.5 && angle < 0 && x <= w / 2) angle += 2 * M_PI;
    return MAX(-M_PI_2, MIN(M_PI * 1.5, angle));
}

#pragma mark - 岛

typedef NS_ENUM(NSInteger, IKTextKind) {
    IKTextKindPlain = 0,   // 歌名 + 歌手
    IKTextKindLyric,       // 歌词（双行时上面是歌名）
    IKTextKindNotif,       // 通知标题 + 正文
};

@interface IKIslandView ()
@property (nonatomic, strong) IKGlassSurface *glassSurface;
@property (nonatomic, strong) UIView *nativeCover;
@property (nonatomic, strong) UIView *content;       // 除黑色底以外的所有内容，可以单独淡出
@property (nonatomic, strong) IKCoverView *cover;
@property (nonatomic, strong) IKBarsView *barsView;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *appLabel;
@property (nonatomic, strong) IKLineView *row1;
@property (nonatomic, strong) IKLineView *row2;
@property (nonatomic, copy) NSArray<NSString *> *lyricsBefore, *lyricsAfter;
@property (nonatomic, strong) NSMutableArray<UILabel *> *contextLabels;
@property (nonatomic, strong) UIFont *contextFont;
@property (nonatomic) BOOL iconRound;
@property (nonatomic) IKTextKind textKind;
@property (nonatomic, strong) CADisplayLink *sizeLink;
@property (nonatomic) BOOL resizingShell;
@property (nonatomic) CGSize drawnSize;
@property (nonatomic) CGSize drawnFit;                 // 形变期间按它判断内容放不放得下（变小时比 drawnSize 小）
// 进度环。不放在 content 里：content 在形变时逐帧排版，会比胶囊慢一帧；
// 环用视图的描边画，尺寸和圆角在同一个动画块里设置，跟胶囊用同一条弹簧曲线，形变时不用藏起来。
//   ringHolder 透明度跟随 contentAlpha（收进开孔时一起淡出），ringBox 透明度表示开没开进度环
@property (nonatomic, strong) UIView *ringHolder;
@property (nonatomic, strong) UIView *ringBox;
@property (nonatomic, strong) UIView *ringTrack;
@property (nonatomic, strong) UIView *ring;
@property (nonatomic, strong) IKWedgeView *ringWedge;
@property (nonatomic) CGSize wedgeSize;                 // 遮罩扇形是按多大的胶囊算的
@property (nonatomic, weak) UIView *fadingSnapshot;
@property (nonatomic, strong) UIView *recordDot;       // 录屏红点（录屏状态里在左边，音乐状态里在音柱左边）
@property (nonatomic, strong) UILabel *recordLabel;    // 录屏时长
// 流光描边：glowBorderView 铺满胶囊，用 glowMask（只有一圈描边的视图）当遮罩，里面的 glowSpinner 是一大块
// 锥形渐变，绕自己的中心匀速旋转。三个视图的位置、尺寸、圆角都在 layoutShell 里设置，和胶囊同一个动画
@property (nonatomic, strong) UIView *glowBorderView;
@property (nonatomic, strong) UIView *glowSpinner;
@property (nonatomic, strong) CAGradientLayer *glowGradient;
@property (nonatomic, strong) UIView *glowMask;
// 呼吸背光：backlight 放在胶囊的父视图里、胶囊的下面，frame、transform、透明度都跟着胶囊走。
// 里面几块彩色圆角条（caster）藏在胶囊背后，只有它们的阴影从胶囊下沿漫出来；breather 负责一呼一吸
@property (nonatomic, strong) UIView *backlight;
@property (nonatomic, strong) UIView *backlightBreather;
@property (nonatomic, copy) NSArray<UIView *> *casters;
@end

static const CGFloat IKGlowSide = 900;       // 锥形渐变那一块的边长，远大于胶囊
static const CGFloat IKGlowWidth = 2.5;      // 流光描边的宽度
static const NSUInteger IKCasterCount = 3;

// Four damped coordinates describe the drop. Width and height exchange a
// small amount of deformation as the rim stretches. All units are pt and s.
typedef struct { CGFloat value, velocity; } IKDropAxis;

static void IKStepDropAxis(IKDropAxis *axis, CGFloat goal, CGFloat frequency, CGFloat damping,
                           CGFloat lower, CGFloat upper, CGFloat dt) {
    CGFloat acceleration = frequency * frequency * (goal - axis->value)
                         - 2 * damping * frequency * axis->velocity;
    axis->velocity += acceleration * dt;
    axis->value += axis->velocity * dt;
    if (axis->value < lower || axis->value > upper) {
        axis->value = MIN(upper, MAX(lower, axis->value));
        axis->velocity = 0;
    }
}

@implementation IKIslandView {
    IKDropAxis _dropWidth, _dropHeight, _dropMidX, _dropTop;
    CGRect _dropStart, _dropTarget;
    CFTimeInterval _dropLastTime;
    BOOL _dropMoving, _changingGlassStyle;
    CGRect _startCover, _startBars;
    UIView *_textPlane, *_outgoingClip;
    UIView *_lyricViewport, *_lyricContent, *_outgoingLyrics;

    BOOL _lyricContextChanged, _previewingUpcomingLyric;
    NSString *_contextSession;
    NSUInteger _contextLineNumber;
    NSInteger _contextStep;
    UIImageView *_outgoingText;
    CGRect _startRows[2];
    CGFloat _startRowAlpha[2];
    CFTimeInterval _firstTick, _previousTick, _largestTickGap;
    NSUInteger _tickIntervals;
    NSInteger _requestedHz;
    NSDictionary *_lastMotionSample;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = [UIColor blackColor];
        self.clipsToBounds = YES;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        _lyricLines = 2;
        _cutoutWidth = 126;
        _cutoutBand = 37;
        _lyricEffect = 1;
        _lyricFontSize = 16;
        _contentAlpha = 1;

        _ringHolder = [[UIView alloc] initWithFrame:self.bounds];
        _ringHolder.userInteractionEnabled = NO;
        _ringBox = [[UIView alloc] initWithFrame:self.bounds];
        _ringBox.alpha = 0;
        [_ringHolder addSubview:_ringBox];
        _ringTrack = [UIView new];
        _ring = [UIView new];
        for (UIView *v in @[_ringTrack, _ring]) {
            v.layer.borderWidth = 2;
            v.layer.cornerCurve = kCACornerCurveContinuous;
            [_ringBox addSubview:v];
        }
        _ringTrack.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
        _ringWedge = [[IKWedgeView alloc] initWithFrame:CGRectMake(0, 0, IKWedgeSide, IKWedgeSide)];
        _ringWedge.userInteractionEnabled = NO;
        ((CAShapeLayer *)_ringWedge.layer).fillColor = [UIColor blackColor].CGColor;
        _ring.maskView = _ringWedge;
        [self addSubview:_ringHolder];

        _glowBorderView = [[UIView alloc] initWithFrame:self.bounds];
        _glowBorderView.userInteractionEnabled = NO;
        _glowBorderView.alpha = 0;
        _glowSpinner = [[UIView alloc] initWithFrame:CGRectMake(0, 0, IKGlowSide, IKGlowSide)];
        _glowGradient = [CAGradientLayer layer];
        _glowGradient.type = kCAGradientLayerConic;
        _glowGradient.startPoint = CGPointMake(0.5, 0.5);
        _glowGradient.endPoint = CGPointMake(0.5, 0);
        _glowGradient.frame = _glowSpinner.bounds;
        [_glowSpinner.layer addSublayer:_glowGradient];
        [_glowBorderView addSubview:_glowSpinner];
        _glowMask = [UIView new];
        _glowMask.layer.borderWidth = IKGlowWidth;
        _glowMask.layer.borderColor = [UIColor blackColor].CGColor;
        _glowMask.layer.cornerCurve = kCACornerCurveContinuous;
        _glowBorderView.maskView = _glowMask;
        [self addSubview:_glowBorderView];

        _backlight = [UIView new];
        _backlight.userInteractionEnabled = NO;
        _backlight.alpha = 0;
        _backlightBreather = [UIView new];
        [_backlight addSubview:_backlightBreather];
        _backlightRadius = 32;
        NSMutableArray *casters = [NSMutableArray array];
        for (NSUInteger i = 0; i < IKCasterCount; i++) {
            UIView *caster = [UIView new];
            caster.layer.shadowOpacity = 0.95;
            caster.layer.shadowRadius = _backlightRadius * 0.75;
            caster.layer.shadowOffset = CGSizeMake(0, _backlightRadius * 0.4);
            [_backlightBreather addSubview:caster];
            [casters addObject:caster];
        }
        _casters = casters;
        _glowSeconds = 5;
        _glowColors = @[[UIColor cyanColor], [UIColor magentaColor], [UIColor yellowColor]];
        [self applyGlowColors];

        _content = [[UIView alloc] initWithFrame:self.bounds];
        _content.userInteractionEnabled = NO;
        [self addSubview:_content];

        _cover = [IKCoverView new];
        _barsView = [IKBarsView new];
        _iconView = [UIImageView new];
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerRadius = 11;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.backgroundColor = [UIColor colorWithWhite:0.17 alpha:1];

        _appLabel = [UILabel new];
        _appLabel.font = [UIFont systemFontOfSize:11 weight:UIFontWeightMedium];
        _appLabel.textColor = [UIColor colorWithWhite:0.66 alpha:1];
        _appLabel.textAlignment = NSTextAlignmentRight;

        _row1 = [IKLineView new];
        _row2 = [IKLineView new];

        _recordDot = [UIView new];
        _recordDot.backgroundColor = [UIColor colorWithRed:1 green:0.23 blue:0.19 alpha:1];
        _recordDot.hidden = YES;
        _recordLabel = [UILabel new];
        _recordLabel.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightSemibold];
        _recordLabel.textColor = [UIColor colorWithRed:1 green:0.27 blue:0.23 alpha:1];
        _recordLabel.textAlignment = NSTextAlignmentRight;
        _recordLabel.adjustsFontSizeToFitWidth = YES;
        _recordLabel.minimumScaleFactor = 0.7;
        _recordLabel.text = @"00:00";
        _recordLabel.hidden = YES;
        _textPlane = [[UIView alloc] initWithFrame:_content.bounds];
        _textPlane.clipsToBounds = YES;
        _lyricViewport = [UIView new];
        _lyricViewport.clipsToBounds = YES;
        _lyricViewport.hidden = YES;
        _lyricContent = [UIView new];
        [_lyricViewport addSubview:_lyricContent];
        [_textPlane addSubview:_lyricViewport];
        [_textPlane addSubview:_row1];
        [_textPlane addSubview:_row2];
        for (UIView *v in @[_cover, _barsView, _iconView, _appLabel, _textPlane, _recordDot, _recordLabel]) [_content addSubview:v];
        [self applyFonts];
        self.accent = [UIColor whiteColor];
        [self applyWedgeAnimated:NO];
    }
    return self;
}

- (void)setAccent:(UIColor *)accent {
    _accent = accent;
    self.cover.accent = accent;
    [self.barsView setColor:accent];
    [self applyTextStyles];
}

// 每一行用什么颜色、要不要高亮层，取决于现在显示的是哪一类文字
- (void)applyTextStyles {
    BOOL glassMusic = self.liquidGlass && self.textKind != IKTextKindNotif;
    UIColor *dim = [UIColor colorWithWhite:1 alpha:glassMusic ? 0.82 : 0.5];
    UIColor *title = self.titleColor ?: [UIColor whiteColor];
    UIColor *lyric = self.lyricColor ?: self.accent;
    UIColor *c1 = title, *c2 = dim, *h1 = nil, *h2 = nil;
    BOOL truncates = NO;
    switch (self.textKind) {
        case IKTextKindNotif:
            c1 = self.notifTitleColor ?: [UIColor whiteColor];
            c2 = self.notifMessageColor ?: [UIColor colorWithWhite:1 alpha:0.66];
            truncates = YES;
            break;
        case IKTextKindLyric:
            // 双行：第一行歌名（自己的颜色，不带高亮），第二行歌词。单行：只有歌词
            if (self.lyricLines >= 2) { c2 = self.lyricBaseColor ?: dim; h2 = lyric; }
            else { c1 = self.lyricBaseColor ?: dim; h1 = lyric; }
            if (_previewingUpcomingLyric) {
                if (self.lyricLines >= 2) { c2 = [c2 colorWithAlphaComponent:1]; h2 = nil; }
                else { c1 = [c1 colorWithAlphaComponent:1]; h1 = nil; }
            }
            break;
        case IKTextKindPlain:
            c2 = self.artistColor ?: self.accent;
            break;
    }
    self.row1.textColor = c1;
    self.row1.artistColor = self.artistColor ?: self.accent;
    // 悬挂歌词只有开孔正下方一行，默认居中；选了“自定义”时照样按偏移摆
    NSInteger align = self.lyricAlignment;
    if (self.state == IKStateLyricHang && align != 3) align = 1;
    self.row1.alignment = self.textKind == IKTextKindNotif ? 0 : align;
    self.row2.alignment = self.row1.alignment;
    self.row1.highlightColor = h1;
    self.row1.truncates = truncates;
    self.row2.textColor = c2;
    self.row2.highlightColor = h2;
    self.row2.truncates = truncates;
    self.appLabel.textColor = self.notifTitleColor ?: [UIColor colorWithWhite:1 alpha:0.66];
    self.ring.layer.borderColor = (self.ringColor ?: self.accent).CGColor;
}

static UIFont *IKLyricFont(CGFloat size, UIFontWeight weight, NSInteger style) {
    if (style == 1) weight = UIFontWeightLight;
    if (style == 2 || style == 3) weight = UIFontWeightHeavy;
    return [UIFont systemFontOfSize:size weight:weight];
}

- (void)applyFonts {
    BOOL hang = self.state == IKStateLyricHang;
    CGFloat first = hang ? MAX(11, MIN(13, self.lyricFontSize - 4)) : self.lyricFontSize;
    CGFloat second = hang ? first : MAX(11, self.lyricFontSize - 3);
    NSInteger style = self.textKind == IKTextKindLyric ? self.lyricFontStyle : 0;
    BOOL two = self.lyricLines >= 2;
    self.row1.font = IKLyricFont(first, hang ? UIFontWeightMedium : UIFontWeightBold, two ? 0 : style);
    self.row2.font = IKLyricFont(second, hang ? UIFontWeightMedium : UIFontWeightRegular, two ? style : 0);
    CGFloat stroke = style == 2 ? -4.0 : style == 3 ? 3.0 : 0;
    self.row1.lyricStroke = two ? 0 : stroke;
    self.row2.lyricStroke = two ? stroke : 0;
    self.contextFont = IKLyricFont(two ? second : first, UIFontWeightRegular, style);
    [self setNeedsLayout];
}

- (void)setTextKind:(IKTextKind)kind {
    if (_textKind == kind) return;
    [self cancelLyricTransition];
    _textKind = kind;
    [self applyFonts];
}

- (void)setLyricFontStyle:(NSInteger)style {
    if (_lyricFontStyle == style) return;
    [self cancelLyricTransition];
    _lyricFontStyle = style;
    [self applyFonts];
}

- (void)setLyricColor:(UIColor *)lyricColor { _lyricColor = lyricColor; [self applyTextStyles]; }
- (void)setLyricBaseColor:(UIColor *)color { _lyricBaseColor = color; [self applyTextStyles]; }
- (void)setTitleColor:(UIColor *)titleColor { _titleColor = titleColor; [self applyTextStyles]; }
- (void)setArtistColor:(UIColor *)artistColor { _artistColor = artistColor; [self applyTextStyles]; }
- (void)setRingColor:(UIColor *)ringColor { _ringColor = ringColor; [self applyTextStyles]; }
- (void)setNotifTitleColor:(UIColor *)color { _notifTitleColor = color; [self applyTextStyles]; }
- (void)setNotifMessageColor:(UIColor *)color { _notifMessageColor = color; [self applyTextStyles]; }

- (void)setLyricFontSize:(CGFloat)size {
    if (fabs(_lyricFontSize - size) < 0.1) return;
    [self cancelLyricTransition];
    _lyricFontSize = size;
    [self applyFonts];
}

- (void)setState:(IKState)state {
    if (_state != state) [self cancelLyricTransition];
    BOOL hangChanged = (state == IKStateLyricHang) != (_state == IKStateLyricHang);
    if (state != IKStateLyric && state != IKStateLyricHang && state != IKStateMusicCompact) [self endStyleChange];
    _state = state;
    self.cover.squared = (state == IKStateLyricHang && self.hangSquareCover);
    [self updateRecordPulse];
    if (hangChanged) {
        [self applyFonts];
        [self applyTextStyles];
    }
    [self setNeedsLayout];
}

#pragma mark 流光描边和呼吸背光

- (void)applyGlowColors {
    NSArray<UIColor *> *colors = self.glowColors.count >= 2 ? self.glowColors : @[[UIColor whiteColor], [UIColor grayColor]];
    NSMutableArray *cg = [NSMutableArray array];
    for (UIColor *c in colors) [cg addObject:(__bridge id)c.CGColor];
    [cg addObject:(__bridge id)colors.firstObject.CGColor];   // 首尾同色，转起来没有接缝
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.glowGradient.colors = cg;
    for (NSUInteger i = 0; i < self.casters.count; i++) {
        // 几块背光从预设颜色里等间隔取色
        UIColor *c = colors[(i * colors.count) / self.casters.count];
        self.casters[i].backgroundColor = self.liquidGlass ? UIColor.clearColor : c;
        self.casters[i].layer.shadowColor = c.CGColor;
    }
    [CATransaction commit];
}

- (void)setGlowColors:(NSArray<UIColor *> *)glowColors {
    if ([_glowColors isEqualToArray:glowColors]) return;
    _glowColors = [glowColors copy];
    [self applyGlowColors];
}

- (void)setGlowSeconds:(double)glowSeconds {
    if (fabs(_glowSeconds - glowSeconds) < 0.01) return;
    _glowSeconds = glowSeconds;
    [self.glowSpinner.layer removeAnimationForKey:@"ik.glowSpin"];
    [self updateGlowAnimations];
}

- (void)setGlowBorder:(BOOL)glowBorder {
    if (_glowBorder == glowBorder) return;
    _glowBorder = glowBorder;
    self.wedgeSize = CGSizeZero;   // 进度环要往里让，扇形按新的位置重算
    [self syncGlowAlpha];
    [self updateGlowAnimations];
    [self setNeedsLayout];
}

- (void)setGlowBacklight:(BOOL)glowBacklight {
    if (_glowBacklight == glowBacklight) return;
    _glowBacklight = glowBacklight;
    [self syncGlowAlpha];
    [self updateGlowAnimations];
    [self setNeedsLayout];
}

- (void)setBacklightRadius:(CGFloat)radius {
    radius = isfinite(radius) ? MIN(48, MAX(16, radius)) : 32;
    if (_backlightRadius == radius) return;
    _backlightRadius = radius;
    for (UIView *caster in self.casters) {
        caster.layer.shadowRadius = radius * 0.75;
        caster.layer.shadowOffset = CGSizeMake(0, radius * 0.4);
    }
    [self.backlightBreather.layer removeAnimationForKey:@"ik.breath"];
    [self updateGlowAnimations];
    [self setNeedsLayout];
}

// 描边跟着内容的透明度；背光在胶囊外面，还要乘上胶囊自己的透明度
- (void)syncGlowAlpha {
    self.glowBorderView.alpha = self.glowBorder && !self.liquidGlass ? self.contentAlpha : 0;
    self.backlight.alpha = self.glowBacklight ? self.alpha * self.contentAlpha : 0;
    self.backlight.hidden = self.hidden;
}

// 旋转和呼吸是一直跑的动画，交给渲染服务，不占主线程。关掉时移除
- (void)updateGlowAnimations {
    CALayer *spin = self.glowSpinner.layer;
    if (self.glowBorder && !self.liquidGlass && self.window) {
        if (![spin animationForKey:@"ik.glowSpin"]) {
            CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
            a.fromValue = @0;
            a.toValue = @(M_PI * 2);
            a.duration = MAX(1, self.glowSeconds);
            a.repeatCount = HUGE_VALF;
            a.removedOnCompletion = NO;
            [spin addAnimation:a forKey:@"ik.glowSpin"];
        }
    } else {
        [spin removeAnimationForKey:@"ik.glowSpin"];
    }
    CALayer *breath = self.backlightBreather.layer;
    BOOL on = self.glowBacklight && self.window;
    if (on && ![breath animationForKey:@"ik.breath"]) {
        CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
        a.fromValue = @0.35;
        a.toValue = @1;
        a.duration = 2.6;
        a.autoreverses = YES;
        a.repeatCount = HUGE_VALF;
        a.removedOnCompletion = NO;
        a.timingFunction = ease;
        [breath addAnimation:a forKey:@"ik.breath"];
        for (UIView *caster in self.casters) {
            // 模糊半径跟着呼吸变：亮的时候光散得更开
            CABasicAnimation *blur = [CABasicAnimation animationWithKeyPath:@"shadowRadius"];
            blur.fromValue = @(self.backlightRadius / 2);
            blur.toValue = @(self.backlightRadius);
            blur.duration = 2.6;
            blur.autoreverses = YES;
            blur.repeatCount = HUGE_VALF;
            blur.removedOnCompletion = NO;
            blur.timingFunction = ease;
            [caster.layer addAnimation:blur forKey:@"ik.breathBlur"];
        }
    } else if (!on) {
        [breath removeAnimationForKey:@"ik.breath"];
        for (UIView *caster in self.casters) [caster.layer removeAnimationForKey:@"ik.breathBlur"];
    }
}

// 背光是胶囊父视图里的另一个视图：胶囊换父视图、改位置、改透明度、做缩放时它都照着做。
// 这些设置如果发生在动画块里，背光就拿到同一个动画
- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    if (self.superview) {
        [self.superview insertSubview:self.backlight belowSubview:self];
        self.backlight.frame = self.frame;
    } else {
        [self.backlight removeFromSuperview];
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window && _dropMoving) [self finishGlassMorph];
    if (!self.window) [self cancelLyricTransition];
    [self updateGlowAnimations];
}

- (void)setFrame:(CGRect)frame {
    BOOL moved = !CGPointEqualToPoint(self.frame.origin, frame.origin);
    [super setFrame:frame];
    self.backlight.frame = frame;
    if (moved && self.glassSurface && !CGRectIsEmpty(self.nativeIslandFrame)) [self setNeedsLayout];
}

- (void)setTransform:(CGAffineTransform)transform {
    [super setTransform:transform];
    self.backlight.transform = transform;
}

- (void)setAlpha:(CGFloat)alpha {
    [super setAlpha:alpha];
    [self syncGlowAlpha];
}

- (void)setHidden:(BOOL)hidden {
    [super setHidden:hidden];
    [self syncGlowAlpha];
}

// 背光条藏在胶囊下半部背后，离边留够距离，圆头不会从胶囊的圆角外面露出来
- (void)layoutBacklightForSize:(CGSize)size {
    // Keep the coloured light outside a transparent shell. The larger backing
    // surface leaves room for the shadow even when its centre is punched out.
    BOOL cutOut = self.liquidGlass && self.glowBacklight;
    CGFloat pad = cutOut ? ceil(self.backlightRadius * 3) : 0;
    self.backlightBreather.frame = CGRectInset((CGRect){CGPointZero, size}, -pad, -pad);
    if (cutOut) {
        CAShapeLayer *mask = (CAShapeLayer *)self.backlightBreather.layer.mask;
        if (!mask) {
            mask = [CAShapeLayer layer];
            mask.fillRule = kCAFillRuleEvenOdd;
            mask.actions = @{@"path":NSNull.null, @"bounds":NSNull.null, @"position":NSNull.null};
            self.backlightBreather.layer.mask = mask;
        }
        mask.frame = self.backlightBreather.bounds;
        UIBezierPath *outside = [UIBezierPath bezierPathWithRect:mask.bounds];
        [outside appendPath:[UIBezierPath bezierPathWithRoundedRect:CGRectMake(pad, pad, size.width, size.height)
                                                       cornerRadius:[self shellRadiusForSize:size]]];
        mask.path = outside.CGPath;
    } else {
        self.backlightBreather.layer.mask = nil;
    }
    CGFloat inset = MAX(6, 24 - self.backlightRadius * 0.375), h = MAX(4, MIN(size.height * 0.4, 22));
    CGFloat y = size.height - h - 4, span = MAX(0, size.width - 2 * inset);
    NSUInteger n = self.casters.count;
    CGFloat each = n ? span / n : 0, w = each * 1.3;
    for (NSUInteger i = 0; i < n; i++) {
        UIView *caster = self.casters[i];
        CGFloat x = inset + each * i - (w - each) / 2;
        x = MAX(inset, MIN(x, inset + span - w));
        caster.frame = CGRectMake(x + pad, y + pad, MAX(0, w), h);
        caster.layer.cornerRadius = h / 2;
        caster.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:caster.bounds cornerRadius:h / 2].CGPath;
    }
}

- (CGFloat)ringInset {
    // 开了流光描边时，进度环让到描边里面去
    return self.glowBorder && !self.liquidGlass ? IKGlowWidth + 1 : 0.5;
}

- (void)setHangSquareCover:(BOOL)hangSquareCover {
    _hangSquareCover = hangSquareCover;
    self.cover.squared = (self.state == IKStateLyricHang && hangSquareCover);
}

- (void)setRecording:(BOOL)recording {
    if (_recording == recording) return;
    _recording = recording;
    [self updateRecordPulse];
    [self setNeedsLayout];
}

- (void)setRecordElapsed:(NSTimeInterval)recordElapsed {
    _recordElapsed = recordElapsed;
    NSInteger t = (NSInteger)MAX(0, floor(recordElapsed));
    self.recordLabel.text = t >= 3600
        ? [NSString stringWithFormat:@"%ld:%02ld:%02ld", (long)(t / 3600), (long)(t / 60 % 60), (long)(t % 60)]
        : [NSString stringWithFormat:@"%02ld:%02ld", (long)(t / 60), (long)(t % 60)];
}

// 红点一呼一吸地闪，表示正在录
- (void)updateRecordPulse {
    CALayer *dot = self.recordDot.layer;
    BOOL on = self.recording || self.state == IKStateRecord;
    if (!on) { [dot removeAnimationForKey:@"ik.recordPulse"]; return; }
    if ([dot animationForKey:@"ik.recordPulse"]) return;
    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
    a.fromValue = @1;
    a.toValue = @0.3;
    a.duration = 0.8;
    a.autoreverses = YES;
    a.repeatCount = HUGE_VALF;
    a.removedOnCompletion = NO;
    a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [dot addAnimation:a forKey:@"ik.recordPulse"];
}

- (void)setCoversCutout:(BOOL)coversCutout {
    if (_coversCutout != coversCutout) self.wedgeSize = CGSizeZero; // 圆角变了，扇形要重算
    _coversCutout = coversCutout;
    [self setNeedsLayout];
}

- (void)setCutoutBand:(CGFloat)cutoutBand {
    if (fabs(_cutoutBand - cutoutBand) < 0.01) return;
    _cutoutBand = cutoutBand;
    [self setNeedsLayout];
}

- (void)setLyricLines:(NSInteger)lyricLines {
    if (_lyricLines == lyricLines) return;
    [self cancelLyricTransition];
    _lyricLines = lyricLines;
    [self applyFonts];
    [self applyTextStyles];
    [self setNeedsLayout];
}

- (void)setLyricAlignment:(NSInteger)lyricAlignment {
    if (_lyricAlignment == lyricAlignment) return;
    _lyricAlignment = lyricAlignment;
    [self applyTextStyles];
    [self setNeedsLayout];
}

- (void)setLyricOffsetX:(CGFloat)lyricOffsetX {
    if (fabs(_lyricOffsetX - lyricOffsetX) < 0.01) return;
    _lyricOffsetX = lyricOffsetX;
    [self setNeedsLayout];
}

- (void)setLyricOffsetY:(CGFloat)lyricOffsetY {
    if (fabs(_lyricOffsetY - lyricOffsetY) < 0.01) return;
    _lyricOffsetY = lyricOffsetY;
    [self setNeedsLayout];
}

- (void)setContentAlpha:(CGFloat)contentAlpha {
    _contentAlpha = contentAlpha;
    self.content.alpha = contentAlpha;
    self.ringHolder.alpha = contentAlpha * (self.liquidGlass ? 0.55 : 1);
    [self syncGlowAlpha];
}

- (void)setOutlineOnly:(BOOL)outlineOnly {
    _outlineOnly = outlineOnly;
    self.backgroundColor = outlineOnly || self.liquidGlass ? UIColor.clearColor : UIColor.blackColor;
    self.opaque = !outlineOnly && !self.liquidGlass;
    self.glassSurface.hidden = outlineOnly;
    if (outlineOnly) self.nativeCover.hidden = YES;
    [self setNeedsLayout];
    // 红色在白底和黑色的系统岛上都看得清
    self.layer.borderColor = [UIColor colorWithRed:1.0 green:0.18 blue:0.33 alpha:1].CGColor;
    self.layer.borderWidth = outlineOnly ? 1.5 : 0;
}

- (void)setLiquidGlass:(BOOL)glass {
    if (_liquidGlass == glass) return;
    if (!glass && _dropMoving) [self finishGlassMorph];
    _liquidGlass = glass;
    if (glass) {
        self.nativeCover = [UIView new];
        self.nativeCover.hidden = YES;
        self.nativeCover.clipsToBounds = YES;
#if __has_include("TrollSpeed-Swift.h")
        UIView *ink = [UIView new];
        ink.backgroundColor = UIColor.blackColor;
        ink.userInteractionEnabled = NO;
        ScreenshotInvisibleContainer *shield = [[ScreenshotInvisibleContainer alloc] initWithContent:ink];
        [shield setupContainerAsHideContentInScreenshots];
        UIView *canvas = shield.hiddenContainer;
        if (canvas && ink.superview == canvas) {
            shield.frame = self.nativeCover.bounds;
            shield.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
            [self.nativeCover addSubview:shield];
        }
#endif
        self.nativeCover.userInteractionEnabled = NO;
        self.nativeCover.layer.cornerCurve = kCACornerCurveContinuous;
        [self insertSubview:self.nativeCover atIndex:0];
        self.glassSurface = [[IKGlassSurface alloc] initWithFrame:self.bounds];
        self.glassSurface.geometryTransition = self.resizingShell;
        [self insertSubview:self.glassSurface belowSubview:self.nativeCover];
        if (_pressed) self.content.transform = CGAffineTransformIdentity;
    } else {
        [self.glassSurface removeFromSuperview];
        [self.nativeCover removeFromSuperview];
        self.glassSurface = nil;
        self.nativeCover = nil;
    }
    IKGlassTextShadow(self.recordLabel, glass);
    [self applyTextStyles];
    self.ring.layer.borderWidth = self.ringTrack.layer.borderWidth = glass ? 1 : 2;
    self.wedgeSize = CGSizeZero;
    self.contentAlpha = _contentAlpha;
    [self updateGlowAnimations];
    [self applyGlowColors];
    self.outlineOnly = _outlineOnly;
    [self setNeedsLayout];
}

- (void)setNativeIslandFrame:(CGRect)frame {
    if (CGRectEqualToRect(_nativeIslandFrame, frame)) return;
    _nativeIslandFrame = frame;
    [self setNeedsLayout];
}

- (void)setHasNativeActivity:(BOOL)active {
    if (_hasNativeActivity == active) return;
    _hasNativeActivity = active;
    [self setNeedsLayout];
}

- (void)stopAnimations {
    [self endFollowingShell];
    [self.layer removeAllAnimations];
    [self.content.layer removeAllAnimations];
    [self.fadingSnapshot removeFromSuperview];
    [self removeRingAnimationsKeepingFades:NO];
}

- (void)stopShellAnimations {
    [self.layer removeAllAnimations];
    [self removeRingAnimationsKeepingFades:YES];
}

// 环的几个视图和胶囊一起做形变动画。胶囊的动画被拿掉时它们的也要一起拿掉，否则会和胶囊错开
- (void)removeRingAnimationsKeepingFades:(BOOL)keepFades {
    [self.nativeCover.layer removeAllAnimations];
    [self.backlightBreather.layer.mask removeAllAnimations];
    [self.glassSurface stopGeometryAnimations];
    NSMutableArray<UIView *> *views = [@[self.ringHolder, self.ringBox, self.ringTrack, self.ring, self.ringWedge,
                                         self.glowBorderView, self.glowMask, self.glowSpinner,
                                         self.backlight, self.backlightBreather] mutableCopy];
    [views addObjectsFromArray:self.casters];
    for (UIView *v in views) {
        for (NSString *key in [v.layer.animationKeys copy]) {
            if (keepFades && [key isEqualToString:@"opacity"]) continue;
            // ik. 开头的是一直在跑的动画（进度、旋转、呼吸），不属于形变
            if ([key hasPrefix:@"ik."]) continue;
            [v.layer removeAnimationForKey:key];
        }
    }
}

- (void)hideContentImmediately {
    [self.content.layer removeAllAnimations];
    [self.ringHolder.layer removeAnimationForKey:@"opacity"];
    [UIView performWithoutAnimation:^{ self.contentAlpha = 0; }];
}

// 换一类内容（音乐 ↔ 通知）时：旧内容留一张快照淡出，真正的内容先隐去，再由过渡把新内容淡入。
// 进度环不在 content 里，不受影响，由 showsProgress 自己淡入淡出
- (void)crossfadeContent {
    [self.fadingSnapshot removeFromSuperview];
    UIView *snap = nil;
    if (self.window && !self.hidden && self.alpha > 0.01 && self.content.alpha > 0.01)
        snap = [self.content snapshotViewAfterScreenUpdates:NO];
    [self.content.layer removeAllAnimations];
    [UIView performWithoutAnimation:^{ self.content.alpha = 0; }];
    _contentAlpha = 0;
    if (!snap) return;
    snap.frame = self.content.frame;
    snap.userInteractionEnabled = NO;
    // 胶囊左右对称地变宽变窄：快照跟着中线走，不贴着左边
    snap.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
        | UIViewAutoresizingFlexibleBottomMargin;
    [self insertSubview:snap aboveSubview:self.content];
    self.fadingSnapshot = snap;
    [UIView animateWithDuration:0.18 delay:0
                        options:UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ snap.alpha = 0; }
                     completion:^(BOOL finished) { [snap removeFromSuperview]; }];
}

// 按压反馈：手指按下时内容压到 0.96，松开时用阻尼小的弹簧弹回去，会略微超过 1 再回到位。
// 只缩内容，不缩黑色胶囊本身：覆盖模式下胶囊一缩，系统岛的边就露出来了
- (void)setPressed:(BOOL)pressed {
    if (_pressed == pressed) return;
    _pressed = pressed;
    if (self.glassSurface) {
        if (pressed && !_dropMoving) [self.glassSurface ripple];
        return;
    }
    UIViewAnimationOptions options = UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction;
    if (pressed) {
        [UIView animateWithDuration:0.16 delay:0 usingSpringWithDamping:0.85 initialSpringVelocity:0 options:options animations:^{
            self.content.transform = CGAffineTransformMakeScale(0.96, 0.96);
        } completion:nil];
    } else {
        [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.42 initialSpringVelocity:0.8 options:options animations:^{
            self.content.transform = CGAffineTransformIdentity;
        } completion:nil];
    }
}

- (void)playInteractionPulse {
    if (self.glassSurface) {
        if (!_dropMoving) [self.glassSurface ripple];
        return;
    }
    CAKeyframeAnimation *pulse = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pulse.values = @[@1, @0.975, @1];
    pulse.duration = 0.28;
    IKAddTransition(self.content.layer, pulse, @"interactionPulse");
}

#pragma mark 文字

- (void)setLyricContextBefore:(NSArray<NSString *> *)before after:(NSArray<NSString *> *)after {
    [self setLyricContextBefore:before after:after lineNumber:0 playSession:nil];
}

- (void)setLyricContextBefore:(NSArray<NSString *> *)before after:(NSArray<NSString *> *)after
                   lineNumber:(NSUInteger)number playSession:(NSString *)session {
    before = before ?: @[];
    after = after ?: @[];
    BOOL sameSession = _contextSession == session || [_contextSession isEqual:session];
    if (sameSession && number == _contextLineNumber && [before isEqual:self.lyricsBefore] && [after isEqual:self.lyricsAfter]) return;
    _lyricContextChanged = !sameSession || number != _contextLineNumber;
    _contextStep = sameSession && session.length && number && _contextLineNumber ? (NSInteger)number - (NSInteger)_contextLineNumber : 0;
    _contextLineNumber = number;
    _contextSession = [session copy];
    self.lyricsBefore = before;
    self.lyricsAfter = after;
    [self setNeedsLayout];
}

- (void)invalidateLyricProgress {
    [self.row1 invalidate];
    [self.row2 invalidate];
}

- (void)setNotifTitle:(NSString *)title message:(NSString *)message {
    [self setLyricContextBefore:nil after:nil];
    self.textKind = IKTextKindNotif;
    [self applyTextStyles];
    [self.row1 setText:title change:IKLineChangeFade];
    [self.row2 setText:message change:IKLineChangeFade];
    [self.row1 setDuration:0 elapsed:0 playing:NO fill:NO];
    [self.row2 setDuration:0 elapsed:0 playing:NO fill:NO];
}

- (NSUInteger)hiddenTextRows {
    BOOL firstHidden = self.row1.hidden || CGRectIsEmpty(self.row1.bounds);
    BOOL secondHidden = self.row2.hidden || CGRectIsEmpty(self.row2.bounds);
    return (firstHidden ? 1 : 0) | (secondHidden ? 2 : 0);
}

- (BOOL)isTextContentVisible {
    return self.window && !self.hidden && !self.content.hidden &&
        (self.layer.presentationLayer ?: self.layer).opacity > 0.01 &&
        (self.content.layer.presentationLayer ?: self.content.layer).opacity > 0.01;
}

- (BOOL)showsLyricText {
    if (self.textKind != IKTextKindLyric || (self.state != IKStateLyric && self.state != IKStateLyricHang)) return NO;
    IKLineView *row = self.lyricLines >= 2 ? self.row2 : self.row1;
    return row.text.length > 0;
}

static CGRect IKPlaybackViewFrame(UIView *view) {
    if (!view) return CGRectNull;
    UIWindow *window = view.window;
    CALayer *shown = view.layer.presentationLayer, *shownWindow = window.layer.presentationLayer;
    CGRect inWindow = shown && shownWindow ? [shown convertRect:shown.bounds toLayer:shownWindow]
                                         : [view convertRect:view.bounds toView:window];
    id<UICoordinateSpace> screen = window.screen.coordinateSpace;
    return screen ? [window convertRect:inWindow toCoordinateSpace:screen] : inWindow;
}

- (NSDictionary *)playbackGeometryForLyricRow:(NSUInteger)row {
    IKLineView *line = row == 1 ? self.row1 : row == 2 ? self.row2 : nil;
    NSMutableDictionary *geometry = [@{@"capsule":IKDiagnosticFrame(IKPlaybackViewFrame(self)),
        @"row":IKDiagnosticFrame(IKPlaybackViewFrame(line)), @"textWidth":@(line.textWidth),
        @"fitted":@(self.coversCutout && self.fitInset > 0)} mutableCopy];
    NSUInteger before = 0, after = 0;
    for (UILabel *label in self.contextLabels) {
        if (label.hidden) continue;
        if (label.tag < 0) before++; else after++;
    }
    geometry[@"contextRows"] = @(before + after);
    geometry[@"visibleBefore"] = @(before);
    geometry[@"visibleAfter"] = @(after);
    geometry[@"availableBefore"] = @(self.lyricsBefore.count);
    geometry[@"availableAfter"] = @(self.lyricsAfter.count);
    if (line && self.textKind == IKTextKindLyric) {
        NSString *timing = _previewingUpcomingLyric ? @"upcoming" : line.duration <= 0 ? @"currentOnly" : line.words == nil ? @"line" :
            line.words.count ? @"word" : @"wordUnknown";
        geometry[@"lyricTiming"] = timing;
        geometry[@"fillEnabled"] = @(line.fill);
        geometry[@"wordCount"] = @(line.words.count);
    }
    if (_lastMotionSample) geometry[@"motion"] = _lastMotionSample;
    return geometry;
}

- (void)setTitle:(NSString *)title subtitle:(NSString *)subtitle playing:(BOOL)playing {
    [self setLyricContextBefore:nil after:nil];
    self.textKind = IKTextKindPlain;
    [self applyTextStyles];
    [self.row1 setMusicHeading:title artist:(self.lyricLines == 1 ? subtitle : nil)];
    [self.row2 setText:subtitle change:IKLineChangeFade];
    [self.row1 setDuration:0 elapsed:0 playing:playing fill:NO];
    [self.row2 setDuration:0 elapsed:0 playing:playing fill:NO];
}

- (void)setLyric:(NSString *)lyric title:(NSString *)title
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing {
    [self setLyric:lyric title:title words:nil lineDuration:lineDuration elapsed:elapsed playing:playing];
}

- (UIImageView *)snapshotExpandedLyrics {
    UILabel *first = self.contextLabels.firstObject;
    BOOL hasNeighbors = (first && !first.hidden) || self.lyricsBefore.count || self.lyricsAfter.count;
    if (!hasNeighbors || _lyricViewport.hidden || CGRectIsEmpty(_lyricViewport.bounds) ||
        !self.textContentVisible || _changingGlassStyle || _dropMoving || self.resizingShell) return nil;
    // Capture only the previous lyric band, including an interrupted transition.
    return IKLyricSnapshot(_lyricViewport);
}

// Offsets identify repeated phrases within a known one-cue step. Record only
// neighbors which keep both their text and their non-current role.
- (NSDictionary<NSNumber *, NSValue *> *)neighborFramesAfterStep:(NSInteger)step {
    NSMutableDictionary *frames = [NSMutableDictionary dictionary];
    for (UILabel *label in self.contextLabels) {
        NSInteger offset = label.tag - step;
        if (label.hidden || offset == 0) continue;
        NSArray<NSString *> *neighbors = offset < 0 ? self.lyricsBefore : self.lyricsAfter;
        NSUInteger index = labs(offset) - 1;
        if (index >= neighbors.count || ![label.text isEqual:neighbors[index]]) continue;
        frames[@(offset)] = [NSValue valueWithCGRect:label.frame];
    }
    return frames;
}

- (void)setLyric:(NSString *)lyric title:(NSString *)title words:(NSArray<NSDictionary *> *)words
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing {
    [self setLyric:lyric title:title artist:nil words:words lineDuration:lineDuration elapsed:elapsed playing:playing];
}

- (void)setLyric:(NSString *)lyric title:(NSString *)title artist:(NSString *)artist words:(NSArray<NSDictionary *> *)words
    lineDuration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing {
    [self displayLyric:lyric title:title artist:artist words:words duration:lineDuration elapsed:elapsed playing:playing upcoming:NO];
}

- (void)setUpcomingLyric:(NSString *)lyric title:(NSString *)title artist:(NSString *)artist {
    [self displayLyric:lyric title:title artist:artist words:nil duration:0 elapsed:0 playing:NO upcoming:YES];
}

- (void)displayLyric:(NSString *)lyric title:(NSString *)title artist:(NSString *)artist words:(NSArray<NSDictionary *> *)words
            duration:(double)lineDuration elapsed:(double)elapsed playing:(BOOL)playing upcoming:(BOOL)upcoming {
    BOOL two = self.lyricLines >= 2;
    IKLineView *lyricRow = two ? self.row2 : self.row1;
    BOOL sameTimedCue = self.textKind == IKTextKindLyric && _contextLineNumber && !_lyricContextChanged;
    BOOL newCue = _lyricContextChanged || (!sameTimedCue && ![lyricRow.text isEqual:lyric ?: @""]);
    _lyricContextChanged = NO;
    IKLineChange change = self.lyricEffect == 0 ? IKLineChangeNone :
        (self.lyricEffect == 2 || [self reduceGlassMotion] ? IKLineChangeFade : IKLineChangePush);
    UIImageView *outgoing = newCue && change != IKLineChangeNone && self.textKind == IKTextKindLyric ? [self snapshotExpandedLyrics] : nil;
    CGRect oldViewport = _lyricViewport.frame;
    CGFloat fromY = NAN;
    // On an interruption the snapshot contains exactly what was on screen. Move
    // that image out as one page; never replay skipped cues or stack old pages.
    BOOL seek = change == IKLineChangePush && _contextStep && (labs(_contextStep) > 1 || _outgoingLyrics);
    NSInteger step = _contextStep;
    NSDictionary<NSNumber *, NSValue *> *neighborFrames = nil;
    if (outgoing) {
        if (!seek && change == IKLineChangePush && !_outgoingLyrics) {
            UILabel *oldNext = self.contextLabels.firstObject;
            NSInteger neighbor = _contextSession.length && _contextLineNumber ? _contextStep :
                (oldNext.tag == 1 && !oldNext.hidden && [oldNext.text isEqual:lyric]) ? 1 :
                ([self.lyricsAfter.firstObject isEqual:lyricRow.text] ? -1 : 0);
            if (neighbor == 1 || neighbor == -1) {
                fromY = CGRectGetMidY(lyricRow.frame) + neighbor * MAX(lyricRow.bounds.size.height, ceil(self.contextFont.lineHeight) + 3);
                for (UILabel *label in self.contextLabels) {
                    if (label.hidden || label.tag != neighbor) continue;
                    if (_contextStep || [label.text isEqual:lyric]) fromY = CGRectGetMidY(label.frame);
                    else fromY = NAN;
                    break;
                }
                if (isfinite(fromY)) neighborFrames = [self neighborFramesAfterStep:neighbor];
            }
        }
        [self cancelLyricTransition];
        [lyricRow cancelTextTransition];
    }
    if (_previewingUpcomingLyric != upcoming) [self setNeedsLayout];
    _previewingUpcomingLyric = upcoming;
    self.textKind = IKTextKindLyric;
    [self applyTextStyles];
    if (two) {
        [self.row1 setMusicHeading:title artist:artist];
        [self.row1 setDuration:0 elapsed:0 playing:playing fill:NO];
    } else {
        [self.row2 setText:@"" change:IKLineChangeNone];
        [self.row2 setDuration:0 elapsed:0 playing:NO fill:NO];
    }
    IKLineChange rowChange = newCue && !outgoing ? change : IKLineChangeNone;
    if (rowChange == IKLineChangePush && step && (step < 0 || seek || [lyric isEqual:lyricRow.text]))
        rowChange = step < 0 ? IKLineChangeSeekBack : IKLineChangeSeekForward;
    [lyricRow setText:lyric change:rowChange];
    [lyricRow setDuration:lineDuration elapsed:elapsed playing:playing fill:(!upcoming && self.lyricEffect == 1) words:words];
    _contextStep = 0;
    if (outgoing) {
        [self setNeedsLayout];
        [self layoutIfNeeded];
        if (!_lyricViewport.hidden) {
            outgoing.frame = CGRectOffset(oldViewport, -_lyricViewport.frame.origin.x, -_lyricViewport.frame.origin.y);
            CGFloat distance = isfinite(fromY) ? fromY - CGRectGetMidY(lyricRow.frame) : 0;
            if (seek) distance = (step > 0 ? 1 : -1) * CGRectGetHeight(_lyricViewport.bounds);
            [self transitionLyricContentFrom:outgoing distance:distance neighbors:neighborFrames seek:seek];
        }
    }
}

static void IKAnimateLyricLayer(CALayer *layer, BOOL incoming, BOOL fades, CGFloat distance, NSTimeInterval duration,
                                CAMediaTimingFunction *ease) {
    if (!fades && fabs(distance) <= 0.1) return;
    if (fades) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = incoming ? @0 : @1;
        fade.toValue = incoming ? @1 : @0;
        fade.duration = duration;
        fade.timingFunction = ease;
        IKAddTransition(layer, fade, @"ik.lyricFade");
    }
    if (fabs(distance) > 0.1) {
        CABasicAnimation *move = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        move.fromValue = @(incoming ? distance : 0);
        move.toValue = @(incoming ? 0 : -distance);
        move.duration = duration;
        move.timingFunction = ease;
        IKAddTransition(layer, move, @"ik.lyricMove");
    }
}

- (void)transitionLyricContentFrom:(UIImageView *)outgoing distance:(CGFloat)distance
                         neighbors:(NSDictionary<NSNumber *, NSValue *> *)oldFrames seek:(BOOL)seek {
    _outgoingLyrics = outgoing;
    outgoing.alpha = seek ? 1 : 0;
    if (seek) outgoing.transform = CGAffineTransformMakeTranslation(0, -distance);
    [_lyricViewport addSubview:outgoing];
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [outgoing removeFromSuperview];
        if (self->_outgoingLyrics == outgoing) self->_outgoingLyrics = nil;
    }];
    NSTimeInterval duration = seek ? 0.22 : fabs(distance) > 0.1 ? 0.30 : 0.20;
    CAMediaTimingFunction *ease = [CAMediaTimingFunction functionWithName:seek ? kCAMediaTimingFunctionEaseOut : kCAMediaTimingFunctionEaseInEaseOut];
    IKAnimateLyricLayer(outgoing.layer, NO, !seek, distance, duration, ease);
    IKAnimateLyricLayer(_lyricContent.layer, YES, !seek && !oldFrames.count, distance, duration, ease);
    if (oldFrames.count) {
        // Shared rows are drawn only by their live label. Cut their previous
        // pixels out of the snapshot so translucent text keeps its original ink.
        UIBezierPath *sharedRows = [UIBezierPath bezierPath];
        CGFloat oldTop = CGRectGetMinY(_lyricViewport.frame) + CGRectGetMinY(outgoing.frame);
        for (UIView *view in _lyricContent.subviews) {
            if (view.hidden) continue;
            NSValue *prior = oldFrames[@(view.tag)];
            if (!prior) {
                IKAnimateLyricLayer(view.layer, YES, YES, 0, duration, ease);
                continue;
            }
            CGRect old = prior.CGRectValue;
            CGRect strip = CGRectMake(0, CGRectGetMinY(old) - oldTop, outgoing.bounds.size.width, old.size.height);
            strip = CGRectIntersection(strip, outgoing.bounds);
            if (!CGRectIsEmpty(strip)) [sharedRows appendPath:[UIBezierPath bezierPathWithRect:strip]];
            CGFloat delta = CGRectGetMidY(old) - CGRectGetMidY(view.frame);
            IKAnimateLyricLayer(view.layer, YES, NO, delta - distance, duration, ease);
        }
        if (!sharedRows.empty) {
            UIImage *previous = outgoing.image;
            UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:previous.size format:previous.imageRendererFormat];
            outgoing.image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [previous drawAtPoint:CGPointZero];
                [sharedRows fillWithBlendMode:kCGBlendModeClear alpha:1];
            }];
        }
    }
    [CATransaction commit];
}

- (void)cancelLyricTransition {
    [_lyricContent.layer removeAnimationForKey:@"ik.lyricFade"];
    [_lyricContent.layer removeAnimationForKey:@"ik.lyricMove"];
    for (UIView *view in _lyricContent.subviews) {
        [view.layer removeAnimationForKey:@"ik.lyricFade"];
        [view.layer removeAnimationForKey:@"ik.lyricMove"];
    }
    [_outgoingLyrics.layer removeAnimationForKey:@"ik.lyricFade"];
    [_outgoingLyrics.layer removeAnimationForKey:@"ik.lyricMove"];
    [_outgoingLyrics removeFromSuperview];
    _outgoingLyrics = nil;
}

- (void)setLyricEffect:(NSInteger)effect {
    if (_lyricEffect == effect) return;
    _lyricEffect = effect;
    [self cancelLyricTransition];
    [self.row1 cancelTextTransition];
    [self.row2 cancelTextTransition];
}

#pragma mark 通知、音柱、进度环

- (void)setNotifIcon:(UIImage *)icon appName:(NSString *)app round:(BOOL)round {
    self.iconView.image = icon;
    self.iconView.contentMode = UIViewContentModeScaleAspectFill;
    self.iconRound = round;
    self.appLabel.text = app;
    [self setNeedsLayout];
}

- (void)setBarsAnimating:(BOOL)on {
    [self.barsView setAnimating:on];
}

// 开关进度环时淡入淡出，不再一下子出现或消失（形变期间也照常显示，见 ringHolder 的说明）
- (void)setShowsProgress:(BOOL)showsProgress {
    if (_showsProgress == showsProgress) return;
    _showsProgress = showsProgress;
    CGFloat alpha = showsProgress ? 1 : 0;
    if (!self.window) {
        [self.ringBox.layer removeAnimationForKey:@"opacity"];
        self.ringBox.alpha = alpha;
        return;
    }
    [UIView animateWithDuration:0.22 delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{ self.ringBox.alpha = alpha; } completion:nil];
}

- (void)setProgress:(CGFloat)progress {
    CGFloat p = MAX(0, MIN(1, progress));
    BOOL small = fabs(p - _progress) < 0.05;
    _progress = p;
    [self applyWedgeAnimated:(small && !self.resizingShell && self.window != nil)];
}

static CGFloat IKShellRadius(CGSize size, BOOL coversCutout) {
    return MAX(0, MIN(size.height / 2, coversCutout ? 36 : 29));
}

// 贴合原生岛时，圆角 = 原生岛圆头的半径 + 外扩：原生岛高 cutoutBand − fitInset，所以是 (cutoutBand + fitInset) / 2。
// 紧凑态里它正好是自己高度的一半；悬挂歌词更高，上面两个角仍然和原生岛的圆头同心
- (CGFloat)shellRadiusForSize:(CGSize)size {
    CGFloat radius = IKShellRadius(size, self.coversCutout);
    if (self.fitInset > 0 && self.coversCutout) radius = MIN(radius, MAX(0, (self.cutoutBand + self.fitInset) / 2));
    return radius;
}

- (void)setFitInset:(CGFloat)fitInset {
    if (fabs(_fitInset - fitInset) < 0.01) return;
    _fitInset = fitInset;
    self.wedgeSize = CGSizeZero; // 圆角变了，扇形要重算
    [self setNeedsLayout];
}

- (BOOL)recordDotHit:(CGPoint)point {
    if (self.recordDot.hidden || !self.recording) return NO;
    CGPoint center = [self.recordDot.superview convertPoint:self.recordDot.center toView:self];
    return hypot(point.x - center.x, point.y - center.y) <= 22;
}

// 按此刻看得见的胶囊尺寸，把遮罩扇形张到 progress 对应的角度。
// 形变期间每一帧都按看得见的尺寸重算一次：扇形只决定进度走到哪里，晚一帧看不出来
- (void)applyWedgeAnimated:(BOOL)animated {
    CGSize size = (self.resizingShell && self.sizeLink) ? self.drawnSize : self.bounds.size;
    self.wedgeSize = size;
    CGFloat inset = [self ringInset];
    CGFloat w = MAX(1, size.width - 2 * inset), h = MAX(1, size.height - 2 * inset);
    CGFloat r = MAX(0, [self shellRadiusForSize:size] - inset);
    CGFloat stroke = self.ring.layer.borderWidth;
    CGFloat end = IKRingAngle(w - stroke, h - stroke, MAX(0, r - stroke / 2), self.progress);
    CGFloat c = IKWedgeSide / 2, R = IKWedgeSide / 2;
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, c, c);
    for (NSInteger i = 0; i <= IKWedgeSteps; i++) {
        CGFloat a = -M_PI_2 + (end + M_PI_2) * i / IKWedgeSteps;
        CGPathAddLineToPoint(path, NULL, c + R * cos(a), c + R * sin(a));
    }
    CGPathCloseSubpath(path);
    CAShapeLayer *shape = (CAShapeLayer *)self.ringWedge.layer;
    if (animated && shape.path) {
        CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"path"];
        CAShapeLayer *shown = (CAShapeLayer *)shape.presentationLayer;
        a.fromValue = (__bridge id)((shown && shown.path) ? shown.path : shape.path);
        a.toValue = (__bridge id)path;
        a.duration = 0.25;
        a.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [shape addAnimation:a forKey:@"ik.progress"];
    } else {
        [shape removeAnimationForKey:@"ik.progress"];
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    shape.path = path;
    [CATransaction commit];
    CGPathRelease(path);
}

// 环和胶囊外形：在 layoutSubviews 里、不包 performWithoutAnimation 地设置，
// 胶囊在动画块里改尺寸时，它们就和胶囊用同一个弹簧，一帧不差
- (void)layoutShell {
    CGSize size = self.bounds.size;
    CGFloat radius = [self shellRadiusForSize:size];
    self.layer.cornerRadius = radius;
    CGRect bounds = (CGRect){CGPointZero, size};
    if (self.glassSurface) {
        self.glassSurface.frame = bounds;
        self.glassSurface.cornerLimit = radius;
        CGRect local = self.superview && !CGRectIsEmpty(self.nativeIslandFrame)
            ? [self convertRect:self.nativeIslandFrame fromView:self.superview] : CGRectZero;
        self.glassSurface.nativeCapsule = local;
        [self.glassSurface layoutIfNeeded];
        self.nativeCover.hidden = !self.hasNativeActivity || self.outlineOnly || !self.coversCutout ||
                                  CGRectIsEmpty(local) || !CGRectIntersectsRect(bounds, local);
        if (!self.nativeCover.hidden) {
            self.nativeCover.frame = local;
            self.nativeCover.layer.cornerRadius = CGRectGetHeight(self.nativeCover.bounds) / 2;
        }
    }
    // 贴合原生岛又开着流光描边时不画进度环：环让到描边里面以后，正好压在系统沿原生岛轮廓画的那圈线上
    self.ringHolder.hidden = self.fitInset > 0 && self.glowBorder && !self.liquidGlass;
    self.ringHolder.frame = bounds;
    self.ringBox.frame = bounds;
    CGFloat inset = [self ringInset];
    CGRect ringRect = CGRectInset(bounds, inset, inset);
    for (UIView *v in @[self.ringTrack, self.ring]) {
        v.frame = ringRect;
        v.layer.cornerRadius = MAX(0, radius - inset);
    }
    self.ringWedge.center = CGPointMake(ringRect.size.width / 2, ringRect.size.height / 2);
    self.glowBorderView.frame = bounds;
    self.glowMask.frame = bounds;
    self.glowMask.layer.cornerRadius = radius;
    self.glowSpinner.center = CGPointMake(size.width / 2, size.height / 2);
    [self layoutBacklightForSize:size];
}

- (void)playNotifEntrance {
    [self playNotifEntranceAfter:0];
}

// 通知的入场，只播这一遍：图标从小弹到位（带一点回弹）并淡入，标题、应用名、正文依次上滑淡入。
// 只加显示用的动画，不改视图的布局值，所以胶囊正在变形时播也没关系。
// delay 之前各元素保持“还没出现”的样子（fillMode backwards），不会先以完整大小闪一下
- (void)playNotifEntranceAfter:(NSTimeInterval)delay {
    void (^add)(CALayer *, CAAnimation *, NSString *, NSTimeInterval) = ^(CALayer *layer, CAAnimation *a, NSString *key, NSTimeInterval wait) {
        a.beginTime = [layer convertTime:CACurrentMediaTime() fromLayer:nil] + delay + wait;
        a.fillMode = kCAFillModeBackwards;
        IKAddTransition(layer, a, key);
    };
    CASpringAnimation *pop = [CASpringAnimation animationWithKeyPath:@"transform.scale"];
    pop.fromValue = @0.4;
    pop.toValue = @1;
    pop.mass = 1;
    pop.stiffness = 240;
    pop.damping = 15;
    pop.duration = pop.settlingDuration;
    add(self.iconView.layer, pop, @"notificationEntrance", 0);
    CABasicAnimation *iconFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    iconFade.fromValue = @0;
    iconFade.toValue = @1;
    iconFade.duration = 0.16;
    add(self.iconView.layer, iconFade, @"notificationEntranceFade", 0);
    NSArray<UIView *> *texts = @[self.row1, self.appLabel, self.row2];
    for (NSUInteger i = 0; i < texts.count; i++) {
        NSTimeInterval wait = 0.06 + 0.05 * i;
        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.y"];
        slide.fromValue = @9;
        slide.toValue = @0;
        slide.duration = 0.32;
        slide.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :0.9 :0.3 :1.0];
        add(texts[i].layer, slide, @"notificationEntrance", wait);
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0;
        fade.toValue = @1;
        fade.duration = 0.22;
        add(texts[i].layer, fade, @"notificationEntranceFade", wait);
    }

}

#pragma mark 布局

- (BOOL)reduceGlassMotion {
    return UIAccessibilityIsReduceMotionEnabled() || self.glassSurface.thermalState >= NSProcessInfoThermalStateCritical;
}

- (void)prepareForGlassStyleChange {
    // Flatten only the text, including a partially faded previous style.
    // Capture once per tap; the shell clock subsequently changes only opacity and clipping.
    UIImage *outgoing = nil;
    if (!CGRectIsEmpty(_textPlane.bounds) && ![self reduceGlassMotion] &&
        (_outgoingText || !self.row1.hidden || !self.row2.hidden)) {
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:_textPlane.bounds.size];
        outgoing = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            CALayer *text = self->_textPlane.layer.presentationLayer ?: self->_textPlane.layer;
            [text renderInContext:ctx.CGContext];
        }];
    }
    [self cancelLyricTransition];
    [_outgoingClip removeFromSuperview];
    _outgoingClip = nil;
    _outgoingText = nil;
    if (outgoing) {
        _outgoingClip = [[UIView alloc] initWithFrame:_textPlane.bounds];
        _outgoingClip.clipsToBounds = YES;
        _outgoingText = [[UIImageView alloc] initWithImage:outgoing];
        [_outgoingClip addSubview:_outgoingText];
        [_textPlane addSubview:_outgoingClip];
    }
    _changingGlassStyle = YES;
    _startCover = self.cover.frame;
    _startBars = self.barsView.frame;
    IKLineView *rows[] = {self.row1, self.row2};
    for (NSInteger i = 0; i < 2; i++) {
        IKLineView *row = rows[i];
        _startRows[i] = row.frame;
        _startRowAlpha[i] = row.hidden ? 0 : row.alpha;
        row.followsStyleMorph = YES;
        row.alpha = 0;
        [row cancelTextTransition];
    }
    for (UILabel *label in self.contextLabels) label.alpha = 0;
}

- (void)endStyleChange {
    if (!_changingGlassStyle) return;
    _changingGlassStyle = NO;
    self.row1.followsStyleMorph = self.row2.followsStyleMorph = NO;
    self.row1.alpha = self.row2.alpha = 1;
    for (UILabel *label in self.contextLabels) label.alpha = 1;
    [_outgoingClip removeFromSuperview];
    _outgoingClip = nil;
    _outgoingText = nil;
}

static CGRect IKBlendRect(CGRect a, CGRect b, CGFloat t) {
    return CGRectMake(a.origin.x + (b.origin.x - a.origin.x) * t, a.origin.y + (b.origin.y - a.origin.y) * t,
                      a.size.width + (b.size.width - a.size.width) * t, a.size.height + (b.size.height - a.size.height) * t);
}

// Drive both the shell and its contents from the same displayed size. An
// interrupted change starts again from the frames and opacities on screen.
- (void)layoutChangingStyleForSize:(CGSize)size {
    CGFloat dw = _dropTarget.size.width - _dropStart.size.width;
    CGFloat dh = _dropTarget.size.height - _dropStart.size.height;
    CGFloat length2 = dw * dw + dh * dh;
    CGFloat progress = length2 < 0.01 ? 1 : MIN(1, MAX(0, ((size.width - _dropStart.size.width) * dw +
                                              (size.height - _dropStart.size.height) * dh) / length2));
    self.cover.frame = IKBlendRect(_startCover, self.cover.frame, progress);
    CGRect bars = CGRectOffset(_startBars, size.width - _dropStart.size.width, 0);
    self.barsView.frame = IKBlendRect(bars, self.barsView.frame, progress);
    IKLineView *rows[] = {self.row1, self.row2};
    for (NSInteger i = 0; i < 2; i++) {
        IKLineView *row = rows[i];
        if (!row.hidden && _startRowAlpha[i] > 0) {
            CGRect blend = IKBlendRect(_startRows[i], row.frame, progress);
            if (row.superview == _lyricContent) {
                CGRect band = _lyricViewport.frame;
                blend.origin.y = MAX(CGRectGetMinY(band), MIN(blend.origin.y, CGRectGetMaxY(band) - blend.size.height));
            }
            row.frame = blend;
        }
        row.alpha = progress;
    }
    for (UILabel *label in self.contextLabels) label.alpha = progress;
    if (_outgoingClip) {
        CGFloat top = self.coversCutout ? MAX(0, self.cutoutBand - 2) : 0;
        CGFloat left = self.coversCutout || self.cover.hidden ? 0 : CGRectGetMaxX(self.cover.frame);
        CGFloat right = self.coversCutout || self.barsView.hidden ? size.width : CGRectGetMinX(self.barsView.frame);
        _outgoingClip.frame = CGRectMake(left, top, MAX(0, right - left), MAX(0, size.height - top));
        CGSize original = _outgoingText.image.size;
        _outgoingText.frame = CGRectMake((size.width - original.width) / 2 - left, -top, original.width, original.height);
        _outgoingClip.alpha = 1 - progress;
    }
}

- (void)morphGlassToFrame:(CGRect)target {
    if (!_dropMoving) {
        CALayer *visible = self.layer.presentationLayer;
        CGRect start = visible ? visible.frame : self.frame;
        [self stopShellAnimations];
        [UIView performWithoutAnimation:^{
            self.transform = CGAffineTransformIdentity;
            self.frame = start;
        }];
        [self beginFollowingShell];
        // This motion drives the whole shell; an independent press ripple
        // would slide the glass relative to the lyrics and progress ring.
        [self.glassSurface.layer removeAnimationForKey:@"ik.glass.ripple"];
        _dropWidth = (IKDropAxis){start.size.width, 0};
        _dropHeight = (IKDropAxis){start.size.height, 0};
        _dropMidX = (IKDropAxis){CGRectGetMidX(start), 0};
        _dropTop = (IKDropAxis){CGRectGetMinY(start), 0};
        _dropLastTime = CACurrentMediaTime();
        _dropMoving = YES;
    }
    _dropStart = self.frame;
    _dropTarget = target;
    if (!self.sizeLink || [self reduceGlassMotion] || CGRectIsEmpty(_dropStart) || CGRectEqualToRect(_dropStart, target)) [self finishGlassMorph];
}

- (void)cancelGlassMorph {
    if (_dropMoving) [self endFollowingShell];
}

- (void)finishGlassMorph {
    if (!_dropMoving) return;
    [UIView performWithoutAnimation:^{
        self.frame = self->_dropTarget;
        [self endFollowingShell];
        [self layoutIfNeeded];
    }];
}

- (void)advanceGlassMorphToTime:(CFTimeInterval)now {
    if (!_dropMoving) return;
    CGFloat elapsed = now - _dropLastTime;
    if (elapsed <= 0) return;
    _dropLastTime = now;
    if (elapsed > 0.15 || [self reduceGlassMotion]) {
        [self finishGlassMorph];
        return;
    }
    CGSize from = _dropStart.size, to = _dropTarget.size;
    CGFloat allowance = self.coversCutout ? 0 : 3;
    CGFloat minW = MAX(1, MIN(from.width, to.width) - allowance);
    CGFloat minH = MAX(1, MIN(from.height, to.height) - allowance);
    CGFloat maxW = MAX(from.width, to.width) + 5;
    if (self.superview.bounds.size.width > 0) maxW = MAX(minW, MIN(maxW, self.superview.bounds.size.width));
    CGFloat maxH = MAX(from.height, to.height) + 4;
    CGFloat midX = CGRectGetMidX(_dropTarget), top = CGRectGetMinY(_dropTarget);
    // Small integration steps keep the response consistent at 30/60/120 Hz.
    NSUInteger steps = (NSUInteger)ceil(elapsed * 240);
    CGFloat dt = elapsed / steps;
    for (NSUInteger i = 0; i < steps; i++) {
        CGFloat bulge = -4 * tanh(_dropHeight.velocity / 260);
        CGFloat squeeze = -3 * tanh(_dropWidth.velocity / 400);
        IKStepDropAxis(&_dropWidth, to.width + bulge, 21, 0.77, minW, maxW, dt);
        IKStepDropAxis(&_dropHeight, to.height + squeeze, 18, 0.76, minH, maxH, dt);
        IKStepDropAxis(&_dropMidX, midX, 22, 1, MIN(midX, CGRectGetMidX(_dropStart)), MAX(midX, CGRectGetMidX(_dropStart)), dt);
        IKStepDropAxis(&_dropTop, top, 22, 1, MIN(top, CGRectGetMinY(_dropStart)), MAX(top, CGRectGetMinY(_dropStart)), dt);
    }
    CGFloat distance = MAX(MAX(fabs(_dropWidth.value - to.width), fabs(_dropHeight.value - to.height)),
                           MAX(fabs(_dropMidX.value - midX), fabs(_dropTop.value - top)));
    CGFloat speed = MAX(MAX(fabs(_dropWidth.velocity), fabs(_dropHeight.velocity)),
                        MAX(fabs(_dropMidX.velocity), fabs(_dropTop.velocity)));
    if (distance < 0.08 && speed < 1) {
        [self finishGlassMorph];
        return;
    }
    CGSize size = CGSizeMake(_dropWidth.value, _dropHeight.value);
    self.drawnFit = CGSizeMake(MIN(size.width, MAX(0, size.width + size.width - self.drawnSize.width)),
                               MIN(size.height, MAX(0, size.height + size.height - self.drawnSize.height)));
    self.drawnSize = size;
    [UIView performWithoutAnimation:^{
        self.frame = CGRectMake(self->_dropMidX.value - size.width / 2, self->_dropTop.value, size.width, size.height);
        self.glassSurface.surfaceStrain = tanh(0.22 * (self->_dropWidth.velocity / size.width - self->_dropHeight.velocity / size.height));
        [self setNeedsLayout];
        [self layoutIfNeeded];
    }];
}

- (CADisplayLink *)newShellDisplayLink {
    return [CADisplayLink displayLinkWithTarget:self selector:@selector(followShell:)];
}

- (NSProcessInfoThermalState)shellThermalState {
    return NSProcessInfo.processInfo.thermalState;
}

- (void)refreshShellRate:(NSNotification *)note {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshShellRate:nil]; });
        return;
    }
    if (!self.sizeLink) return;
    UIScreen *screen = self.window.screen ?: UIScreen.mainScreen;
    NSInteger peak = screen.maximumFramesPerSecond ?: 60;
    if (@available(iOS 15.0, *)) {
        CAFrameRateRange range = IKMotionFrameRate(peak, [self shellThermalState]);
        if (_requestedHz == range.preferred) return;
        self.sizeLink.preferredFrameRateRange = range;
        _requestedHz = range.preferred;
    } else {
        if ([self shellThermalState] >= NSProcessInfoThermalStateSerious) peak = MIN(30, peak);
        if (_requestedHz == peak) return;
        self.sizeLink.preferredFramesPerSecond = peak;
        _requestedHz = peak;
    }
    // Keep the reported callbacks and their requested rate in the same period.
    _firstTick = _previousTick = _largestTickGap = 0;
    _tickIntervals = 0;
}

- (void)beginFollowingShell {
    _dropMoving = NO;
    self.glassSurface.surfaceStrain = 0;
    if (self.resizingShell) return;
    self.resizingShell = YES;
    self.glassSurface.geometryTransition = YES;
    self.drawnSize = (self.layer.presentationLayer ?: self.layer).bounds.size;
    self.drawnFit = self.drawnSize;
    self.sizeLink = [self newShellDisplayLink];
    _requestedHz = 0;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(refreshShellRate:)
        name:NSProcessInfoThermalStateDidChangeNotification object:nil];
    [self refreshShellRate:nil];
    [self.sizeLink addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self setNeedsLayout];
}

- (void)endFollowingShell {
    [self endStyleChange];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSProcessInfoThermalStateDidChangeNotification object:nil];
    if (self.sizeLink && _tickIntervals >= 2 && _previousTick > _firstTick)
        _lastMotionSample = @{@"preferred":@(_requestedHz), @"intervals":@(_tickIntervals),
            @"callbackHz":@(_tickIntervals / (_previousTick - _firstTick)), @"maxGapMs":@(_largestTickGap * 1000)};
    _dropMoving = NO;
    self.glassSurface.surfaceStrain = 0;
    self.resizingShell = NO;
    self.glassSurface.geometryTransition = NO;
    [self.sizeLink invalidate];
    self.sizeLink = nil;
    [UIView performWithoutAnimation:^{ [self layoutContentForSize:self.bounds.size]; }];
    [self refreshWedgeIfSizeChanged];
    [self setNeedsLayout];
}

- (void)followShell:(CADisplayLink *)link {
    if (link != self.sizeLink) return;
    CFTimeInterval tick = link.timestamp;
    if (tick > _previousTick) {
        if (_previousTick > 0) {
            _tickIntervals++;
            _largestTickGap = MAX(_largestTickGap, tick - _previousTick);
        } else _firstTick = tick;
        _previousTick = tick;
    }
    if (_dropMoving) {
        [self advanceGlassMorphToTime:link.targetTimestamp];
        return;
    }
    CALayer *shownGlass = self.glassSurface.layer.presentationLayer;
    if (shownGlass) [self.glassSurface updateMaterialEdgesForSize:shownGlass.bounds.size cornerRadius:shownGlass.cornerRadius];
    CALayer *visible = self.layer.presentationLayer;
    if (!visible || CGSizeEqualToSize(visible.bounds.size,self.drawnSize)) return;
    CGSize now = visible.bounds.size, before = self.drawnSize;
    self.drawnSize = now;
    // 这里排好的内容要到下一帧才显示，那时胶囊又变了一点。变小的方向往前多看两帧判断放不放得下
    // （收起用的是先慢后快的曲线，只看一帧不够），免得最后一行文字被胶囊底边切掉；
    // 变大的方向仍按此刻的尺寸，宁可晚一帧出现
    CGSize fit = CGSizeMake(MIN(now.width, now.width + 2 * (now.width - before.width)),
                            MIN(now.height, now.height + 2 * (now.height - before.height)));
    self.drawnFit = fit;
    [UIView performWithoutAnimation:^{ [self layoutContentForSize:now fitSize:fit]; }];
    [self refreshWedgeIfSizeChanged];
}

- (void)refreshWedgeIfSizeChanged {
    CGSize size = (self.resizingShell && self.sizeLink) ? self.drawnSize : self.bounds.size;
    if (CGSizeEqualToSize(size, self.wedgeSize)) return;
    self.wedgeSize = size;
    [self applyWedgeAnimated:NO];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    // 外形和环跟着当前的动画走；内容按此刻看得见的尺寸排，不做动画
    [self layoutShell];
    CGSize size = self.resizingShell ? (self.sizeLink ? self.drawnSize : CGSizeZero) : self.bounds.size;
    // 形变期间的其他布局（属性变化触发的）沿用逐帧算出的“放不放得下”，不要把刚藏起来的内容又放出来
    CGSize fit = (self.resizingShell && self.sizeLink) ? self.drawnFit : size;
    [UIView performWithoutAnimation:^{ [self layoutContentForSize:size fitSize:fit]; }];
    [self refreshWedgeIfSizeChanged];
}

- (void)layoutContentForSize:(CGSize)size {
    [self layoutContentForSize:size fitSize:size];
}

// size 决定各元素摆在哪里；fit 决定放不放得下（形变时可能比 size 小一点，见 followShell:）
- (void)layoutContentForSize:(CGSize)size fitSize:(CGSize)fit {
    CGFloat W = size.width, H = size.height;
    // 用 bounds 和 center 摆（不用 frame）：按压反馈会给 content 加缩放，带着缩放设 frame 会把尺寸算错
    self.content.bounds = (CGRect){CGPointZero,size};
    self.content.center = CGPointMake(W / 2, H / 2);
    _textPlane.frame = self.content.bounds;

    BOOL compact = (self.state == IKStateMusicCompact);
    BOOL lyric   = (self.state == IKStateLyric);
    BOOL notif   = (self.state == IKStateNotif);
    BOOL hang    = (self.state == IKStateLyricHang);
    BOOL rec     = (self.state == IKStateRecord);
    BOOL two     = notif || (lyric && self.lyricLines >= 2);

    CGFloat bandHeight = self.cutoutBand > 0 ? self.cutoutBand : 37;
    CGRect disc = IKCoverDisc(size, self.cutoutWidth, bandHeight);
    IKCoverTextLayout rows = IKCoverRows(size, bandHeight, notif ? 70 : CGRectGetMaxX(disc) + 12, two);
    CGRect fitDisc = IKCoverDisc(fit, self.cutoutWidth, bandHeight);
    IKCoverTextLayout fitRows = IKCoverRows(fit, bandHeight, notif ? 70 : CGRectGetMaxX(fitDisc) + 12, two);
    CGFloat side = MAX(0,(W-self.cutoutWidth)/2);
    // 贴合原生岛时两侧只有原生岛圆头那么宽（约 30），封面和音柱缩小后放得下
    BOOL fitted = self.fitInset > 0 && self.coversCutout && (compact || hang);
    BOOL decorFits = !self.coversCutout || MAX(0, (fit.width - self.cutoutWidth) / 2) >= (fitted ? 24 : 32);
    BOOL textFits = self.coversCutout ? fitRows.fits
        : (fit.width >= (notif ? 200 : 104) && fit.height >= (two ? 42 : 24));
    if (hang) {
        // 悬挂歌词：文字那一行在开孔下沿，左右夹在封面和音柱之间
        textFits = self.coversCutout
            ? (fit.height >= bandHeight + (fitted ? 19 : 17) && fit.width >= self.cutoutWidth + (fitted ? 0 : 40))
            : (fit.width >= 120 && fit.height >= 22);
        if (self.coversCutout) decorFits = decorFits && fit.height >= 33;
    }
    // 贴合时两侧放不下“音柱 + 红点”：放歌同时录屏就只显示红点
    BOOL dotOnly = fitted && self.recording;
    self.cover.hidden    = !(compact || lyric || hang) || !decorFits || (self.coversCutout && lyric && fitDisc.size.width < 22);
    self.barsView.hidden = !(compact || lyric || hang) || !decorFits || dotOnly;
    self.iconView.hidden = !notif || !decorFits;
    self.appLabel.hidden = !notif || !decorFits;
    self.row1.hidden     = !(lyric || notif || hang) || !textFits;
    self.row2.hidden     = !two || !textFits;
    self.recordLabel.hidden = !rec || !decorFits;
    self.recordDot.hidden = !decorFits || !(rec || (self.recording && (compact || lyric || hang)));

    if (!self.coversCutout) {
        // 独立胶囊：左边封面或图标，中间文字，右边音柱
        if (compact) {
            self.cover.frame = CGRectMake(4, (H - 26) / 2, 26, 26);
            self.barsView.frame = CGRectMake(W - 12 - 18, (H - 16) / 2, 18, 16);
        } else if (lyric) {
            CGFloat c = MIN(56, MAX(0, MIN(H - 12, W / 3)));
            self.cover.frame = CGRectMake(6, (H - c) / 2, c, c);
            self.barsView.frame = CGRectMake(W - 16 - 18, (H - 16) / 2, 18, 16);
            CGFloat x = 6 + c + 10, w = MAX(0,W - x - 16 - 18 - 10);
            if (two) {
                self.row1.frame = CGRectMake(x, H / 2 - 21, w, 22);
                self.row2.frame = CGRectMake(x, H / 2 + 2, w, 18);
            } else {
                self.row1.frame = CGRectMake(x, (H - 22) / 2, w, 22);
            }
        } else if (notif) {
            self.iconView.frame = CGRectMake(8, (H - 42) / 2, 42, 42);
            CGFloat x = 60, w = W - x - 18;
            CGFloat appWidth = 96;
            self.appLabel.frame = CGRectMake(W - 18 - appWidth, H / 2 - 19, appWidth, 16);
            self.row1.frame = CGRectMake(x, H / 2 - 21, MAX(0,w - appWidth - 6), 22);
            self.row2.frame = CGRectMake(x, H / 2 + 2, w, 18);
        } else if (hang) {
            CGFloat a = MAX(0, MIN(20, H - 8));
            self.cover.frame = CGRectMake(6, (H - a) / 2, a, a);
            self.barsView.frame = CGRectMake(W - 10 - 16, (H - 12) / 2, 16, 12);
            CGFloat x = 6 + a + 8;
            self.row1.frame = CGRectMake(x, (H - 16) / 2, MAX(0, CGRectGetMinX(self.barsView.frame) - 8 - x), 16);
        } else if (rec) {
            self.recordDot.frame = CGRectMake(12, (H - 10) / 2, 10, 10);
            self.recordLabel.frame = CGRectMake(W - 12 - 64, (H - 18) / 2, 64, 18);
        }
    } else {
        // 开孔占据顶部 band 高、居中 cutoutWidth 宽的区域，文字一律放到它下面
        CGFloat band = self.cutoutBand > 0 ? self.cutoutBand : 37;
        if (fitted) {
            // 贴合原生岛：封面和音柱各自放在开孔一侧那一小块的正中，上下对着原生岛那一行的中线（开孔上沿在 fitInset）。
            // 悬挂歌词的那行字放在原生岛下沿之下，留 3 给系统画的那圈线，左右用满整个胶囊
            CGFloat rowMid = (self.fitInset + band) / 2;
            CGFloat a = MAX(0, MIN(27, MIN(side - 7, band - self.fitInset - 8)));
            self.cover.frame = CGRectMake((side - a) / 2 + 0.5, rowMid - a / 2, a, a);
            CGFloat bw = MAX(0, MIN(18, side - 12)), bh = 14;
            self.barsView.frame = CGRectMake(W - side + (side - bw) / 2 - 0.5, rowMid - bh / 2, bw, bh);
            if (hang) self.row1.frame = CGRectMake(10, band + 3, MAX(0, W - 20), 16);
        } else if (compact) {
            self.cover.frame = CGRectMake(5, (H - 27) / 2, 27, 27);
            self.barsView.frame = CGRectMake(W - 14 - 18, (H - 16) / 2, 18, 16);
        } else if (lyric) {
            self.cover.frame = disc;
            self.barsView.frame = CGRectMake(W - 20 - 18, (band - 16) / 2, 18, 16);
            self.row1.frame = rows.first;
            self.row2.frame = rows.second;
        } else if (notif) {
            CGFloat iconSize = MAX(0,MIN(44,MIN(H-6,side-14)));
            self.iconView.frame = CGRectMake(14, (H-iconSize)/2, iconSize, iconSize);
            CGFloat ax = W / 2 + self.cutoutWidth / 2 + 6;
            self.appLabel.frame = CGRectMake(ax, (band - 16) / 2, MAX(0, W - ax - 16), 16);
            self.row1.frame = rows.first;
            self.row2.frame = rows.second;
        } else if (hang) {
            // 方形专辑图和音柱在整个胶囊里上下居中，歌词贴着开孔下沿，左右夹在两者之间
            CGFloat a = MAX(0, MIN(27, H - 14));
            self.cover.frame = CGRectMake(10, (H - a) / 2, a, a);
            self.barsView.frame = CGRectMake(W - 12 - 18, (H - 16) / 2, 18, 16);
            CGFloat x = 10 + a + 8;
            self.row1.frame = CGRectMake(x, band - 1, MAX(0, CGRectGetMinX(self.barsView.frame) - 8 - x), 16);
        } else if (rec) {
            self.recordDot.frame = CGRectMake(16, (H - 10) / 2, 10, 10);
            // 时长只放在开孔右边那一块里，不伸进开孔
            CGFloat lx = MAX(W / 2 + self.cutoutWidth / 2 + 4, W - 14 - 64);
            self.recordLabel.frame = CGRectMake(lx, (H - 18) / 2, MAX(0, W - 14 - lx), 18);
        }
    }
    if (self.recording && !rec) {
        // 音乐状态里的录屏提示：音柱左边一个小红点
        CGRect bars = self.barsView.frame;
        self.recordDot.frame = dotOnly ? CGRectMake(CGRectGetMidX(bars) - 4, CGRectGetMidY(bars) - 4, 8, 8)
                                       : CGRectMake(CGRectGetMinX(bars) - 8 - 7, CGRectGetMidY(bars) - 3.5, 7, 7);
    }
    self.recordDot.layer.cornerRadius = self.recordDot.bounds.size.width / 2;
    [self placeTextForSize:size lyric:(lyric || hang) two:two band:(hang ? bandHeight - 2 : bandHeight)];
    [self layoutLyricContextForSize:size fit:fit two:two band:bandHeight];
    if (_changingGlassStyle && _dropMoving) [self layoutChangingStyleForSize:size];
    self.iconView.layer.cornerRadius = self.iconRound ? self.iconView.bounds.size.width / 2 : 11;
    [self.content layoutIfNeeded];
}

// The heading stays outside the lyric band. Keep the active cue at its
// midpoint whenever a complete next row fits below it, even at the final cue.
- (void)layoutLyricContextForSize:(CGSize)size fit:(CGSize)fit two:(BOOL)two band:(CGFloat)band {
    IKLineView *current = two ? self.row2 : self.row1;
    CGFloat top = self.coversCutout ? band + 3 : 4;
    CGFloat bottom = MIN(size.height, fit.height) - 5;
    CGFloat heading = two ? CGRectGetHeight(self.row1.frame) : 0;
    CGFloat active = CGRectGetHeight(current.frame);
    CGFloat pitch = MAX(active, ceil(current.font.lineHeight) + 3);
    CGFloat freeHeight = MAX(0, bottom - top - heading - pitch);
    NSInteger slots = 0;
    if (self.textKind == IKTextKindLyric && (self.state == IKStateLyric || self.state == IKStateLyricHang) &&
        !current.hidden && current.bounds.size.width >= 36 && pitch > 3)
        slots = MIN(8, floor(freeHeight / pitch));
    CGRect row = current.frame;
    CGFloat activeSlotY = 0;
    NSInteger before = 0, after = 0;
    if (slots) {
        CGFloat offset = self.lyricAlignment == 3 ? self.lyricOffsetY : 0;
        CGFloat above = MAX(0, MIN(freeHeight - pitch, freeHeight / 2 + offset));
        if (two) {
            CGRect title = self.row1.frame;
            title.origin.y = top;
            self.row1.frame = title;
        }
        activeSlotY = top + heading + above;
        row.origin.y = activeSlotY + (pitch - active) / 2;
        current.frame = row;
        before = MIN((NSInteger)self.lyricsBefore.count, MIN(slots, floor((above + 0.001) / pitch)));
        after = MIN((NSInteger)self.lyricsAfter.count, MIN(slots, floor((freeHeight - above + 0.001) / pitch)));
    }
    NSInteger count = before + after;
    for (NSInteger i = count; i < (NSInteger)self.contextLabels.count; ++i) self.contextLabels[i].hidden = YES;
    if (!slots) {
        if (!_lyricViewport.hidden) {
            [self cancelLyricTransition];
            for (IKLineView *line in @[self.row1, self.row2])
                if (line.superview == _lyricContent) [_textPlane addSubview:line];
            _lyricViewport.hidden = YES;
        }
        return;
    }

    // Children keep their capsule-local layout coordinates. Only the visible
    // lyric band moves during a cue change; nothing can cross into the heading or cutout.
    CGFloat clipTop = two ? MAX(top, CGRectGetMaxY(self.row1.frame)) : top;
    CGRect clip = CGRectMake(0, clipTop, size.width, MAX(0, bottom - clipTop));
    if (_outgoingLyrics && !CGRectEqualToRect(clip, _lyricViewport.frame)) [self cancelLyricTransition];
    _lyricViewport.frame = clip;
    _lyricViewport.hidden = NO;
    _lyricContent.frame = CGRectOffset(_textPlane.bounds, 0, -clipTop);
    IKLineView *other = two ? self.row1 : self.row2;
    if (other.superview == _lyricContent) [_textPlane addSubview:other];
    if (current.superview != _lyricContent) [_lyricContent addSubview:current];
    if (!self.contextLabels) self.contextLabels = [NSMutableArray array];
    for (NSInteger i = 0; i < count; ++i) {
        if (i == (NSInteger)self.contextLabels.count) {
            UILabel *label = [UILabel new];
            label.lineBreakMode = NSLineBreakByTruncatingTail;
            [_lyricContent addSubview:label];
            [self.contextLabels addObject:label];
        }
        UILabel *label = self.contextLabels[i];
        label.hidden = NO;
        BOOL past = i >= after;
        NSInteger index = past ? i - after : i;
        label.tag = past ? -(index + 1) : index + 1;
        label.font = self.contextFont;
        CGFloat opacity = past ? 0.62 : (_previewingUpcomingLyric ? 1 : 0.82);
        label.textColor = [(self.lyricColor ?: UIColor.whiteColor) colorWithAlphaComponent:opacity];
        IKSetLyricLabelText(label, past ? self.lyricsBefore[index] : self.lyricsAfter[index], current.lyricStroke);
        CGFloat width = MIN(row.size.width, ceil(label.intrinsicContentSize.width));
        CGFloat x = IKTextOrigin(row.size.width, width, current.alignment, current.anchor);
        label.frame = CGRectMake(row.origin.x + x, activeSlotY + label.tag * pitch, width, pitch);
    }
}

// 歌词态的文字位置。居中和自定义都以整个胶囊的中线（= 屏幕中线）为基准，
// 而不是封面右边剩下那块文字区域的中间；自定义再加上左右、上下偏移。
// 文字只在自己那一行里移动，所以不会压到封面、音柱或胶囊边缘，到边就停住
- (void)placeTextForSize:(CGSize)size lyric:(BOOL)lyric two:(BOOL)two band:(CGFloat)band {
    if (!lyric) {
        self.row1.anchor = NAN;
        self.row2.anchor = NAN;
        return;
    }
    BOOL custom = (self.lyricAlignment == 3);
    if (custom && fabs(self.lyricOffsetY) > 0.01) {
        CGRect used = two ? CGRectUnion(self.row1.frame, self.row2.frame) : self.row1.frame;
        // 覆盖模式下不能往上移进开孔那一条
        CGFloat top = self.coversCutout ? band + 1 : 3, bottom = size.height - 3;
        CGFloat dy = MIN(bottom - CGRectGetMaxY(used), self.lyricOffsetY);
        dy = MAX(top - CGRectGetMinY(used), dy);
        self.row1.frame = CGRectOffset(self.row1.frame, 0, dy);
        if (two) self.row2.frame = CGRectOffset(self.row2.frame, 0, dy);
    }
    CGFloat mid = size.width / 2 + (custom ? self.lyricOffsetX : 0);
    self.row1.anchor = mid - CGRectGetMinX(self.row1.frame);
    self.row2.anchor = mid - CGRectGetMinX(self.row2.frame);
}

@end

#pragma mark - 岛下落珠

static void IKLayoutOverlay(UIView *overlay, UIView *container, UIInterfaceOrientation orientation) {
    CGSize size = container.bounds.size;
    BOOL rotate = UIInterfaceOrientationIsLandscape(orientation) && size.width < size.height;
    overlay.bounds = CGRectMake(0, 0, rotate ? size.height : size.width, rotate ? size.width : size.height);
    overlay.center = CGPointMake(size.width / 2, size.height / 2);
    overlay.transform = rotate ? CGAffineTransformMakeRotation(orientation == UIInterfaceOrientationLandscapeLeft ? -M_PI_2 : M_PI_2)
                               : CGAffineTransformIdentity;
}

@interface IKCodePearl : UIView
@property (nonatomic, strong) UILabel *letter;
@property (nonatomic, strong) CAGradientLayer *shine;
@property (nonatomic) CGPoint departure;
@property (nonatomic) CGFloat departureAlpha;
@property (nonatomic) CGAffineTransform departureTransform;
@end

@implementation IKCodePearl
+ (Class)layerClass { return CAGradientLayer.class; }
- (instancetype)initWithLetter:(NSString *)text tint:(UIColor *)tint classic:(BOOL)classic diameter:(CGFloat)d orbit:(BOOL)orbit {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, d, d)])) return nil;
    self.userInteractionEnabled = NO;
    CAGradientLayer *lens = (CAGradientLayer *)self.layer;
    lens.startPoint = CGPointMake(0.22, 0);
    lens.endPoint = CGPointMake(0.78, 1);
    lens.backgroundColor = UIColor.blackColor.CGColor;
    if (!classic) {
        lens.colors = @[(id)[UIColor colorWithWhite:0.42 alpha:1].CGColor,
                        (id)[UIColor colorWithWhite:0.12 alpha:1].CGColor,
                        (id)[UIColor colorWithWhite:0.035 alpha:1].CGColor,
                        (id)[tint colorWithAlphaComponent:0.53].CGColor];
        lens.locations = @[@0, @0.34, @0.68, @1];
    }
    lens.cornerRadius = orbit ? d*0.27 : d/2;
    lens.borderWidth = classic ? 1.4 : 0.85;
    lens.borderColor = [tint colorWithAlphaComponent:classic ? 0.95 : 0.72].CGColor;
    lens.shadowColor = UIColor.blackColor.CGColor;
    lens.shadowRadius = 3;
    lens.shadowOffset = CGSizeMake(0, 2);
    lens.shadowOpacity = 0.35;
    lens.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:lens.cornerRadius].CGPath;
    _shine = [CAGradientLayer layer];
    _shine.frame = CGRectMake(0.19*d, 0.07*d, 0.59*d, 0.14*d);
    _shine.cornerRadius = 0.07*d;
    _shine.transform = CATransform3DMakeRotation(-0.23, 0, 0, 1);
    _shine.colors = @[(id)UIColor.whiteColor.CGColor, (id)[UIColor.whiteColor colorWithAlphaComponent:0].CGColor];
    _shine.startPoint = CGPointMake(0.35, 0);
    _shine.endPoint = CGPointMake(0.65, 1);
    [lens addSublayer:_shine];
    if (orbit) {
        lens.colors = nil;
        lens.backgroundColor = (classic ? UIColor.blackColor : [UIColor colorWithRed:0.065 green:0.075 blue:0.15 alpha:1]).CGColor;
        _shine.hidden = YES;
        UIBezierPath *spark = [UIBezierPath bezierPath];
        CGPoint center = CGPointMake(d-5, 5);
        for (NSUInteger i = 0; i < 8; i++) {
            CGFloat radius = i%2 ? 1.2 : 4, a = i*M_PI_4;
            CGPoint tip = CGPointMake(center.x+radius*cos(a), center.y+radius*sin(a));
            if (i) [spark addLineToPoint:tip]; else [spark moveToPoint:tip];
        }
        [spark closePath];
        CAShapeLayer *star = [CAShapeLayer layer];
        star.path = spark.CGPath;
        star.fillColor = tint.CGColor;
        [lens addSublayer:star];
    }
    _letter = [[UILabel alloc] initWithFrame:self.bounds];
    _letter.textAlignment = NSTextAlignmentCenter;
    _letter.font = [UIFont monospacedDigitSystemFontOfSize:MIN(21, d * 0.60) weight:UIFontWeightBold];
    _letter.textColor = UIColor.whiteColor;
    _letter.text = text;
    [self addSubview:_letter];
    return self;
}
@end

typedef NS_ENUM(NSInteger, IKBeadPhase) { IKBeadFalling, IKBeadCopied, IKBeadReturning };
static const double IKBeadCharge = 0.18, IKBeadSpacingTime = 0.06, IKBeadFlight = 0.42;
static const double IKBeadMerge = 0.22, IKBeadReceipt = 0.8, IKBeadReturn = 0.28, IKBeadReverseStep = 0.04;
static CGFloat IKUnit(CGFloat v) { return MIN(1, MAX(0, v)); }
static CGFloat IKBeadEase(CGFloat t) { t = IKUnit(t); return t * t * (3 - 2*t); }
static CGFloat IKBeadMix(CGFloat a, CGFloat b, CGFloat t) { return a + (b-a)*t; }
static const double IKOrbitFlight = 0.68, IKOrbitStep = 0.045;
static CGPoint IKOrbitPosition(CGFloat p, CGFloat outlet, CGFloat top, CGFloat radius, CGPoint slot) {
    if (p <= 0.52) {
        CGFloat a = M_PI*(1-IKBeadEase(p/0.52));
        return CGPointMake(outlet+radius*cos(a), top+2+11*sin(a));
    }
    CGFloat u = IKBeadEase((p-0.52)/0.48), v = 1-u;
    return CGPointMake(v*v*(outlet+radius) + 2*v*u*(outlet+radius+14) + u*u*slot.x,
                       v*v*(top+2) + 2*v*u*(slot.y+9) + u*u*slot.y);
}

// Each strip ends in the exact character, including leading zeroes and case.
// The drums share one clock and settle from left to right inside a fixed bezel.
@protocol IKCodePanelMotion <NSObject>
@property (nonatomic, readonly) NSTimeInterval settleDuration;
- (void)renderAtAge:(double)age reduced:(BOOL)reduced;
@end

@interface IKCodeReel : UIView <IKCodePanelMotion>
- (instancetype)initWithCode:(NSString *)code accent:(UIColor *)accent classic:(BOOL)classic;
@end

static const CGFloat IKDrumWidth = 25, IKDrumHeight = 32;
static const double IKReelLockTime = 0.50, IKReelStep = 0.055;

@implementation IKCodeReel {
    NSArray<UIView *> *_strips;
}
+ (Class)layerClass { return CAGradientLayer.class; }
- (instancetype)initWithCode:(NSString *)code accent:(UIColor *)accent classic:(BOOL)classic {
    CGFloat width = 22 + code.length*(IKDrumWidth+2) + (code.length % 2 == 0 ? 4 : 0);
    if (!(self = [super initWithFrame:CGRectMake(0, 0, width, IKDrumHeight+10)])) return nil;
    self.userInteractionEnabled = NO;
    CAGradientLayer *bezel = (CAGradientLayer *)self.layer;
    bezel.cornerRadius = 11;
    bezel.borderWidth = 1;
    bezel.borderColor = [accent colorWithAlphaComponent:0.83].CGColor;
    bezel.backgroundColor = UIColor.blackColor.CGColor;
    if (!classic) {
        bezel.colors = @[(id)[UIColor colorWithWhite:0.33 alpha:1].CGColor,
                         (id)[UIColor colorWithWhite:0.09 alpha:1].CGColor,
                         (id)[UIColor colorWithWhite:0.15 alpha:1].CGColor];
        bezel.locations = @[@0, @0.35, @1];
    }
    bezel.shadowColor = UIColor.blackColor.CGColor;
    bezel.shadowRadius = 3;
    bezel.shadowOffset = CGSizeMake(0, 2);
    bezel.shadowOpacity = 0.4;
    bezel.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:11].CGPath;
    NSMutableArray *strips = [NSMutableArray array];
    for (NSUInteger i = 0; i < code.length; i++) {
        CGFloat x = 12 + i*(IKDrumWidth+2) + (code.length % 2 == 0 && i >= code.length/2 ? 4 : 0);
        UIView *window = [[UIView alloc] initWithFrame:CGRectMake(x, 5, IKDrumWidth, IKDrumHeight)];
        window.backgroundColor = [UIColor colorWithWhite:0.06 alpha:1];
        window.layer.cornerRadius = 4;
        window.clipsToBounds = YES;
        [self addSubview:window];
        UIView *strip = [[UIView alloc] initWithFrame:CGRectMake(0, 0, IKDrumWidth, 4*IKDrumHeight)];
        [window addSubview:strip];
        unichar letter = [code characterAtIndex:i];
        unichar first = letter >= 'a' ? 'a' : letter >= 'A' ? 'A' : '0';
        NSInteger count = first == '0' ? 10 : 26;
        for (NSInteger j = 0; j < 4; j++) {
            UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, j*IKDrumHeight, IKDrumWidth, IKDrumHeight)];
            label.text = [NSString stringWithFormat:@"%C", (unichar)(first + (letter-first+count+j-3)%count)];
            label.font = [UIFont monospacedSystemFontOfSize:22 weight:UIFontWeightSemibold];
            label.textAlignment = NSTextAlignmentCenter;
            label.textColor = UIColor.whiteColor;
            [strip addSubview:label];
        }
        CAGradientLayer *shade = [CAGradientLayer layer];
        shade.frame = window.bounds;
        shade.colors = @[(id)[UIColor.blackColor colorWithAlphaComponent:0.64].CGColor,
                         (id)UIColor.clearColor.CGColor, (id)UIColor.clearColor.CGColor,
                         (id)[UIColor.blackColor colorWithAlphaComponent:0.67].CGColor];
        shade.locations = @[@0, @0.25, @0.75, @1];
        [window.layer addSublayer:shade];
        [strips addObject:strip];
    }
    _strips = strips;
    for (NSNumber *x in @[@3, @(width-8)]) {
        CALayer *index = [CALayer layer];
        index.frame = CGRectMake(x.doubleValue, CGRectGetMidY(self.bounds)-1, 5, 2);
        index.cornerRadius = 1;
        index.backgroundColor = accent.CGColor;
        [bezel addSublayer:index];
    }
    return self;
}
- (NSTimeInterval)settleDuration { return IKReelLockTime + (_strips.count-1)*IKReelStep; }
- (void)renderAtAge:(double)age reduced:(BOOL)reduced {
    for (NSUInteger i = 0; i < _strips.count; i++) {
        CGFloat t = reduced ? 1 : IKUnit((age-i*IKReelStep)/IKReelLockTime);
        CGFloat travel = 1 - pow(1-t, 3);
        _strips[i].transform = CGAffineTransformMakeTranslation(0, -3*IKDrumHeight*travel);
    }
}
@end

// Film, neon and matrix use fixed artwork. Rasterize the few glyphs once per
// delivery. After the reveal the panel does not redraw on countdown ticks.
static UIColor *IKFlyLighten(UIColor *color, CGFloat amount);
static const CGFloat IKSignCell = 28, IKSignHeight = 44;
static const double IKFilmStep = 0.055, IKFilmFocus = 0.48, IKNeonStep = 0.065, IKNeonRise = 0.32;

static UIImage *IKSignLetter(NSString *letter, NSDictionary *attributes, CGFloat scale, UIColor *glow) {
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    if (scale > 0) format.scale = scale;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(IKSignCell, IKSignHeight) format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGSize size = [letter sizeWithAttributes:attributes];
        CGPoint point = CGPointMake((IKSignCell-size.width)/2, (IKSignHeight-size.height)/2);
        if (glow) CGContextSetShadowWithColor(context.CGContext, CGSizeZero, 3, glow.CGColor);
        [letter drawAtPoint:point withAttributes:attributes];
    }];
}

static UIImage *IKDotLetter(NSString *letter, UIColor *color) {
    enum { cols = 10, rows = 15 };
    uint8_t ink[cols*rows] = {0};
    if (letter) {
        CGContextRef mask = CGBitmapContextCreate(ink, cols, rows, 8, cols, NULL, (CGBitmapInfo)kCGImageAlphaOnly);
        if (!mask) return nil;
        CGContextTranslateCTM(mask, 0, rows);
        CGContextScaleCTM(mask, 1, -1);
        UIGraphicsPushContext(mask);
        NSDictionary *attr = @{NSFontAttributeName:[UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightBold],
                               NSForegroundColorAttributeName:UIColor.whiteColor};
        CGSize size = [letter sizeWithAttributes:attr];
        [letter drawAtPoint:CGPointMake((cols-size.width)/2, (rows-size.height)/2) withAttributes:attr];
        UIGraphicsPopContext();
        CGContextRelease(mask);
    }
    CGFloat pitch = 2.28;
    const uint8_t *coverage = ink;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(IKSignCell, IKSignHeight)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGContextRef cg = context.CGContext;
        [color setFill];
        for (NSUInteger row = 0; row < rows; row++) for (NSUInteger col = 0; col < cols; col++) {
            uint8_t sample = coverage[row*cols+col];
            if (letter && sample < 40) continue;
            CGContextSetAlpha(cg, letter ? 0.55+0.45*sample/255.0 : 1);
            CGContextFillEllipseInRect(cg, CGRectMake((IKSignCell-cols*pitch)/2+col*pitch,
                (IKSignHeight-rows*pitch)/2+row*pitch, 1.72, 1.72));
        }
    }];
}

@interface IKCodeSign : UIView <IKCodePanelMotion>
- (instancetype)initWithCode:(NSString *)code style:(IKCodeDisplayStyle)style accent:(UIColor *)accent classic:(BOOL)classic;
@end

@implementation IKCodeSign {
    IKCodeDisplayStyle _kind;
    NSArray<UIImage *> *_glyphs, *_defocused;
    UIImage *_unlit;
    UIColor *_accent, *_paper;
    double _age;
}
- (instancetype)initWithCode:(NSString *)code style:(IKCodeDisplayStyle)style accent:(UIColor *)accent classic:(BOOL)classic {
    CGFloat width = 20 + code.length*IKSignCell + (code.length == 6 || code.length == 8 ? 5 : 0);
    if (!(self = [super initWithFrame:CGRectMake(0, 0, width, IKSignHeight)])) return nil;
    _kind = style;
    _accent = accent;
    _age = -1;
    self.userInteractionEnabled = NO;
    self.opaque = NO;
    self.backgroundColor = UIColor.clearColor;
    self.layer.cornerRadius = style == IKCodeDisplayStyleNeon ? 13 : 6;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOffset = CGSizeMake(0, 2);
    self.layer.shadowRadius = 3;
    self.layer.shadowOpacity = 0.42;
    self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:self.layer.cornerRadius].CGPath;
    _paper = classic ? [UIColor colorWithWhite:0.15 alpha:1] : [UIColor colorWithRed:0.95 green:0.89 blue:0.75 alpha:1];
    UIColor *ink = classic ? UIColor.whiteColor : [UIColor colorWithRed:0.15 green:0.09 blue:0.045 alpha:1];
    NSDictionary *film = @{NSFontAttributeName:[UIFont monospacedSystemFontOfSize:24 weight:UIFontWeightBold],
                           NSForegroundColorAttributeName:ink};
    NSDictionary *tube = @{NSFontAttributeName:[UIFont monospacedSystemFontOfSize:26 weight:UIFontWeightSemibold],
                           NSStrokeWidthAttributeName:@3.5, NSStrokeColorAttributeName:IKFlyLighten(accent, 0.79)};
    UIColor *phosphor = IKFlyLighten(accent, 0.61);
    if (style == IKCodeDisplayStyleMatrix) _unlit = IKDotLetter(nil, [UIColor colorWithWhite:0.20 alpha:1]);
    NSMutableArray *glyphs = [NSMutableArray array], *soft = [NSMutableArray array];
    for (NSUInteger i = 0; i < code.length; i++) {
        NSString *letter = [code substringWithRange:NSMakeRange(i, 1)];
        UIImage *image;
        if (style == IKCodeDisplayStyleFilm) {
            image = IKSignLetter(letter, film, 0, nil);
            [soft addObject:IKSignLetter(letter, film, 0.25, nil)];
        } else if (style == IKCodeDisplayStyleNeon) {
            image = IKSignLetter(letter, tube, 0, accent);
        } else {
            image = IKDotLetter(letter, phosphor);
            if (!image) {
                image = IKSignLetter(letter, @{NSFontAttributeName:film[NSFontAttributeName],
                    NSForegroundColorAttributeName:phosphor}, 0, nil);
            }
        }
        [glyphs addObject:image];
    }
    _glyphs = glyphs;
    _defocused = soft;
    return self;
}
- (NSTimeInterval)settleDuration {
    if (_kind == IKCodeDisplayStyleFilm) return IKFilmFocus+(_glyphs.count-1)*IKFilmStep;
    if (_kind == IKCodeDisplayStyleNeon) return IKNeonRise+(_glyphs.count-1)*IKNeonStep;
    return 0.40+_glyphs.count*0.04;
}
- (void)renderAtAge:(double)age reduced:(BOOL)reduced {
    double next = reduced ? self.settleDuration : MIN(age, self.settleDuration);
    if (_age == next) return;
    _age = next;
    [self setNeedsDisplay];
}
- (void)drawRect:(CGRect)rect {
    CGContextRef cg = UIGraphicsGetCurrentContext();
    CGRect bounds = self.bounds;
    CGFloat w = CGRectGetWidth(bounds), h = CGRectGetHeight(bounds);
    UIBezierPath *casePath = [UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 0.6, 0.6) cornerRadius:self.layer.cornerRadius];
    [[UIColor colorWithWhite:0.045 alpha:1] setFill]; [casePath fill];
    [[_accent colorWithAlphaComponent:0.8] setStroke]; [casePath stroke];
    if (_kind == IKCodeDisplayStyleFilm) {
        [_paper setFill];
        UIRectFill(CGRectMake(3, 7, w-6, h-14));
        [[UIColor colorWithWhite:0.82 alpha:1] setFill];
        for (CGFloat x = 7; x < w-9; x += 11) {
            UIRectFill(CGRectMake(x, 2, 5, 2.5));
            UIRectFill(CGRectMake(x, h-4.5, 5, 2.5));
        }
    } else if (_kind == IKCodeDisplayStyleNeon) {
        [[_accent colorWithAlphaComponent:0.43] setStroke];
        [[UIBezierPath bezierPathWithRoundedRect:CGRectInset(bounds, 3.5, 3.5) cornerRadius:9.5] stroke];
    }
    CGFloat scan = w*IKUnit(_age/self.settleDuration);
    for (NSUInteger i = 0; i < _glyphs.count; i++) {
        CGFloat x = 10 + i*IKSignCell + ((_glyphs.count == 6 || _glyphs.count == 8) && i >= _glyphs.count/2 ? 5 : 0);
        CGRect cell = CGRectMake(x, 0, IKSignCell, h);
        if (_kind == IKCodeDisplayStyleFilm) {
            CGFloat p = IKBeadEase((_age-i*IKFilmStep)/IKFilmFocus);
            CGFloat bloom = sin(M_PI*p);
            [_defocused[i] drawInRect:CGRectInset(cell, -2*bloom, -bloom) blendMode:kCGBlendModeNormal alpha:bloom*0.74];
            [_glyphs[i] drawInRect:cell blendMode:kCGBlendModeNormal alpha:p*p];
        } else if (_kind == IKCodeDisplayStyleNeon) {
            CGFloat p = IKUnit((_age-i*IKNeonStep)/IKNeonRise);
            CGFloat dip = 0.22*sin(M_PI*IKUnit((p-0.25)/0.48));
            cell.origin.x += sin(2*M_PI*p)*(1-p)*1.2;
            [_glyphs[i] drawInRect:cell blendMode:kCGBlendModeNormal alpha:(0.08+0.92*IKBeadEase(p))*(1-dip)];
        } else {
            [_unlit drawInRect:cell];
            CGContextSaveGState(cg);
            CGContextClipToRect(cg, CGRectMake(0, 0, scan, h));
            [_glyphs[i] drawInRect:cell];
            CGContextRestoreGState(cg);
        }
    }
    if (_kind == IKCodeDisplayStyleMatrix && scan > 3 && scan < w-3) {
        [[_accent colorWithAlphaComponent:0.8] setFill];
        UIRectFill(CGRectMake(scan, 4, 1.5, h-8));
    }
}
@end

// The characters share their clock, right-hand dock and accessible number.
static const CGFloat IKCornerWidth = 50, IKCornerHeight = 52;
static const double IKCornerTravel = 0.82, IKCornerUnfold = 0.34;
static const double IKCornerIdleCycle = 2.6, IKCornerBlink = 0.30;

static void IKCornerPaint(UIBezierPath *path, UIColor *fill, UIColor *outline) {
    if (fill) { [fill setFill]; [path fill]; }
    if (outline) {
        [outline setStroke];
        path.lineWidth = 1.6;
        path.lineJoinStyle = kCGLineJoinRound;
        path.lineCapStyle = kCGLineCapRound;
        [path stroke];
    }
}

static UIBezierPath *IKCornerPolygon(const CGPoint *points, NSUInteger count) {
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:points[0]];
    for (NSUInteger i = 1; i < count; i++) [path addLineToPoint:points[i]];
    [path closePath];
    return path;
}

static void IKCornerHeart(CGPoint p, CGFloat r, UIColor *color) {
    UIBezierPath *heart = [UIBezierPath bezierPath];
    [heart moveToPoint:CGPointMake(p.x, p.y+r)];
    [heart addCurveToPoint:CGPointMake(p.x, p.y-r*0.45) controlPoint1:CGPointMake(p.x-2*r,p.y-r*0.45)
              controlPoint2:CGPointMake(p.x-r*0.65,p.y-1.7*r)];
    [heart addCurveToPoint:CGPointMake(p.x, p.y+r) controlPoint1:CGPointMake(p.x+r*0.65,p.y-1.7*r)
              controlPoint2:CGPointMake(p.x+2*r,p.y-r*0.45)];
    [heart closePath];
    IKCornerPaint(heart, color, nil);
}

@interface IKCornerCodePanel : UIView <IKCodePanelMotion>
- (instancetype)initWithCode:(NSString *)code style:(IKCodeDisplayStyle)style tint:(UIColor *)tint classic:(BOOL)classic;
@property (nonatomic, readonly) CGFloat expandedWidth, travel, open;
@property (nonatomic) CGFloat expression;
- (void)setTravel:(CGFloat)travel open:(CGFloat)open;
@end

@implementation IKCornerCodePanel {
    IKCodeDisplayStyle _kind;
    NSAttributedString *_text;
    NSArray<NSAttributedString *> *_flags;
    CGSize _textSize;
    UIColor *_body, *_edge, *_paper, *_detail, *_eyes;
}
- (instancetype)initWithCode:(NSString *)code style:(IKCodeDisplayStyle)style tint:(UIColor *)tint classic:(BOOL)classic {
    if (!(self = [super initWithFrame:CGRectMake(0, 0, IKCornerWidth, IKCornerHeight)])) return nil;
    _kind = style;
    _edge = [UIColor colorWithRed:0.26 green:0.16 blue:0.27 alpha:1];
    _paper = [UIColor colorWithRed:1 green:0.975 blue:0.92 alpha:1];
    _body = [UIColor colorWithRed:1 green:0.76 blue:0.81 alpha:1];
    if (style == IKCodeDisplayStyleGhost || style == IKCodeDisplayStyleRibbon)
        _body = [UIColor colorWithRed:0.85 green:0.79 blue:0.99 alpha:1];
    if (style == IKCodeDisplayStyleLock) _body = [UIColor colorWithRed:1 green:0.83 blue:0.53 alpha:1];
    BOOL darkPaper = classic && style < IKCodeDisplayStyleRabbit;
    _eyes = darkPaper ? UIColor.whiteColor : _edge;
    _detail = IKFlyLighten(tint, style >= IKCodeDisplayStyleRabbit ? 0.70 : 0.45);
    if (darkPaper) {
        _edge = _body;
        _body = [UIColor colorWithWhite:0.12 alpha:1];
        _paper = [UIColor colorWithWhite:0.16 alpha:1];
    }
    NSMutableAttributedString *letters = [[NSMutableAttributedString alloc] initWithString:code attributes:@{
        NSFontAttributeName: [UIFont monospacedSystemFontOfSize:22 weight:UIFontWeightBold],
        NSForegroundColorAttributeName: _eyes, NSKernAttributeName: @0.8
    }];
    if (code.length == 6 || code.length == 8)
        [letters addAttribute:NSKernAttributeName value:@5 range:NSMakeRange(code.length/2-1, 1)];
    _text = [letters copy];
    _textSize = _text.size;
    _expandedWidth = ceil(_textSize.width) + IKCornerWidth + 16;
    if (_kind == IKCodeDisplayStylePennants) {
        NSMutableArray *flags = [NSMutableArray arrayWithCapacity:code.length];
        for (NSUInteger i = 0; i < code.length; i++) {
            [flags addObject:[[NSAttributedString alloc] initWithString:[code substringWithRange:NSMakeRange(i, 1)]
                attributes:@{NSFontAttributeName:[UIFont monospacedSystemFontOfSize:19 weight:UIFontWeightBold],
                             NSForegroundColorAttributeName:_eyes}]];
        }
        _flags = flags;
        _expandedWidth = IKCornerWidth + 19*code.length + 4;
    }
    self.backgroundColor = UIColor.clearColor;
    self.opaque = NO;
    self.userInteractionEnabled = NO;
    self.contentMode = UIViewContentModeRedraw;
    return self;
}
- (NSTimeInterval)settleDuration { return IKCornerTravel + IKCornerUnfold; }
- (void)setTravel:(CGFloat)travel open:(CGFloat)open {
    if (_travel == travel && _open == open) return;
    _travel = travel;
    _open = open;
    self.bounds = CGRectMake(0, 0, IKBeadMix(IKCornerWidth, _expandedWidth, open), IKCornerHeight);
    [self setNeedsDisplay];
}
- (void)renderAtAge:(double)age reduced:(BOOL)reduced {
    CGFloat travel = reduced ? 1 : IKBeadEase(age/IKCornerTravel);
    CGFloat open = reduced ? 1 : IKBeadEase((age-IKCornerTravel)/IKCornerUnfold);
    if (_flags && !reduced) open = 0.80*travel + 0.20*open;
    double rest = fmod(MAX(0, age-self.settleDuration), IKCornerIdleCycle);
    CGFloat blink = IKUnit((rest-IKCornerIdleCycle+IKCornerBlink)/IKCornerBlink);
    self.expression = reduced ? 0 : sin(M_PI*blink);
    [self setTravel:travel open:open];
}
- (void)setExpression:(CGFloat)expression {
    if (fabs(_expression-expression) < 0.001) return;
    _expression = expression;
    [self setNeedsDisplay];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    CGFloat w = self.bounds.size.width;
    CGRect character = CGRectMake(w-IKCornerWidth, 2, IKCornerWidth, IKCornerHeight-4);
    CGRect label = CGRectMake(1, 6, w-IKCornerWidth, 44);
    return CGRectContainsPoint(character, point) || CGRectContainsPoint(label, point);
}
- (void)faceAt:(CGPoint)p {
    for (NSInteger side = -1; side <= 1; side += 2) {
        CGFloat eye = 4.3-3.2*_expression;
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(p.x+side*7-1.6, p.y-eye/2, 3.2, eye)], _eyes, nil);
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(p.x+side*11-2.8, p.y+2, 5.6, 2.8)],
                      [UIColor colorWithRed:0.95 green:0.51 blue:0.61 alpha:1], nil);
    }
    UIBezierPath *mouth = [UIBezierPath bezierPath];
    [mouth moveToPoint:CGPointMake(p.x-2.2, p.y+3)];
    [mouth addQuadCurveToPoint:CGPointMake(p.x+2.2, p.y+3) controlPoint:CGPointMake(p.x, p.y+6)];
    IKCornerPaint(mouth, nil, _eyes);
}
- (void)drawEnvelopeAt:(CGFloat)x {
    // Ears sit behind the folded flap. The little mint seal lifts with it.
    for (NSInteger side = -1; side <= 1; side += 2) {
        CGRect ear = CGRectMake(x + side*11-4, 3, 8, 19);
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:ear];
        IKCornerPaint(path, _body, _edge);
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectInset(ear, 2.7, 3)], _paper, nil);
    }
    CGRect envelope = CGRectMake(x-21, 16, 42, 30);
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:envelope cornerRadius:8], _body, _edge);
    UIBezierPath *flap = [UIBezierPath bezierPath];
    CGFloat tip = 28-6*_open;
    [flap moveToPoint:CGPointMake(x-18, 18)];
    [flap addQuadCurveToPoint:CGPointMake(x, tip) controlPoint:CGPointMake(x-4, tip)];
    [flap addQuadCurveToPoint:CGPointMake(x+18, 18) controlPoint:CGPointMake(x+4, tip)];
    IKCornerPaint(flap, nil, _edge);
    IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-2.8, tip-2.3, 5.6, 4.6)], _detail, _edge);
    [self faceAt:CGPointMake(x, 34)];
}
- (void)drawGhost:(CGFloat)w {
    CGFloat wave = sin(2*M_PI*_travel);
    UIBezierPath *ghost = [UIBezierPath bezierPath];
    [ghost moveToPoint:CGPointMake(2, 36)];
    [ghost addQuadCurveToPoint:CGPointMake(20, 12) controlPoint:CGPointMake(0, 15)];
    [ghost addQuadCurveToPoint:CGPointMake(w-25, 6) controlPoint:CGPointMake(w-29, 12)];
    [ghost addQuadCurveToPoint:CGPointMake(w-2, 33) controlPoint:CGPointMake(w-2, 7)];
    [ghost addLineToPoint:CGPointMake(w-2, 39)];
    CGFloat step = (w-4)/5;
    for (NSUInteger i = 0; i < 5; i++) {
        CGFloat start = w-2-i*step;
        [ghost addQuadCurveToPoint:CGPointMake(start-step, 39)
                      controlPoint:CGPointMake(start-step/2, 53 + (i%2 ? -2 : 2)*wave)];
    }
    [ghost closePath];
    IKCornerPaint(ghost, _body, _edge);
    UIBezierPath *glint = [UIBezierPath bezierPath];
    [glint moveToPoint:CGPointMake(w-21, 11)];
    [glint addQuadCurveToPoint:CGPointMake(w-10, 19) controlPoint:CGPointMake(w-13, 12)];
    IKCornerPaint(glint, nil, _paper);
    [self faceAt:CGPointMake(w-23, 27)];
}
- (void)drawLockAt:(CGFloat)x {
    CGContextRef cg = UIGraphicsGetCurrentContext();
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, x, 26);
    CGContextRotateCTM(cg, 2*M_PI*_travel);
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, 9, 1);
    CGContextRotateCTM(cg, 0.42*_open);
    UIBezierPath *shackle = [UIBezierPath bezierPath];
    [shackle moveToPoint:CGPointMake(-18, -2)];
    [shackle addLineToPoint:CGPointMake(-18, -9)];
    [shackle addArcWithCenter:CGPointMake(-9, -9) radius:9 startAngle:M_PI endAngle:2*M_PI clockwise:YES];
    [shackle addLineToPoint:CGPointZero];
    shackle.lineCapStyle = kCGLineCapRound;
    [_edge setStroke]; shackle.lineWidth = 6; [shackle stroke];
    [_detail setStroke]; shackle.lineWidth = 3; [shackle stroke];
    CGContextRestoreGState(cg);
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:CGRectMake(-17, -3, 34, 24) cornerRadius:11], _body, _edge);
    [self faceAt:CGPointMake(0, 6)];
    CGContextRestoreGState(cg);
}
- (void)drawNumberAtHeight:(CGFloat)y clipWidth:(CGFloat)width {
    if (_open <= 0 || width <= 0) return;
    CGContextRef cg = UIGraphicsGetCurrentContext();
    CGContextSaveGState(cg);
    CGContextClipToRect(cg, CGRectMake(6, 3, width, 46));
    [_text drawAtPoint:CGPointMake(9, y-_textSize.height/2)];
    CGContextRestoreGState(cg);
}

- (void)drawRabbit:(CGFloat)x {
    CGFloat peek = IKBeadEase(_travel/0.2), twitch = _expression*0.42;
    CGContextRef cg = UIGraphicsGetCurrentContext();
    for (NSInteger side = -1; side <= 1; side += 2) {
        CGContextSaveGState(cg);
        CGContextTranslateCTM(cg, x+side*6, 22);
        CGContextRotateCTM(cg, side*(0.16+twitch));
        CGRect ear = CGRectMake(-4, -19*peek, 8, 20*peek);
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:ear], _paper, _edge);
        if (peek > 0.4) IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectInset(ear, 2.5, 3)], _body, nil);
        CGContextRestoreGState(cg);
    }
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:CGRectMake(x-16, 18, 32, 26) cornerRadius:13], _paper, _edge);
    [self faceAt:CGPointMake(x, 29)];
    if (_open <= 0) return;
    CGFloat y = 16-6*_open;
    CGRect board = CGRectMake(1, y, MAX(2, x-9), 32);
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:CGRectOffset(board, 0, 2) cornerRadius:7], _body, _edge);
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:board cornerRadius:7], _paper, _edge);
    IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-14, 34, 9, 7)], _body, _edge);
    [self drawNumberAtHeight:y+16 clipWidth:self.bounds.size.width-IKCornerWidth-6];
}

- (void)drawRibbon:(CGFloat)x {
    if (_open > 0) {
        CGFloat y = 17+3*(1-_open);
        CGPoint tail[] = {{x+3,10},{x+13,20},{x+7,40},{9,46},{2,45},{8,31},{2,y+4},{x-7,y-2}};
        IKCornerPaint(IKCornerPolygon(tail, 8), _paper, _edge);
        UIBezierPath *seam = [UIBezierPath bezierPath];
        [seam moveToPoint:CGPointMake(12, 42)]; [seam addLineToPoint:CGPointMake(x-5, 37)];
        CGFloat stitch[] = {2,3};
        [seam setLineDash:stitch count:2 phase:0];
        IKCornerPaint(seam, nil, _body);
        [self drawNumberAtHeight:29 clipWidth:self.bounds.size.width-IKCornerWidth-6];
    }
    CGContextRef cg = UIGraphicsGetCurrentContext();
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, x, 15+5*(1-_open));
    CGFloat tied = 0.28+0.72*_open;
    CGContextScaleCTM(cg, tied*(1-0.14*_expression), 0.75+0.25*tied);
    for (NSInteger side = -1; side <= 1; side += 2) {
        UIBezierPath *loop = [UIBezierPath bezierPath];
        [loop moveToPoint:CGPointZero];
        [loop addQuadCurveToPoint:CGPointMake(side*20,-9) controlPoint:CGPointMake(side*19,-17)];
        [loop addQuadCurveToPoint:CGPointMake(side*17,9) controlPoint:CGPointMake(side*24,5)];
        [loop addQuadCurveToPoint:CGPointZero controlPoint:CGPointMake(side*10,8)];
        IKCornerPaint(loop, _body, _edge);
        UIBezierPath *pleat = [UIBezierPath bezierPath];
        [pleat moveToPoint:CGPointMake(side*4,1)]; [pleat addLineToPoint:CGPointMake(side*13,-2)];
        IKCornerPaint(pleat, nil, _edge);
    }
    IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:CGRectMake(-4,-5,8,10) cornerRadius:3], _detail, _edge);
    if (_expression > 0.1) {
        CGFloat r = 4*_expression;
        CGPoint glint[] = {{5,-6-r},{6,-6},{5+r,-5},{6,-4},{5,-5+r},{4,-4},{5-r,-5},{4,-6}};
        IKCornerPaint(IKCornerPolygon(glint,8), _paper, nil);
    }
    CGContextRestoreGState(cg);
}

- (void)drawBubble:(CGFloat)x {
    if (_open > 0) {
        CGFloat w = self.bounds.size.width;
        CGPoint wrapper[] = {{1,10},{11,15},{w-18,15},{w-2,9},{w-6,23},{w-1,31},{w-4,44},
                             {w-18,39},{11,40},{2,46},{5,34},{1,26},{6,20}};
        IKCornerPaint(IKCornerPolygon(wrapper,13), _body, _edge);
        IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:CGRectMake(6,13,MAX(1,x),29) cornerRadius:10], _paper, _edge);
        [self drawNumberAtHeight:28 clipWidth:w-IKCornerWidth-6];
        for (NSUInteger i = 0; i < 3; i++) {
            CGFloat angle = (i-1.0)*1.4-M_PI_2;
            CGFloat burst = sin(M_PI*_open);
            CGFloat radius = 8+14*burst;
            CGPoint p = CGPointMake(x+radius*cos(angle), 28+radius*sin(angle)-_expression*2);
            IKCornerHeart(p, 2.5+3*burst, _edge);
            IKCornerHeart(p, 1.6+2.2*burst, _body);
        }
    }
    if (_open < 0.55) {
        CGFloat inflate = 0.22+0.78*IKBeadEase(_travel/0.20);
        CGFloat pop = IKUnit(_open/0.55), r = (16+4*pop)*inflate;
        CGContextRef cg = UIGraphicsGetCurrentContext();
        CGContextSaveGState(cg);
        CGContextSetAlpha(cg, 1-pop);
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-r,26-r,r*2,r*2)], _body, _edge);
        IKCornerPaint([UIBezierPath bezierPathWithOvalInRect:CGRectMake(x-r*0.56,26-r*0.66,r*0.46,r*0.29)], _paper, nil);
        CGContextRestoreGState(cg);
    }
}

- (void)drawPennants:(CGFloat)x {
    CGFloat w = self.bounds.size.width;
    if (_open > 0) {
        CGContextRef cg = UIGraphicsGetCurrentContext();
        CGContextSaveGState(cg);
        CGContextClipToRect(cg, CGRectMake(1, 2, MAX(0, w-IKCornerWidth+2), 48));
        CGFloat start = w-IKCornerWidth-19*_flags.count;
        UIBezierPath *cord = [UIBezierPath bezierPath];
        [cord moveToPoint:CGPointMake(start-2,13)];
        [cord addQuadCurveToPoint:CGPointMake(x,12) controlPoint:CGPointMake(x*0.5,21)];
        IKCornerPaint(cord, nil, _edge);
        NSUInteger i = 0;
        for (NSAttributedString *letter in _flags) {
            CGFloat u = (i+0.5)/_flags.count;
            CGContextSaveGState(cg);
            CGContextTranslateCTM(cg, start+9.5+i*19, 13+4*sin(M_PI*u));
            CGContextRotateCTM(cg, (0.10*(1-_open)+0.07*_expression)*sin(i*0.9+_travel*7));
            CGPoint flag[] = {{-9,0},{9,0},{9,19},{0,28},{-9,19}};
            UIColor *color = i%3 == 0 ? _body : i%3 == 1 ? _paper : _detail;
            IKCornerPaint(IKCornerPolygon(flag,5), color, _edge);
            [letter drawAtPoint:CGPointMake(-letter.size.width/2, 11-letter.size.height/2)];
            CGContextRestoreGState(cg);
            i++;
        }
        CGContextRestoreGState(cg);
    }
    UIBezierPath *cloud = [UIBezierPath bezierPath];
    [cloud moveToPoint:CGPointMake(x-13,39)];
    [cloud addCurveToPoint:CGPointMake(x-13,20) controlPoint1:CGPointMake(x-27,39) controlPoint2:CGPointMake(x-27,22)];
    [cloud addCurveToPoint:CGPointMake(x+12,17) controlPoint1:CGPointMake(x-12,4) controlPoint2:CGPointMake(x+7,3)];
    [cloud addCurveToPoint:CGPointMake(x+14,39) controlPoint1:CGPointMake(x+27,14) controlPoint2:CGPointMake(x+28,38)];
    [cloud closePath];
    IKCornerPaint(cloud, _paper, _edge);
    [self faceAt:CGPointMake(x,27)];
}

- (void)drawRect:(CGRect)rect {
    CGFloat w = self.bounds.size.width;
    CGFloat x = w-IKCornerWidth/2;
    switch (_kind) {
        case IKCodeDisplayStyleRabbit: [self drawRabbit:x]; return;
        case IKCodeDisplayStyleRibbon: [self drawRibbon:x]; return;
        case IKCodeDisplayStyleBubble: [self drawBubble:x]; return;
        case IKCodeDisplayStylePennants: [self drawPennants:x]; return;
        default: break;
    }
    if (_kind == IKCodeDisplayStyleGhost) {
        [self drawGhost:w];
    } else {
        if (_open > 0) {
            CGRect slip = CGRectMake(1, 12, x, 32);
            IKCornerPaint([UIBezierPath bezierPathWithRoundedRect:slip cornerRadius:_kind == IKCodeDisplayStyleLock ? 4 : 9],
                          _paper, _edge);
            if (_kind == IKCodeDisplayStyleLock) {
                UIBezierPath *perforation = [UIBezierPath bezierPath];
                [perforation moveToPoint:CGPointMake(x-20, 15)];
                [perforation addLineToPoint:CGPointMake(x-20, 41)];
                CGFloat dash[] = {2, 3};
                [perforation setLineDash:dash count:2 phase:0];
                IKCornerPaint(perforation, nil, _edge);
            }
        }
        if (_kind == IKCodeDisplayStyleEnvelope) [self drawEnvelopeAt:x];
        else [self drawLockAt:x];
    }
    [self drawNumberAtHeight:28 clipWidth:w-IKCornerWidth-7];
}
@end

@implementation IKCodeBeadsView {
    NSArray<IKCodePearl *> *_pearls;
    UIView<IKCodePanelMotion> *_panel;
    IKCornerCodePanel *_corner;
    UIEdgeInsets _cornerInsets;
    CGFloat _cornerDepartureOpen, _cornerDepartureWidth;
    CAShapeLayer *_neck, *_orbitTrail, *_ribbonTail;
    CGFloat _ribbonOpacity;
    NSTimer *_idleWake;
    UIView *_countdown, *_ripple;
    UILabel *_receipt, *_failure;
    NSString *_hintBeforeFailure;
    CADisplayLink *_link;
    IKBeadPhase _phase;
    CFTimeInterval _began, _phaseStart, _stay, _failureUntil;
    CGRect _receiptDeparture;
    CGPoint _panelDeparture;
    CGAffineTransform _panelTransform;
    CGFloat _receiptOpacity, _panelOpacity, _lineOpacity, _neckOpacity, _trailOpacity;
    NSInteger _lastReturningPearl;
    BOOL _reduced, _classic, _settled, _offersForegroundCopy, _copyPending;
}

- (instancetype)initWithCode:(NSString *)code tint:(UIColor *)tint classic:(BOOL)classic
                    duration:(NSTimeInterval)duration reduceMotion:(BOOL)reduceMotion {
    return [self initWithCode:code tint:tint classic:classic duration:duration reduceMotion:reduceMotion style:IKCodeDisplayStyleBeads];
}

- (instancetype)initWithCode:(NSString *)code tint:(UIColor *)tint classic:(BOOL)classic
                    duration:(NSTimeInterval)duration reduceMotion:(BOOL)reduceMotion style:(IKCodeDisplayStyle)style {
    if (code.length < 4 || code.length > 8 || !(self = [super initWithFrame:CGRectZero])) return nil;
    _code = [code copy];
    _stay = duration;
    _reduced = reduceMotion;
    _classic = classic;
    _style = IKCodeStyleForValue(style);
    self.backgroundColor = UIColor.clearColor;
    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"验证码";
    self.accessibilityTraits = UIAccessibilityTraitButton;
    UIColor *accent = tint ?: UIColor.systemTealColor;
    _neck = [CAShapeLayer layer];
    _neck.fillColor = [UIColor colorWithWhite:0.065 alpha:1].CGColor;
    _neck.strokeColor = [accent colorWithAlphaComponent:0.8].CGColor;
    _neck.lineWidth = 1;
    _neck.shadowColor = accent.CGColor;
    _neck.shadowRadius = 3;
    _neck.shadowOpacity = 0.45;
    _neck.shadowOffset = CGSizeZero;
    [self.layer addSublayer:_neck];
    if (_style == IKCodeDisplayStyleOrbit) {
        _orbitTrail = [CAShapeLayer layer];
        _orbitTrail.fillColor = nil;
        _orbitTrail.strokeColor = IKFlyLighten(accent, 0.50).CGColor;
        _orbitTrail.lineWidth = 1.5;
        _orbitTrail.lineCap = kCALineCapRound;
        [self.layer addSublayer:_orbitTrail];
    }
    CGFloat d = code.length < 7 ? 36 : 32;
    NSMutableArray *pearls = [NSMutableArray arrayWithCapacity:code.length], *letters = [NSMutableArray arrayWithCapacity:code.length];
    for (NSUInteger i = 0; i < code.length; i++) {
        NSString *letter = [code substringWithRange:NSMakeRange(i, 1)];
        [letters addObject:letter];
        if (_style != IKCodeDisplayStyleBeads && !_orbitTrail) continue;
        IKCodePearl *pearl = [[IKCodePearl alloc] initWithLetter:letter tint:accent classic:classic diameter:d orbit:_orbitTrail != nil];
        [pearls addObject:pearl];
        [self addSubview:pearl];
    }
    _pearls = pearls;
    self.accessibilityValue = [letters componentsJoinedByString:@" "];
    if (_style == IKCodeDisplayStyleReel) {
        _panel = [[IKCodeReel alloc] initWithCode:code accent:accent classic:classic];
    } else if (_style >= IKCodeDisplayStyleEnvelope) {
        _corner = [[IKCornerCodePanel alloc] initWithCode:code style:_style tint:accent classic:classic];
        _panel = _corner;
    } else if (!_pearls.count) {
        _panel = [[IKCodeSign alloc] initWithCode:code style:_style accent:accent classic:classic];
    }
    if (_panel) [self addSubview:_panel];
    if (_style == IKCodeDisplayStyleRibbon) {
        _ribbonTail = [CAShapeLayer layer];
        _ribbonTail.fillColor = nil;
        _ribbonTail.strokeColor = [UIColor colorWithRed:0.85 green:0.73 blue:0.96 alpha:1].CGColor;
        _ribbonTail.lineWidth = 5;
        _ribbonTail.lineCap = kCALineCapRound;
        _ribbonTail.lineJoin = kCALineJoinRound;
        [self.layer insertSublayer:_ribbonTail below:_panel.layer];
    }
    _countdown = [UIView new];
    _countdown.userInteractionEnabled = NO;
    _countdown.backgroundColor = accent;
    _countdown.layer.cornerRadius = 1;
    _countdown.layer.shadowColor = UIColor.blackColor.CGColor;
    _countdown.layer.shadowOpacity = 0.55;
    _countdown.layer.shadowRadius = 1;
    _countdown.layer.shadowOffset = CGSizeZero;
    [self addSubview:_countdown];
    _receipt = [UILabel new];
    _receipt.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    _receipt.textColor = UIColor.whiteColor;
    _receipt.textAlignment = NSTextAlignmentCenter;
    _receipt.backgroundColor = [UIColor colorWithWhite:0.08 alpha:1];
    _receipt.layer.borderColor = accent.CGColor;
    _receipt.layer.borderWidth = 1;
    _receipt.clipsToBounds = YES;
    _receipt.alpha = 0;
    [self addSubview:_receipt];
    _failure = [UILabel new];
    _failure.text = @"复制失败 · 点按重试";
    _failure.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _failure.textColor = UIColor.whiteColor;
    _failure.backgroundColor = [UIColor colorWithWhite:0.10 alpha:0.96];
    _failure.textAlignment = NSTextAlignmentCenter;
    _failure.layer.cornerRadius = 8;
    _failure.clipsToBounds = YES;
    _failure.hidden = YES;
    [self addSubview:_failure];
    _ripple = [UIView new];
    _ripple.layer.borderColor = accent.CGColor;
    _ripple.layer.borderWidth = 1;
    _ripple.userInteractionEnabled = NO;
    [self addSubview:_ripple];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tap:)];
    UISwipeGestureRecognizer *swipe = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(retract)];
    swipe.direction = UISwipeGestureRecognizerDirectionUp;
    [self addGestureRecognizer:swipe];
    [self addGestureRecognizer:tap];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(motionChanged)
        name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
    return self;
}

- (void)layoutInContainer:(UIView *)container orientation:(UIInterfaceOrientation)orientation {
    IKLayoutOverlay(self, container, orientation);
    if (_corner || self.placement == IKCodePlacementTopCorner) {
        CGRect safe = [self convertRect:UIEdgeInsetsInsetRect(container.bounds, container.safeAreaInsets) fromView:container];
        if (CGRectIsEmpty(safe)) safe = self.bounds;
        _cornerInsets = UIEdgeInsetsMake(MAX(0, CGRectGetMinY(safe)), MAX(0, CGRectGetMinX(safe)), 0,
                                        MAX(0, CGRectGetWidth(self.bounds)-CGRectGetMaxX(safe)));
        // Some HUD windows have no lateral safe insets even over the camera.
        if (UIInterfaceOrientationIsLandscape(orientation) && MAX(_cornerInsets.left, _cornerInsets.right) < 1) {
            _cornerInsets.left = _cornerInsets.right = 48;
        }
    }
    if (_link.paused) [self renderAt:CACurrentMediaTime()];
}

- (void)start {
    if (!_code || _link) return;
    _began = CACurrentMediaTime();
    self.hidden = self.canBegin != nil;
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(frame:)];
    _link.preferredFramesPerSecond = 60;
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    [self renderAt:_began];
}
- (void)motionChanged {
    _reduced = UIAccessibilityIsReduceMotionEnabled();
    _link.paused = NO;
    if (_link) [self renderAt:CACurrentMediaTime()];
}
- (void)frame:(CADisplayLink *)link { [self renderAt:link.timestamp]; }
- (BOOL)openFailureSource {
    if (_copyPending || !self.onOpenSource || _failure.hidden || self.hidden || !_code || _phase != IKBeadFalling) return NO;
    if (self.onOpenSource()) return YES;
    [self showCopyIssue:@"来源未打开" foreground:_offersForegroundCopy pending:NO];
    return NO;
}
- (void)tap:(UITapGestureRecognizer *)tap {
    CGPoint point = [tap locationInView:self];
    if (self.onOpenSource && !_failure.hidden && CGRectContainsPoint(_failure.frame, point) &&
        (!_offersForegroundCopy || point.x >= CGRectGetMidX(_failure.frame))) {
        [self openFailureSource];
    } else {
        [self accessibilityActivate];
    }
}
- (BOOL)accessibilityActivate {
    if (_copyPending || self.hidden || _phase != IKBeadFalling || !_code || !self.onTap) return NO;
    self.onTap();
    return YES;
}
- (BOOL)accessibilityPerformEscape { [self retract]; return YES; }
- (CGRect)accessibilityFrame {
    if (!_code || _phase == IKBeadReturning) return CGRectZero;
    CGRect region = _phase == IKBeadCopied ? _receipt.frame : CGRectNull;
    if (_phase == IKBeadFalling) {
        if (_panel && _panel.alpha > 0.25) region = _panel.frame;
        for (IKCodePearl *pearl in _pearls)
            if (pearl.alpha > 0.25) region = CGRectUnion(region, pearl.frame);
    }
    return CGRectIsNull(region) ? CGRectZero : UIAccessibilityConvertFrameToScreenCoordinates(region, self);
}

- (void)saveDeparture {
    [_idleWake invalidate];
    _idleWake = nil;
    for (IKCodePearl *pearl in _pearls) {
        pearl.departure = pearl.center;
        pearl.departureAlpha = pearl.alpha;
        pearl.departureTransform = pearl.transform;
    }
    _panelDeparture = _panel.center;
    _panelTransform = _panel.transform;
    _panelOpacity = _panel.alpha;
    _cornerDepartureOpen = _corner.open;
    _cornerDepartureWidth = _corner.bounds.size.width;
    _receiptDeparture = _receipt.frame;
    _receiptOpacity = _receipt.alpha;
    _lineOpacity = _countdown.alpha;
    _neckOpacity = _neck.hidden ? 0 : _neck.opacity;
    _trailOpacity = _orbitTrail.opacity;
    _ribbonOpacity = _ribbonTail.opacity;
    _failure.hidden = YES;
    self.accessibilityCustomActions = nil;
    _link.paused = NO;
}
- (void)showCopied {
    [self showCopyReceipt:@"已复制"];
}
- (void)showCopyReceipt:(NSString *)message {
    if (_phase != IKBeadFalling || !_code) return;
    [self saveDeparture];
    _phase = IKBeadCopied;
    _phaseStart = CACurrentMediaTime();
    _receipt.text = [message isEqual:@"已复制"] ? @"✓  已复制" : message;
    self.accessibilityLabel = message;
    self.accessibilityValue = nil;
    self.accessibilityHint = nil;
    if (!self.demonstratesCopy) UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, message);
}
- (void)showCopyFailure {
    [self showCopyIssue:@"复制失败"];
}
- (void)showCopyIssue:(NSString *)message {
    [self showCopyIssue:message foreground:NO pending:NO];
}
- (void)offerForegroundCopy:(NSString *)message {
    [self showCopyIssue:message foreground:YES pending:NO];
}
- (void)showCopyInProgress {
    [self showCopyIssue:@"正在前台复制" foreground:NO pending:YES];
}
- (void)showCopyIssue:(NSString *)message foreground:(BOOL)foreground pending:(BOOL)pending {
    if (_phase != IKBeadFalling || !_code) return;
    if (_failure.hidden) _hintBeforeFailure = self.accessibilityHint;
    _offersForegroundCopy = foreground;
    _copyPending = pending;
    _failureUntil = CACurrentMediaTime() + 8;
    _link.paused = NO;
    _failure.numberOfLines = foreground ? 2 : 1;
    _failure.text = pending ? message : foreground ? [message stringByAppendingString:self.onOpenSource ? @"\n前台复制　·　打开来源" : @"\n点号码前台复制"] :
        [message stringByAppendingString:self.onOpenSource ? @" · 打开来源应用" : @" · 点按重试"];
    self.accessibilityHint = pending ? message : foreground ? [message stringByAppendingString:@"，轻点号码打开灵动岛，在前台复制。"] :
        [message stringByAppendingString:self.onOpenSource
        ? @"，轻点号码重试，也可打开来源应用" : @"，轻点号码重试，或向上轻扫收回"];
    self.accessibilityCustomActions = nil;
    if (self.onOpenSource && !pending) {
        __weak IKCodeBeadsView *weak = self;
        self.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:@"打开来源应用"
            actionHandler:^BOOL(UIAccessibilityCustomAction *action) { return [weak openFailureSource]; }]];
    }
    [self renderAt:CACurrentMediaTime()];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, self.accessibilityHint);
}
- (void)beginReturnAt:(CFTimeInterval)now {
    [self saveDeparture];
    _lastReturningPearl = 0;
    for (NSUInteger i = 0; i < _pearls.count; i++)
        if (_pearls[i].departureAlpha > 0) _lastReturningPearl = i;
    _phase = IKBeadReturning;
    _phaseStart = now;
    self.isAccessibilityElement = NO;
}
- (void)retract {
    if (self.hidden && self.canBegin) { [self finish]; return; }
    if (_phase != IKBeadReturning && _code) [self beginReturnAt:CACurrentMediaTime()];
}

- (void)finish {
    void (^end)(void) = self.onEnd;
    [self clear];
    if (end) end();
}
- (void)clear {
    [_idleWake invalidate];
    _idleWake = nil;
    [_link invalidate];
    _link = nil;
    _code = nil;
    self.accessibilityValue = nil;
    self.onTap = nil;
    self.onOpenSource = nil;
    self.accessibilityCustomActions = nil;
    self.onEnd = nil;
    self.canBegin = nil;
    for (IKCodePearl *pearl in _pearls) { pearl.letter.text = nil; [pearl removeFromSuperview]; }
    _pearls = nil;
    [_panel removeFromSuperview];
    _panel = nil;
    _corner = nil;
    _orbitTrail.path = nil;
    [self removeFromSuperview];
}
- (void)willMoveToSuperview:(UIView *)parent {
    if (!parent) { [_link invalidate]; _link = nil; [_idleWake invalidate]; _idleWake = nil; }
    [super willMoveToSuperview:parent];
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (_phase == IKBeadReturning || self.hidden || self.alpha < 0.01 || !_code) return NO;
    if (!CGRectContainsPoint(self.bounds, point)) return NO;
    if ((_corner || self.placement == IKCodePlacementTopCorner) && CGRectContainsPoint(self.occupiedIsland, point)) return NO;
    if (_phase == IKBeadCopied) return CGRectContainsPoint(_receipt.frame, point);
    if (!_failure.hidden && CGRectContainsPoint(_failure.frame, point)) return YES;
    if (_corner) {
        if (_corner.alpha <= 0.25) return NO;
        CGPoint local = [_corner convertPoint:point fromView:self];
        if ([_corner pointInside:local withEvent:event]) return YES;
        if (!_settled || _corner.frame.size.height >= 44) return NO;
        CGRect readingTarget = CGRectInset(_corner.frame, 2, -(44-_corner.frame.size.height)/2);
        return CGRectContainsPoint(readingTarget, point);
    }
    if (_panel) return _panel.alpha > 0.25 && CGRectContainsPoint(CGRectInset(_panel.frame, -2, -2), point);
    if (_settled) {
        CGRect row = CGRectUnion(_pearls.firstObject.frame, _pearls.lastObject.frame);
        // Include the reading gap between the two groups and a 44 pt touch height.
        return CGRectContainsPoint(CGRectInset(row, -2, -MAX(0, (44-row.size.height)/2)), point);
    }
    for (IKCodePearl *pearl in _pearls) {
        CGFloat radius = MIN(22, pearl.frame.size.width / 2 + 3);
        if (pearl.alpha > 0.25 && hypot(point.x - pearl.center.x, point.y - pearl.center.y) <= radius) return YES;
    }
    return NO;
}

- (void)placeCharacterAtAge:(double)t from:(CGFloat)start dock:(CGFloat)dock row:(CGFloat)row
                      scale:(CGFloat)fit besideIsland:(BOOL)beside {
    [_corner renderAtAge:t reduced:_reduced];
    CGFloat p = _corner.travel, width = _corner.bounds.size.width*fit;
    CGFloat end = dock-IKCornerWidth*fit/2;
    CGFloat x = IKBeadMix(start, end, p) - (width-IKCornerWidth*fit)/2;
    CGFloat alpha = IKBeadEase(t/(_reduced ? 0.18 : 0.10));
    CGFloat hop = sin(2*M_PI*p), arc = sin(M_PI*p);
    CGFloat lift = _style == IKCodeDisplayStyleEnvelope ? 8*hop*hop :
                   (_style == IKCodeDisplayStyleGhost || _style == IKCodeDisplayStyleBubble ||
                    _style == IKCodeDisplayStylePennants) ? 7*arc-2*hop : 2*arc;
    CGRect island = self.occupiedIsland;
    if (_style == IKCodeDisplayStyleRabbit && !_reduced) {
        CGFloat mid = CGRectIsEmpty(island) ? CGRectGetMidX(self.bounds) : CGRectGetMidX(island);
        CGFloat half = CGRectIsEmpty(island) ? 40 : island.size.width/2;
        CGFloat leftLip = MAX(12, mid-half), rightLip = MIN(dock-8, mid+half);
        if (p < 0.47) {
            CGFloat peek = sin(M_PI*p/0.47);
            x = leftLip+(6-24*peek)*fit;
            alpha *= IKBeadEase(peek/0.65);
        } else {
            CGFloat appear = IKBeadEase((p-0.52)/0.48);
            x = IKBeadMix(rightLip, end, appear) - (width-IKCornerWidth*fit)/2;
            alpha *= IKBeadEase(appear/0.24);
        }
    }
    CGFloat y = row-(lift+1.2*_corner.expression)*fit;
    if (beside && !CGRectIsEmpty(island) && _style != IKCodeDisplayStyleRabbit) {
        // Bend below the hardware for the crossing. Once both edges clear it,
        // the character climbs back into the status-bar row.
        CGFloat clearance = MAX(CGRectGetMinX(island)-(x+width/2), x-width/2-CGRectGetMaxX(island));
        CGFloat dockGap = MAX(2, dock-_corner.expandedWidth*fit-CGRectGetMaxX(island));
        CGFloat detour = 1-IKBeadEase(clearance/MIN(18, dockGap));
        y = IKBeadMix(y, MAX(y, CGRectGetMaxY(island)+3+IKCornerHeight*fit/2), detour);
    }
    CGFloat press = _style == IKCodeDisplayStyleEnvelope ? 0.075*arc*cos(4*M_PI*p) : 0;
    _corner.transform = CGAffineTransformMakeScale(fit*(1+press), fit*(1-press));
    _corner.center = CGPointMake(x, y);
    _corner.alpha = alpha;
    if (_ribbonTail) {
        _ribbonTail.opacity = _reduced ? 0 : alpha*(1-_corner.open);
        if (_ribbonTail.opacity <= 0) { _ribbonTail.path = nil; return; }
        CGPoint knot = [_corner convertPoint:CGPointMake(_corner.bounds.size.width-IKCornerWidth/2,
                                                         15+5*(1-_corner.open)) toView:self];
        CGFloat tail = IKBeadMix(start, knot.x, _corner.open);
        NSInteger steps = MAX(2, MIN(96, (NSInteger)ceil(fabs(knot.x-tail)/8)));
        CGFloat approach = MIN(52, MAX(28, island.size.width*0.4));
        CGPoint previous = CGPointZero;
        UIBezierPath *path = [UIBezierPath bezierPath];
        for (NSInteger step = 0; step <= steps; step++) {
            CGFloat u = (CGFloat)step/steps, px = IKBeadMix(tail, knot.x, u);
            CGFloat py = IKBeadMix(row-6, knot.y, u) - 5*arc*sin(2*M_PI*u);
            if (beside) {
                CGFloat gap = MAX(CGRectGetMinX(island)-px, px-CGRectGetMaxX(island));
                CGFloat ramp = px > CGRectGetMaxX(island) ? MIN(approach, MAX(1, knot.x-CGRectGetMaxX(island)-5)) : approach;
                py = IKBeadMix(py, MAX(py, CGRectGetMaxY(island)+5), 1-IKBeadEase((gap-5)/ramp));
            }
            CGPoint point = step == steps ? knot : CGPointMake(px, py);
            if (step) [path addQuadCurveToPoint:CGPointMake((previous.x+point.x)/2, (previous.y+point.y)/2) controlPoint:previous];
            else [path moveToPoint:point];
            previous = point;
        }
        [path addLineToPoint:knot];
        _ribbonTail.path = path.CGPath;
    }
}

- (void)maskRabbitBehindIsland {
    CGRect island = self.occupiedIsland;
    if (CGRectIsEmpty(island) || !CGRectIntersectsRect(island, _corner.frame)) {
        _corner.layer.mask = nil;
        return;
    }
    // Clip only the small moving character. Convert the physical silhouette
    // after positioning it so the edge stays fixed even during a copy/return.
    CGRect local = [_corner convertRect:island fromView:self];
    CGFloat r = MIN(island.size.width, island.size.height)/2;
    CGSize radii = CGSizeMake(r*local.size.width/island.size.width, r*local.size.height/island.size.height);
    UIBezierPath *visible = [UIBezierPath bezierPathWithRect:_corner.bounds];
    [visible appendPath:[UIBezierPath bezierPathWithRoundedRect:local byRoundingCorners:UIRectCornerAllCorners cornerRadii:radii]];
    CAShapeLayer *mask = (CAShapeLayer *)_corner.layer.mask ?: [CAShapeLayer layer];
    mask.fillRule = kCAFillRuleEvenOdd;
    mask.frame = _corner.bounds;
    mask.path = visible.CGPath;
    _corner.layer.mask = mask;
}

- (void)renderAt:(CFTimeInterval)now {
    if (!_code) return;
    if (self.canBegin) {
        // Let the music shell clear the lyric rows before the first drop.
        // An interrupted shell animation must not strand a pending string.
        if (now <= _began || (!self.canBegin() && now < _began + 0.75)) return;
        self.canBegin = nil;
        self.hidden = NO;
        _began = now;
    }
    NSUInteger n = _code.length;
    CGFloat d = _panel ? _panel.bounds.size.height : _pearls.firstObject.bounds.size.width, cx = CGRectGetMidX(self.bounds);
    CGFloat gap = 4, group = n == 6 || n == 8 ? 7 : 0, span = n*d + (n-1)*gap + group;
    if (_panel) span = _panel.bounds.size.width;
    if (_corner) span = _corner.expandedWidth;
    CGFloat fit = MIN(1, MAX(0.1, (self.bounds.size.width - 12)/span));
    CGFloat top = self.islandBottom, row = top + 20 + d/2;
    CGFloat outlet = self.islandCenterX > 0 ? self.islandCenterX : cx;
    CGFloat left = _cornerInsets.left+10, right = self.bounds.size.width-_cornerInsets.right-10;
    BOOL cornerDock = self.placement == IKCodePlacementTopCorner || (_corner && self.placement == IKCodePlacementAutomatic);
    BOOL beside = NO;
    CGFloat dock = right;
    if (cornerDock || _corner) {
        fit = MIN(1, MAX(0.1, (right-left)/span));
        CGRect island = self.occupiedIsland;
        CGFloat sideFit = MIN(fit, (right-CGRectGetMaxX(island)-6)/span);
        // At smaller scales, eight mixed characters would be harder to read.
        beside = cornerDock && !CGRectIsEmpty(island) && sideFit >= 0.67 &&
                 CGRectGetMinX(island)-left >= IKCornerWidth*sideFit;
        if (beside) {
            fit = sideFit;
            row = MAX(d*fit/2+4, CGRectGetMidY(island));
            top = row-d*fit/2;
        } else {
            top = MAX(_cornerInsets.top, MAX(top, CGRectGetMaxY(island)));
            row = top+10+d*fit/2;
        }
        if (cornerDock) cx = right-span*fit/2;
        else {
            cx = MIN(right-span*fit/2, MAX(left+span*fit/2, outlet));
            dock = cx+span*fit/2;
        }
        outlet = _corner ? dock-IKCornerWidth*fit/2 : cx;
    }
    double t = MAX(0, now - _began);
    double settled = _panel ? _panel.settleDuration : IKBeadCharge + (n-1)*IKBeadSpacingTime + IKBeadFlight;
    if (_orbitTrail) settled = IKOrbitFlight + (n-1)*IKOrbitStep;
    if (_reduced) settled = 0.18;
    _settled = t >= settled;
    if (_phase == IKBeadFalling && self.demonstratesCopy && t >= settled + (_stay > 0 ? _stay - 0.3 : 4)) {
        [self showCopyReceipt:@"动效预览"];
        _phaseStart = _began + settled + (_stay > 0 ? _stay - 0.3 : 4);
    }
    double deadline = MAX(_began + settled + _stay, _failureUntil);
    if (_phase == IKBeadFalling && _stay > 0 && now >= deadline)
        [self beginReturnAt:deadline];
    if (_phase == IKBeadCopied && now >= _phaseStart + IKBeadMerge + IKBeadReceipt)
        [self beginReturnAt:_phaseStart + IKBeadMerge + IKBeadReceipt];
    double phaseTime = MAX(0, now - _phaseStart);
    double returnFlight = _reduced ? 0.16 : IKBeadReturn + _lastReturningPearl*IKBeadReverseStep;
    if (_phase == IKBeadReturning && phaseTime >= returnFlight + (_reduced || _style != IKCodeDisplayStyleBeads ? 0 : 0.2)) {
        [self finish];
        return;
    }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (_corner && _phase == IKBeadFalling) {
        [self placeCharacterAtAge:t from:cornerDock ? left-12*fit : cx dock:dock row:row scale:fit besideIsland:beside];
    }
    _neck.opacity = _phase == IKBeadFalling ? 1 : _neckOpacity*(1-IKBeadEase(phaseTime/0.14));
    _neck.hidden = _panel || _orbitTrail || _reduced || (_phase == IKBeadFalling ? t >= settled : _neck.opacity <= 0);
    if (!_neck.hidden && _phase == IKBeadFalling) {
        CGFloat depth = 16 * IKBeadEase(t / IKBeadCharge) * IKUnit((settled - t) / 0.22);
        if (t > IKBeadCharge) depth *= 0.95 + 0.05*cos(2*M_PI*(t-IKBeadCharge)/IKBeadSpacingTime);
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(outlet-14, top)];
        [path addCurveToPoint:CGPointMake(outlet, top+depth) controlPoint1:CGPointMake(outlet-5, top)
                 controlPoint2:CGPointMake(outlet-7, top+depth)];
        [path addCurveToPoint:CGPointMake(outlet+14, top) controlPoint1:CGPointMake(outlet+7, top+depth)
                 controlPoint2:CGPointMake(outlet+5, top)];
        [path closePath];
        _neck.path = path.CGPath;
    }
    double remaining = _stay > 0 ? IKUnit(1 - MAX(0, t - settled) / _stay) : 1;
    CGFloat width = (span - 12) * fit * remaining;
    _countdown.frame = CGRectMake(cx-width/2, row+d*fit/2+7, width, 2);
    _failure.hidden = _phase != IKBeadFalling || (now >= _failureUntil && !_offersForegroundCopy);
    if (_failure.hidden && _phase == IKBeadFalling && _failureUntil > 0) {
        self.accessibilityHint = _hintBeforeFailure;
        self.accessibilityCustomActions = nil;
        _hintBeforeFailure = nil;
        _failureUntil = 0;
    }
    BOOL anchored = _corner || cornerDock;
    CGFloat hintWidth = MIN(anchored ? MAX(1, right-left) : self.bounds.size.width, self.onOpenSource ? 172 : 134);
    _failure.bounds = CGRectMake(0, 0, hintWidth, self.onOpenSource || _offersForegroundCopy ? 44 : 22);
    CGFloat hintX = anchored ? MAX(left+hintWidth/2, MIN(_corner ? _corner.center.x : cx, right-hintWidth/2)) : cx;
    CGFloat hintY = MAX(row+d*fit/2+4, anchored ? CGRectGetMaxY(self.occupiedIsland)+3 : 0);
    if (anchored) hintY = MIN(hintY, MAX(0, self.bounds.size.height-_failure.bounds.size.height));
    _failure.center = CGPointMake(hintX, hintY+_failure.bounds.size.height/2);
    _countdown.alpha = _phase == IKBeadFalling
        ? (_stay > 0 && _failure.hidden ? 0.8 * IKUnit((t - settled)/0.18) : 0)
        : _lineOpacity*(1-IKBeadEase(phaseTime/0.14));
    CGFloat merge = IKBeadEase(phaseTime / IKBeadMerge);
    if (_phase == IKBeadReturning) {
        CGFloat p = IKBeadEase(phaseTime / returnFlight);
        _receipt.alpha = _receiptOpacity*(1-p);
        if (!_reduced && _receiptOpacity > 0) {
            _receipt.bounds = CGRectMake(0, 0, IKBeadMix(_receiptDeparture.size.width, 12, p),
                                                IKBeadMix(_receiptDeparture.size.height, 8, p));
            _receipt.center = CGPointMake(IKBeadMix(CGRectGetMidX(_receiptDeparture), outlet, p),
                                         IKBeadMix(CGRectGetMidY(_receiptDeparture), top, p));
        }
    } else {
        _receipt.alpha = _phase == IKBeadCopied ? IKBeadEase((merge - 0.25)/0.75) : 0;
        _receipt.bounds = CGRectMake(0, 0, _reduced ? 100 : IKBeadMix(d, 100, merge), d);
        CGFloat receiptX = cornerDock ? right-_receipt.bounds.size.width/2 : cx;
        CGFloat receiptY = MAX(row, _receipt.bounds.size.height/2+2);
        _receipt.center = CGPointMake(receiptX, receiptY);
        if (anchored && CGRectIntersectsRect(_receipt.frame, self.occupiedIsland))
            _receipt.center = CGPointMake(receiptX, CGRectGetMaxY(self.occupiedIsland)+3+_receipt.bounds.size.height/2);
    }
    _receipt.layer.cornerRadius = _receipt.bounds.size.height/2;
    CGFloat wave = IKUnit((phaseTime - returnFlight + 0.06)/0.26);
    _ripple.bounds = CGRectMake(0, 0, 8+58*wave, 2+9*wave);
    _ripple.center = CGPointMake(outlet, MAX(4, top));
    _ripple.layer.cornerRadius = _ripple.bounds.size.height/2;
    _ripple.alpha = _phase == IKBeadReturning && _style == IKCodeDisplayStyleBeads && !_reduced ? sin(M_PI*wave)*(1-wave) : 0;
    if (_corner && _phase != IKBeadFalling) {
        BOOL returning = _phase == IKBeadReturning;
        CGFloat p = returning ? IKBeadEase(phaseTime/returnFlight) : merge;
        _ribbonTail.opacity = _ribbonOpacity*(1-p);
        if (!_reduced) {
            _corner.expression = sin(M_PI*p);
            if (returning) {
                [_corner setTravel:_corner.travel open:_cornerDepartureOpen*(1-p)];
                CGFloat scale = _panelTransform.a*(1-0.15*p);
                CGFloat edge = _panelDeparture.x+_cornerDepartureWidth*_panelTransform.a/2;
                _corner.transform = CGAffineTransformMakeScale(scale, _panelTransform.d*(1-0.15*p));
                CGFloat exitX = edge-_corner.bounds.size.width*scale/2;
                if (_style == IKCodeDisplayStyleRabbit && !CGRectIsEmpty(self.occupiedIsland))
                    exitX = IKBeadMix(exitX, CGRectGetMaxX(self.occupiedIsland)-4, p);
                _corner.center = CGPointMake(exitX, _panelDeparture.y-8*p);
            } else {
                _corner.center = CGPointMake(IKBeadMix(_panelDeparture.x, _receipt.center.x, p),
                                             IKBeadMix(_panelDeparture.y, row, p)-4*_corner.expression);
                _corner.transform = CGAffineTransformMakeScale(IKBeadMix(_panelTransform.a, 100/_cornerDepartureWidth, p),
                                                              _panelTransform.d);
            }
        }
        _corner.alpha = _panelOpacity*(1-p);
    } else if (_panel && !_corner) {
        if (_phase == IKBeadFalling) {
            CGFloat reveal = IKBeadEase(t/0.24);
            _panel.center = CGPointMake(_reduced ? cx : IKBeadMix(outlet, cx, reveal),
                                       _reduced ? row : IKBeadMix(top+d/4, row, reveal));
            CGFloat sx = 1, sy = 1;
            if (!_reduced) {
                if (_style == IKCodeDisplayStyleMatrix) sy = IKBeadMix(0.16, 1, reveal);
                else if (_style != IKCodeDisplayStyleNeon) sx = IKBeadMix(0.28, 1, reveal);
            }
            _panel.transform = CGAffineTransformMakeScale(fit*sx, fit*sy);
            _panel.alpha = IKBeadEase(t/0.18);
            [_panel renderAtAge:t reduced:_reduced];
        } else {
            BOOL returning = _phase == IKBeadReturning;
            CGFloat p = returning ? IKBeadEase(phaseTime/returnFlight) : merge;
            CGFloat endX = returning ? outlet : cx, endY = returning ? top : row;
            _panel.center = _reduced ? _panelDeparture : CGPointMake(IKBeadMix(_panelDeparture.x, endX, p),
                                                                    IKBeadMix(_panelDeparture.y, endY, p));
            _panel.transform = _reduced ? _panelTransform :
                CGAffineTransformMakeScale(IKBeadMix(_panelTransform.a, returning ? 0.20 : 100/span, p),
                                           IKBeadMix(_panelTransform.d, returning ? 0.35 : 1, p));
            _panel.alpha = _panelOpacity*(1-p);
        }
    }
    UIBezierPath *trail = _orbitTrail && !_reduced && !_settled && _phase == IKBeadFalling ? [UIBezierPath bezierPath] : nil;
    CGFloat radius = MAX(0, MIN(54*fit, MIN(outlet, CGRectGetWidth(self.bounds)-outlet)-9));
    for (NSUInteger i = 0; i < _pearls.count; i++) {
        IKCodePearl *pearl = _pearls[i];
        CGFloat slot = cx + (-span/2 + d/2 + i*(d+gap) + (i >= n/2 ? group : 0))*fit;
        CGFloat x = slot, y = row, sx = fit, sy = fit, opacity = 1;
        CGFloat glint = IKUnit(1-fabs((t-settled-0.60-i*0.055)/0.12));
        pearl.shine.opacity = (_classic ? 0.08 : 0.54) + (_reduced ? 0 : 0.44 * glint);
        if (_phase == IKBeadFalling) {
            if (_reduced) opacity = IKUnit(t / 0.18);
            else if (_orbitTrail) {
                CGFloat p = IKUnit((t-i*IKOrbitStep)/IKOrbitFlight);
                CGPoint target = CGPointMake(slot, row);
                CGPoint position = IKOrbitPosition(p, outlet, top, radius, target);
                x = position.x; y = position.y;
                sx *= IKBeadMix(0.22, 1, IKBeadEase((p-0.32)/0.68));
                sy = sx;
                opacity = IKUnit(p/0.12);
                if (trail && p > 0 && p < 1) {
                    CGFloat tail = 0.15*MIN(1, (1-p)/0.18);
                    for (int k = 0; k <= 5; k++) {
                        CGPoint point = IKOrbitPosition(MAX(0, p-tail*(1-k/5.0)), outlet, top, radius, target);
                        if (k) [trail addLineToPoint:point]; else [trail moveToPoint:point];
                    }
                }
            } else {
                CGFloat age = t - IKBeadCharge - i*IKBeadSpacingTime;
                CGFloat flight = IKUnit(age / 0.32), bend = sin(M_PI*flight);
                x = outlet + (slot-outlet)*IKBeadEase(flight);
                y = top + (row-top)*IKBeadEase(flight) - 6*bend*bend;
                opacity = IKUnit(age/0.08);
                CGFloat contact = sin(M_PI*IKUnit((age-0.32)/0.10));
                CGFloat squash = contact*contact;
                y += 1.8*fit*squash;
                sx *= 0.62 + 0.38*flight + 0.13*squash;
                sy *= 0.70 + 0.30*flight + 0.42*bend - 0.13*squash;
                if (age > IKBeadFlight)
                    y += 1.6*sin((age-IKBeadFlight)*2.5 + i*0.57)*IKUnit((age-IKBeadFlight)/0.35);
                CGFloat shrink = _stay > 0 ? 1 - 0.07*IKUnit(1 - remaining*_stay/2) : 1;
                sx *= shrink;
                sy *= shrink;
            }
        } else if (_phase == IKBeadCopied) {
            x = IKBeadMix(pearl.departure.x, cx, _reduced ? 0 : merge);
            y = IKBeadMix(pearl.departure.y, row, _reduced ? 0 : merge);
            sx = IKBeadMix(pearl.departureTransform.a, fit*0.70, _reduced ? 0 : merge);
            sy = IKBeadMix(pearl.departureTransform.d, fit*0.86, _reduced ? 0 : merge);
            opacity = pearl.departureAlpha*(1-merge);
        } else {
            CGFloat p = _reduced ? IKUnit(phaseTime/returnFlight) :
                IKUnit((phaseTime-MAX(0, _lastReturningPearl-(NSInteger)i)*IKBeadReverseStep)/IKBeadReturn);
            CGFloat ease = _reduced ? 0 : IKBeadEase(p);
            x = IKBeadMix(pearl.departure.x, outlet, ease);
            y = IKBeadMix(pearl.departure.y, top, ease);
            if (_orbitTrail && !_reduced) y -= 6*fit*sin(M_PI*p);
            sx = IKBeadMix(pearl.departureTransform.a, fit*0.33, ease);
            sy = IKBeadMix(pearl.departureTransform.d, fit*0.55, ease) + (_reduced ? 0 : fit*0.20*sin(M_PI*p));
            opacity = pearl.departureAlpha*(1-IKBeadEase(p));
        }
        pearl.center = CGPointMake(x, y);
        pearl.transform = CGAffineTransformMakeScale(sx, sy);
        pearl.alpha = opacity;
    }
    if (_orbitTrail) {
        if (_phase == IKBeadFalling) _orbitTrail.path = trail.CGPath;
        _orbitTrail.opacity = _reduced ? 0 : _phase == IKBeadFalling ? 0.74 : _trailOpacity*(1-IKBeadEase(phaseTime/0.12));
    }
    if (_style == IKCodeDisplayStyleRabbit) [self maskRabbitBehindIsland];
    _link.preferredFramesPerSecond = _phase == IKBeadFalling && t > settled + 1.4 ? 30 : 60;
    _link.paused = (_reduced || _panel || _orbitTrail) && (_failure.hidden || _offersForegroundCopy) && _stay == 0 &&
        !self.demonstratesCopy && t >= settled && _phase == IKBeadFalling;
    if (_link.paused && _corner && !_reduced) {
        double untilBlink = IKCornerIdleCycle-IKCornerBlink-fmod(t-settled, IKCornerIdleCycle);
        if (untilBlink <= 0) _link.paused = NO;
        else if (!_idleWake) {
            __weak typeof(self) weak = self;
            _idleWake = [NSTimer scheduledTimerWithTimeInterval:untilBlink repeats:NO block:^(NSTimer *timer) {
                IKCodeBeadsView *stage = weak;
                if (!stage) return;
                stage->_idleWake = nil;
                stage->_link.paused = NO;
            }];
        }
    }
    [CATransaction commit];
}
@end

#pragma mark - 横屏时飞过屏幕的消息

static const CGFloat IKFlyHeight = 38, IKFlyIconSide = 28, IKFlyLaneGap = 8, IKFlyTop = 12;
static const CGFloat IKFlyFollowGap = 36;        // 同一行里前后两条之间留的空
static const NSInteger IKFlyLanes = 3;
static const NSUInteger IKFlyQueueLimit = 6;     // 三行都占着时最多排这么多条
// 动画样式用的尺寸
static const CGFloat IKFlyTailLength = 84;       // 彗星光尾伸出横幅右端的长度
static const CGFloat IKFlyRopeLength = 20, IKFlyPlaneWidth = 26, IKFlyPlaneHeight = 20;   // 纸飞机和牵着横幅的线
static const CGFloat IKFlyHopHeight = 6;         // 跳起来的高度：小于行距（8），上下两行不会碰到
static const NSTimeInterval IKFlyHopCycle = 1.4; // 跳一下再滑一段，一个来回的时间

// 往白色靠一点（星屑要比光尾亮）
static UIColor *IKFlyLighten(UIColor *color, CGFloat amount) {
    CGFloat r = 1, g = 1, b = 1, a = 1;
    if (![color getRed:&r green:&g blue:&b alpha:&a]) { CGFloat w = 1; [color getWhite:&w alpha:&a]; r = g = b = w; }
    return [UIColor colorWithRed:r + (1 - r) * amount green:g + (1 - g) * amount blue:b + (1 - b) * amount alpha:1];
}

// 星屑：一颗白色的四角星（发射器按 tint 上色）
static CGImageRef IKFlySparkImage(void) {
    static CGImageRef image;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const size_t side = 24;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, side * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        CGColorSpaceRelease(space);
        if (!ctx) return;
        CGContextSetRGBFillColor(ctx, 1, 1, 1, 1);
        for (int i = 0; i < 8; i++) {
            CGFloat radius = i % 2 ? 3 : 12, angle = i * M_PI_4;
            CGFloat x = side / 2.0 + radius * cos(angle), y = side / 2.0 + radius * sin(angle);
            if (i) CGContextAddLineToPoint(ctx, x, y); else CGContextMoveToPoint(ctx, x, y);
        }
        CGContextClosePath(ctx);
        CGContextFillPath(ctx);
        image = CGBitmapContextCreateImage(ctx);
        CGContextRelease(ctx);
    });
    return image;
}

@interface IKFlyByItem ()
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UILabel *messageLabel;
@property (nonatomic) NSInteger lane;
@property (nonatomic) BOOL pending;
@property (nonatomic) CFTimeInterval portraitDeadline;
@property (nonatomic) CFTimeInterval clearsLaneAt;   // 这一条的尾巴完全进场、同一行可以再跟一条的时刻
@property (nonatomic) CFTimeInterval endsAt;         // 这一条飞出左边屏幕外的时刻（起飞时刻 + 飞行时间）；没起飞时是 0
@property (nonatomic) IKFlyStyle style;
@property (nonatomic) CGFloat lead, trail;           // 装饰伸出横幅前面（左）和后面（右）的长度：纸飞机在前，光尾在后
@property (nonatomic, strong) CAGradientLayer *tailLayer;   // 彗星
@property (nonatomic, strong) CAEmitterLayer *sparkLayer;
@property (nonatomic, strong) CALayer *planeLayer;          // 纸飞机
@property (nonatomic, strong) CAShapeLayer *ropeLayer;
@property (nonatomic, strong) CAShapeLayer *echoArc;
@property (nonatomic, strong) IKGlassSurface *glassSurface;
@end

@implementation IKFlyByItem

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor colorWithWhite:0 alpha:0.78];
        self.layer.cornerRadius = IKFlyHeight / 2;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.5;
        self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.16].CGColor;
        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.clipsToBounds = YES;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_iconView];
        _titleLabel = [UILabel new];
        _titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
        _titleLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_titleLabel];
        _messageLabel = [UILabel new];
        _messageLabel.font = [UIFont systemFontOfSize:15];
        _messageLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_messageLabel];
    }
    return self;
}

// 在排队，或者在舞台上而且还没飞完。飞行时间一过就不算了，不等清理的定时任务：
// 清理总会晚一点（留了 0.2 秒，主线程忙时更晚），这段时间里横幅已经在屏幕外，再给它补图没有意义（审查 #300）
- (BOOL)isLive { return self.pending || (self.superview != nil && CACurrentMediaTime() < self.endsAt); }

- (void)applyGlass:(BOOL)glass tintPercent:(CGFloat)tint {
    if (glass == (self.glassSurface != nil)) {
        self.glassSurface.tintPercent = tint;
        return;
    }
    if (glass) {
        self.glassSurface = [[IKGlassSurface alloc] initWithFrame:self.bounds staticMaterial:YES];
        self.glassSurface.tintPercent = tint;
        self.glassSurface.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self insertSubview:self.glassSurface atIndex:0];
    } else {
        [self.glassSurface removeFromSuperview];
        self.glassSurface = nil;
    }
    self.backgroundColor = glass ? UIColor.clearColor : [UIColor colorWithWhite:0 alpha:0.78];
    self.layer.borderWidth = glass ? 0 : 0.5;
}

- (void)setTint:(UIColor *)tint {
    _tint = tint;
    [self applyTint];
}

- (void)applyTint {
    UIColor *tint = self.tint ?: self.titleLabel.textColor ?: [UIColor whiteColor];
    if (self.echoArc) self.echoArc.strokeColor = IKFlyLighten(tint, 0.45).CGColor;
    if (self.style != IKFlyStyleComet) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.shadowColor = tint.CGColor;
    self.tailLayer.colors = @[(id)[tint colorWithAlphaComponent:0.85].CGColor, (id)[tint colorWithAlphaComponent:0.32].CGColor,
                              (id)[tint colorWithAlphaComponent:0].CGColor];
    self.sparkLayer.emitterCells.firstObject.color = IKFlyLighten(tint, 0.7).CGColor;
    [CATransaction commit];
}

// 牵着横幅的线：从纸飞机的尾巴到横幅左端，中间垂一点。lift 是纸飞机相对横幅的起伏
- (CGPathRef)ropePathWithLift:(CGFloat)lift {
    CGFloat mid = IKFlyHeight / 2, tail = -(IKFlyRopeLength + 7);
    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(tail, mid + lift)];
    [path addQuadCurveToPoint:CGPointMake(1, mid) controlPoint:CGPointMake(tail / 2, mid + lift / 2 + 4)];
    return path.CGPath;
}

// 按样式搭好装饰（大小定了之后调用一次）。装饰是横幅图层的子图层，可以伸到横幅外面
- (void)buildDecorations {
    CGFloat w = self.bounds.size.width, h = IKFlyHeight;
    if (self.style == IKFlyStyleComet) {
        // 光尾：贴着横幅右端的圆头往后收成一个尖，颜色从实到透明；圆头那一块挖掉，看起来是从横幅后面出来的
        CGFloat r = h / 2, tailHeight = h - 6, length = r + IKFlyTailLength;
        CAGradientLayer *tail = [CAGradientLayer layer];
        tail.anchorPoint = CGPointMake(0, 0.5);
        tail.bounds = CGRectMake(0, 0, length, tailHeight);
        tail.position = CGPointMake(w - r, h / 2);
        tail.startPoint = CGPointMake(0, 0.5);
        tail.endPoint = CGPointMake(1, 0.5);
        tail.locations = @[@0, @0.4, @1];
        UIBezierPath *shape = [UIBezierPath bezierPath];
        [shape moveToPoint:CGPointZero];
        [shape addLineToPoint:CGPointMake(r, 0)];
        [shape addQuadCurveToPoint:CGPointMake(length, tailHeight / 2) controlPoint:CGPointMake(r + IKFlyTailLength * 0.45, tailHeight * 0.14)];
        [shape addQuadCurveToPoint:CGPointMake(r, tailHeight) controlPoint:CGPointMake(r + IKFlyTailLength * 0.45, tailHeight * 0.86)];
        [shape addLineToPoint:CGPointMake(0, tailHeight)];
        [shape closePath];
        [shape appendPath:[UIBezierPath bezierPathWithArcCenter:CGPointMake(0, tailHeight / 2) radius:r - 0.5 startAngle:0 endAngle:2 * M_PI clockwise:YES]];
        CAShapeLayer *mask = [CAShapeLayer layer];
        mask.frame = tail.bounds;
        mask.path = shape.CGPath;
        mask.fillRule = kCAFillRuleEvenOdd;
        tail.mask = mask;
        [self.layer addSublayer:tail];
        self.tailLayer = tail;
        // 星屑：从尾巴根上往后撒，慢慢变小变淡。相对横幅往后飘，在屏幕上就是被横幅甩在身后
        CAEmitterLayer *sparks = [CAEmitterLayer layer];
        sparks.emitterShape = kCAEmitterLayerRectangle;
        sparks.emitterPosition = CGPointMake(w + 4, h / 2);
        sparks.emitterSize = CGSizeMake(4, h - 16);
        CAEmitterCell *cell = [CAEmitterCell emitterCell];
        cell.contents = (__bridge id)IKFlySparkImage();
        cell.birthRate = 12;
        cell.lifetime = 0.9;
        cell.lifetimeRange = 0.3;
        cell.velocity = 52;
        cell.velocityRange = 22;
        cell.emissionLongitude = 0;          // 往右（横幅往左飞，右边是身后）
        cell.emissionRange = M_PI / 7;
        cell.scale = 0.44;
        cell.scaleRange = 0.18;
        cell.scaleSpeed = -0.22;
        cell.alphaSpeed = -1.0;
        cell.spin = 1.5;
        cell.spinRange = 3;
        sparks.emitterCells = @[cell];
        [self.layer addSublayer:sparks];
        self.sparkLayer = sparks;
        // 横幅自己发一圈光
        self.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:self.bounds cornerRadius:r].CGPath;
        self.layer.shadowOffset = CGSizeZero;
        self.layer.shadowRadius = 8;
        self.layer.shadowOpacity = 0.6;
        self.trail = IKFlyTailLength + 14;   // 星屑还会再飘出去一点
    } else if (self.style == IKFlyStylePlane) {
        // 纸飞机：机头朝左（飞的方向），上下两片机翼一亮一暗，看得出折痕
        CALayer *plane = [CALayer layer];
        plane.bounds = CGRectMake(0, 0, IKFlyPlaneWidth, IKFlyPlaneHeight);
        plane.position = CGPointMake(-(IKFlyRopeLength + IKFlyPlaneWidth / 2), h / 2);
        CGFloat nose = IKFlyPlaneHeight / 2, notch = IKFlyPlaneWidth - 7;
        for (int half = 0; half < 2; half++) {
            UIBezierPath *wing = [UIBezierPath bezierPath];
            [wing moveToPoint:CGPointMake(0, nose)];
            [wing addLineToPoint:CGPointMake(IKFlyPlaneWidth, half ? IKFlyPlaneHeight : 0)];
            [wing addLineToPoint:CGPointMake(notch, nose)];
            [wing closePath];
            CAShapeLayer *layer = [CAShapeLayer layer];
            layer.frame = plane.bounds;
            layer.path = wing.CGPath;
            layer.fillColor = [UIColor colorWithWhite:1 alpha:half ? 0.66 : 0.96].CGColor;
            [plane addSublayer:layer];
        }
        CAShapeLayer *rope = [CAShapeLayer layer];
        rope.path = [self ropePathWithLift:0];
        rope.fillColor = nil;
        rope.strokeColor = [UIColor colorWithWhite:1 alpha:0.6].CGColor;
        rope.lineWidth = 1;
        rope.lineCap = kCALineCapRound;
        [self.layer addSublayer:rope];
        [self.layer addSublayer:plane];
        self.ropeLayer = rope;
        self.planeLayer = plane;
        self.lead = IKFlyRopeLength + IKFlyPlaneWidth + 6;
    } else if (self.style == IKFlyStyleEcho) {
        // 从圆头向外发出三道声波。把整个波列裁在预留的尾部宽度内。
        self.trail = 40;
        CAReplicatorLayer *waves = [CAReplicatorLayer layer];
        waves.frame = CGRectMake(w, 0, self.trail, h);
        waves.masksToBounds = YES;
        waves.instanceCount = 3;
        waves.instanceDelay = 0.40;
        [self.layer addSublayer:waves];
        CAShapeLayer *arc = [CAShapeLayer layer];
        arc.bounds = CGRectMake(0, 0, 12, 22);
        arc.position = CGPointMake(6, h / 2);
        UIBezierPath *path = [UIBezierPath bezierPath];
        [path moveToPoint:CGPointMake(1, 1)];
        [path addQuadCurveToPoint:CGPointMake(1, 21) controlPoint:CGPointMake(14, 11)];
        arc.path = path.CGPath;
        arc.fillColor = nil;
        arc.lineWidth = 1.5;
        arc.lineCap = kCALineCapRound;
        arc.opacity = 0;
        [waves addSublayer:arc];
        self.echoArc = arc;
    }
    [self applyTint];
}

static CABasicAnimation *IKFlySwing(NSString *keyPath, id from, id to, NSTimeInterval half, CFTimeInterval begin) {
    CABasicAnimation *swing = [CABasicAnimation animationWithKeyPath:keyPath];
    swing.fromValue = from;
    swing.toValue = to;
    swing.duration = half;
    swing.autoreverses = YES;
    swing.repeatCount = HUGE_VALF;
    swing.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    swing.beginTime = begin;
    return swing;
}

// 起飞时调用。now 是起飞的时刻（和飞行、放行计时用的是同一个），from 是横幅中心的起点，speed 是飞的速度
- (void)startStyleAnimationsAt:(CFTimeInterval)now from:(CGFloat)from speed:(CGFloat)speed stageWidth:(CGFloat)stageWidth {
    if (self.style == IKFlyStylePlain) return;
    CFTimeInterval begin = [self.layer convertTime:now fromLayer:nil];
    // 图标“亮相”：图标刚过右边的渐隐区、看得清的时候弹一下
    CGFloat iconStart = from - self.bounds.size.width / 2 + CGRectGetMidX(self.iconView.frame);
    NSTimeInterval untilSeen = speed > 0 ? MAX(0, (iconStart - stageWidth * 0.8) / speed) : 0;
    CAKeyframeAnimation *pop = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
    pop.values = @[@1, @1.28, @0.92, @1.06, @1];
    pop.keyTimes = @[@0, @0.3, @0.6, @0.8, @1];
    pop.duration = 0.55;
    pop.beginTime = [self.iconView.layer convertTime:now fromLayer:nil] + untilSeen;
    IKAddTransition(self.iconView.layer, pop, @"ik.pop");
    if (self.style == IKFlyStyleEcho) {
        CABasicAnimation *travel = [CABasicAnimation animationWithKeyPath:@"position.x"];
        travel.fromValue = @3;
        travel.toValue = @34;
        CABasicAnimation *expand = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        expand.fromValue = @0.38;
        expand.toValue = @1.45;
        CAKeyframeAnimation *fade = [CAKeyframeAnimation animationWithKeyPath:@"opacity"];
        fade.values = @[@0, @0.9, @0];
        fade.keyTimes = @[@0, @0.16, @1];
        for (CAAnimation *part in @[travel, expand, fade]) part.duration = 1.2;
        CAAnimationGroup *pulse = [CAAnimationGroup animation];
        pulse.animations = @[travel, expand, fade];
        pulse.duration = travel.duration;
        pulse.repeatCount = HUGE_VALF;
        pulse.beginTime = [self.echoArc convertTime:now fromLayer:nil];
        [self.echoArc addAnimation:pulse forKey:@"ik.echo"];
    } else if (self.style == IKFlyStyleComet) {
        // 光尾像火苗一样一伸一缩
        [self.tailLayer addAnimation:IKFlySwing(@"transform.scale.x", @0.8, @1.05, 0.42, 0) forKey:@"ik.flutter"];
        [self.tailLayer addAnimation:IKFlySwing(@"opacity", @0.7, @1, 0.42, 0) forKey:@"ik.glow"];
    } else if (self.style == IKFlyStylePlane) {
        // 横幅轻轻起伏；纸飞机起伏得快一点、大一点，机头跟着一抬一低，线跟着它动
        [self.layer addAnimation:IKFlySwing(@"transform.translation.y", @(-2), @2, 0.9, begin) forKey:@"ik.bob"];
        CFTimeInterval planeBegin = [self.planeLayer convertTime:now fromLayer:nil];
        [self.planeLayer addAnimation:IKFlySwing(@"transform.translation.y", @(-3.5), @3.5, 0.6, planeBegin) forKey:@"ik.bob"];
        [self.planeLayer addAnimation:IKFlySwing(@"transform.rotation.z", @0.13, @(-0.13), 0.6, planeBegin - 0.3) forKey:@"ik.tilt"];
        [self.ropeLayer addAnimation:IKFlySwing(@"path", (__bridge id)[self ropePathWithLift:-3.5], (__bridge id)[self ropePathWithLift:3.5], 0.6, planeBegin) forKey:@"ik.rope"];
    } else if (self.style == IKFlyStyleBounce) {
        // 跳一下（起跳拉长、落地压扁、回弹），然后滑一段。节拍对着同一个时钟：同时在场的几条一起跳，上下两行不会一上一下碰到
        CFTimeInterval beat = floor(now / IKFlyHopCycle) * IKFlyHopCycle;
        CFTimeInterval hopBegin = [self.layer convertTime:beat fromLayer:nil];
        NSArray *times = @[@0, @0.16, @0.32, @0.40, @0.50, @1];
        NSDictionary<NSString *, NSArray *> *tracks = @{
            @"transform.translation.y": @[@0, @(-IKFlyHopHeight), @0, @0, @0, @0],
            @"transform.scale.x": @[@1, @0.97, @1.05, @0.985, @1, @1],
            @"transform.scale.y": @[@1, @1.03, @0.88, @1.03, @1, @1],
        };
        for (NSString *keyPath in tracks) {
            CAKeyframeAnimation *hop = [CAKeyframeAnimation animationWithKeyPath:keyPath];
            hop.values = tracks[keyPath];
            hop.keyTimes = times;
            hop.timingFunctions = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                                    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn],
                                    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                                    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
                                    [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear]];
            hop.duration = IKFlyHopCycle;
            hop.repeatCount = HUGE_VALF;
            hop.beginTime = hopBegin;
            [self.layer addAnimation:hop forKey:[@"ik.hop." stringByAppendingString:keyPath]];
        }
        // 落地时图标晃两下
        CAKeyframeAnimation *wiggle = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
        wiggle.values = @[@0, @0, @(-0.26), @0.2, @(-0.1), @0, @0];
        wiggle.keyTimes = @[@0, @0.32, @0.40, @0.48, @0.56, @0.64, @1];
        wiggle.duration = IKFlyHopCycle;
        wiggle.repeatCount = HUGE_VALF;
        wiggle.beginTime = [self.iconView.layer convertTime:beat fromLayer:nil];
        [self.iconView.layer addAnimation:wiggle forKey:@"ik.wiggle"];
    }
}

- (void)setIcon:(UIImage *)icon round:(BOOL)round {
    self.iconView.image = icon;
    // 发送者头像是圆的，应用图标和图片附件是圆角方形，和岛上的通知一致
    self.iconView.layer.cornerRadius = round ? IKFlyIconSide / 2 : 7;
}

// 图标 | 标题 | 正文 排成一行，整条不超过 maxWidth：标题最多占文字区的 45%，正文放不下时截断。返回整条的大小
- (CGSize)layoutForMaxWidth:(CGFloat)maxWidth {
    CGFloat x = 5, trailing = 14;
    self.iconView.frame = CGRectMake(x, (IKFlyHeight - IKFlyIconSide) / 2, IKFlyIconSide, IKFlyIconSide);
    x += IKFlyIconSide + 8;
    CGFloat room = MAX(0, maxWidth - x - trailing);
    CGFloat titleWidth = self.titleLabel.text.length ? ceil([self.titleLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, IKFlyHeight)].width) : 0;
    CGFloat messageWidth = self.messageLabel.text.length ? ceil([self.messageLabel sizeThatFits:CGSizeMake(CGFLOAT_MAX, IKFlyHeight)].width) : 0;
    titleWidth = MIN(titleWidth, messageWidth > 0 ? room * 0.45 : room);
    self.titleLabel.frame = CGRectMake(x, 0, titleWidth, IKFlyHeight);
    x += titleWidth;
    if (messageWidth > 0) {
        if (titleWidth > 0) x += 8;
        messageWidth = MAX(0, MIN(messageWidth, maxWidth - x - trailing));
        self.messageLabel.frame = CGRectMake(x, 0, messageWidth, IKFlyHeight);
        x += messageWidth;
    } else {
        self.messageLabel.frame = CGRectZero;
    }
    return CGSizeMake(x + trailing, IKFlyHeight);
}

@end

@interface IKFlyByStage ()
@property (nonatomic, strong) CAGradientLayer *edgeMask;
@property (nonatomic, strong) NSMutableArray<IKFlyByItem *> *items;     // 在飞的
@property (nonatomic, strong) NSMutableArray<IKFlyByItem *> *waiting;   // 等头像或空行，同时就绪的按到达顺序起飞
@property (nonatomic) CGFloat speed;             // 在飞的和排队的共用的速度（pt/秒）
@property (nonatomic) CFTimeInterval scheduledPumpTime;   // 单调时钟，0 表示没有待执行的唤醒
@property (nonatomic) NSUInteger pumpGeneration;   // 清空或把唤醒提前时，使旧任务作废
@property (nonatomic) NSUInteger stalePumpsIgnored; // 作废的定时任务到期后直接退出的次数
@property (nonatomic) NSUInteger droppedCount;
@property (nonatomic) NSUInteger previousRandomIndex;
@end

@implementation IKFlyByStage

- (instancetype)initWithFrame:(CGRect)frame {
    self = [super initWithFrame:frame];
    if (self) {
        self.userInteractionEnabled = NO;
        self.backgroundColor = [UIColor clearColor];
        _items = [NSMutableArray array];
        _waiting = [NSMutableArray array];
        _previousRandomIndex = NSNotFound;
        _glassTintPercent = 55;
        // 两侧各 14% 的宽度里从透明渐变到不透明：消息进场时渐渐显出来，快出场时渐渐透明
        _edgeMask = [CAGradientLayer layer];
        _edgeMask.startPoint = CGPointMake(0, 0.5);
        _edgeMask.endPoint = CGPointMake(1, 0.5);
        UIColor *clear = [UIColor colorWithWhite:0 alpha:0], *solid = [UIColor blackColor];
        _edgeMask.colors = @[(id)clear.CGColor, (id)solid.CGColor, (id)solid.CGColor, (id)clear.CGColor];
        _edgeMask.locations = @[@0, @0.14, @0.86, @1];
        self.layer.mask = _edgeMask;
    }
    return self;
}

// 认不出的值按简洁处理：不带任何装饰和小动作
- (void)setStyle:(IKFlyStyle)style {
    _style = style >= IKFlyStylePlain && style <= IKFlyStyleEcho ? style : IKFlyStylePlain;
}

- (void)setLiquidGlass:(BOOL)glass {
    if (_liquidGlass == glass) return;
    _liquidGlass = glass;
    for (IKFlyByItem *item in self.items) [item applyGlass:glass tintPercent:self.glassTintPercent];
}

- (void)setGlassTintPercent:(CGFloat)tint {
    if (_glassTintPercent == tint) return;
    _glassTintPercent = tint;
    for (IKFlyByItem *item in self.items) item.glassSurface.tintPercent = tint;
}

- (IKFlyStyle)nextItemStyle {
    if (UIAccessibilityIsReduceMotionEnabled()) return IKFlyStylePlain;
    if (self.style != IKFlyStyleRandom) return self.style;
    static const IKFlyStyle choices[] = { IKFlyStyleComet, IKFlyStylePlane, IKFlyStyleBounce, IKFlyStyleEcho };
    const uint32_t count = sizeof(choices) / sizeof(choices[0]);
    NSUInteger previous = self.previousRandomIndex;
    NSUInteger index = arc4random_uniform(previous == NSNotFound ? count : count - 1);
    if (index >= previous) index++;
    self.previousRandomIndex = index;
    return choices[index];
}

- (void)layoutInContainer:(UIView *)container orientation:(UIInterfaceOrientation)orientation {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    IKLayoutOverlay(self, container, orientation);
    self.edgeMask.frame = self.bounds;
    [CATransaction commit];
}

// 每一行什么时候空出来：这一行最后放出去的那条，尾巴完全进场并留出间隔
- (CFTimeInterval)freeTimeOfLane:(NSInteger)lane {
    CFTimeInterval freeAt = 0;
    for (IKFlyByItem *item in self.items) if (item.lane == lane) freeAt = MAX(freeAt, item.clearsLaneAt);
    return freeAt;
}

- (void)setTopInset:(CGFloat)inset {
    if (_topInset == inset) return;
    CGFloat shift = inset - _topInset;
    _topInset = inset;
    for (IKFlyByItem *item in self.items) item.center = CGPointMake(item.center.x, item.center.y + shift);
}

// 现在空着的一行；都占着返回 -1
- (NSInteger)freeLaneAt:(CFTimeInterval)now {
    for (NSInteger lane = 0; lane < IKFlyLanes; lane++) if ([self freeTimeOfLane:lane] <= now) return lane;
    return -1;
}

// 把一条放进某一行开始飞。速度是共用的，飞过的时间按这一条自己的宽度算：
// 0.7.11 每条都用同样的时间，宽的横幅就飞得快，会在同一行里追上前面窄的（审查 #284）
- (void)launch:(IKFlyByItem *)item lane:(NSInteger)lane at:(CFTimeInterval)now {
    CGFloat W = self.bounds.size.width, w = item.bounds.size.width;
    // 装饰（前面的纸飞机、后面的光尾）也要完全在屏幕外开始、完全飞出去才算结束
    CGFloat from = W + w / 2 + item.lead, to = -w / 2 - item.trail;
    NSTimeInterval duration = (from - to) / self.speed;
    item.pending = NO;
    item.lane = lane;
    // 同一行的下一条要等这一条连同装饰都进了场、再留出间隔
    item.clearsLaneAt = now + (item.lead + w + item.trail + IKFlyFollowGap) / self.speed;
    item.endsAt = now + duration;
    // 模型值放在终点（屏幕外），动画从起点飞过来：动画万一被系统移除，这一条也不会停在屏幕中间
    item.center = CGPointMake(to, self.topInset + IKFlyTop + lane * (IKFlyHeight + IKFlyLaneGap) + IKFlyHeight / 2);
    [item applyGlass:self.liquidGlass tintPercent:self.glassTintPercent];
    [self addSubview:item];
    [self.items addObject:item];
    CABasicAnimation *fly = [CABasicAnimation animationWithKeyPath:@"position.x"];
    fly.fromValue = @(from);
    fly.toValue = @(to);
    fly.duration = duration;
    fly.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
    // 动画的起点钉在 now 上，和上面算“这一行什么时候放行”用的是同一个时刻。
    // 不钉的话动画从提交那一刻才开始：now 取得早、之后主线程又被别的事（比如写日志）拖住时，
    // 横幅实际比放行时间算的晚进场，同一行的下一条可能贴上它的尾巴（审查 #292）
    fly.beginTime = [item.layer convertTime:now fromLayer:nil];
    [item.layer addAnimation:fly forKey:@"ik.fly"];
    [item startStyleAnimationsAt:now from:from speed:self.speed stageWidth:W];
    __weak typeof(self) weak = self;
    __weak IKFlyByItem *weakItem = item;
    // 清理也按 now 算的那个时刻来：动画在 now + duration 结束，清理排在它之后 0.2 秒。
    // 以前是从这里再等一整个 duration，now 取得早的时候，横幅飞完了还要多留那么久（审查 #300）
    NSTimeInterval untilCleanup = MAX(0, item.endsAt + 0.2 - CACurrentMediaTime());
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(untilCleanup * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        IKFlyByItem *done = weakItem;
        typeof(self) stage = weak;
        // 中途被 removeAllItems 清掉的已经报过结束了
        if (!done || !stage || ![stage.items containsObject:done]) return;
        [done removeFromSuperview];
        [stage.items removeObject:done];
        if (stage.itemEnded) stage.itemEnded(done);
    });
}

// 有空行就让排队的按先后顺序起飞，返回这次起飞的几条；不在这里回调
- (NSArray<IKFlyByItem *> *)launchWaitingAt:(CFTimeInterval)now {
    NSMutableArray<IKFlyByItem *> *launched = nil;
    while (self.waiting.count) {
        NSInteger lane = [self freeLaneAt:now];
        if (lane < 0) break;
        NSUInteger index = [self.waiting indexOfObjectPassingTest:^BOOL(IKFlyByItem *item, NSUInteger i, BOOL *stop) {
            return item.portraitDeadline <= now;
        }];
        if (index == NSNotFound) break;
        IKFlyByItem *next = self.waiting[index];
        [self.waiting removeObjectAtIndex:index];
        [self launch:next lane:lane at:now];
        if (!launched) launched = [NSMutableArray array];
        [launched addObject:next];
    }
    return launched;
}

// 回调（控制器在里面写日志）放到该起飞的都起飞之后，不夹在逐条起飞中间
- (void)reportLaunched:(NSArray<IKFlyByItem *> *)launched {
    if (self.queuedItemLaunched) for (IKFlyByItem *item in launched) self.queuedItemLaunched(item);
}

// 排队的起飞；还有剩下的，等下一行空出来再来
- (void)pumpAt:(CFTimeInterval)now {
    NSArray<IKFlyByItem *> *launched = [self launchWaitingAt:now];
    if (self.waiting.count) [self schedulePump];
    [self reportLaunched:launched];
}

- (void)schedulePump {
    CFTimeInterval soonest = HUGE_VAL;
    for (NSInteger lane = 0; lane < IKFlyLanes; lane++) soonest = MIN(soonest, [self freeTimeOfLane:lane]);
    CFTimeInterval earliestReady = HUGE_VAL;
    for (IKFlyByItem *item in self.waiting) earliestReady = MIN(earliestReady, item.portraitDeadline);
    CFTimeInterval now = CACurrentMediaTime();
    soonest = MAX(MAX(soonest, earliestReady), now + 0.05);
    if (self.scheduledPumpTime && self.scheduledPumpTime <= soonest) return;
    if (self.scheduledPumpTime) self.pumpGeneration++;
    self.scheduledPumpTime = soonest;
    NSUInteger generation = self.pumpGeneration;
    __weak typeof(self) weak = self;
    // 等到最早空出来的那一行的放行时刻（绝对时刻，按现在离它还有多久来排）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((soonest - now) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) stage = weak;
        // 已清空舞台或已有更早的唤醒时，旧回调不能覆盖当前任务。
        if (!stage) return;
        if (stage.pumpGeneration != generation) { stage.stalePumpsIgnored++; return; }
        stage.scheduledPumpTime = 0;
        [stage pumpAt:CACurrentMediaTime()];
    });
}

- (IKFlyByItem *)flyIcon:(UIImage *)icon round:(BOOL)round title:(NSString *)title message:(NSString *)message
              titleColor:(UIColor *)titleColor messageColor:(UIColor *)messageColor duration:(NSTimeInterval)duration {
    return [self flyIcon:icon round:round title:title message:message titleColor:titleColor messageColor:messageColor
                duration:duration awaitingPortrait:NO];
}

- (void)updateIcon:(UIImage *)image round:(BOOL)round forItem:(IKFlyByItem *)item {
    [item setIcon:image round:round];
    if (round && item.pending && item.portraitDeadline > 0) {
        item.portraitDeadline = 0;
        [self pumpAt:CACurrentMediaTime()];
    }
}

- (IKFlyByItem *)flyIcon:(UIImage *)icon round:(BOOL)round title:(NSString *)title message:(NSString *)message
              titleColor:(UIColor *)titleColor messageColor:(UIColor *)messageColor duration:(NSTimeInterval)duration
        awaitingPortrait:(BOOL)awaitingPortrait {
    CGFloat W = self.bounds.size.width;
    if (W <= 0) return nil;
    IKFlyByItem *item = [IKFlyByItem new];
    item.titleLabel.text = title ?: @"";
    item.titleLabel.textColor = titleColor ?: [UIColor whiteColor];
    // 正文只取第一行，换行压成空格
    NSString *line = [[message ?: @"" componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
    item.messageLabel.text = line;
    item.messageLabel.textColor = messageColor ?: [UIColor colorWithWhite:1 alpha:0.8];
    [item setIcon:icon round:round];
    CGFloat widest = MIN(W * 0.62, 460);
    item.bounds = (CGRect){CGPointZero, [item layoutForMaxWidth:widest]};
    item.lane = -1;
    item.style = [self nextItemStyle];
    [item buildDecorations];
    // 舞台上没有别的横幅时才换速度：正在飞的和排队的始终同速
    if (!self.items.count && !self.waiting.count) self.speed = (W + widest) / MAX(2, duration);
    CFTimeInterval now = CACurrentMediaTime();
    // 先让已经在排队的占掉现在空着的行，再决定新来的这条是直接飞还是排队：
    // 否则有空行时新消息还得跟着排，队满时甚至会丢掉本来可以起飞的那条（审查 #289）。
    // 它们的回调留到这个方法最后：新来的这条和它们用的是同一个 now，中间不插别的事（审查 #300）
    NSArray<IKFlyByItem *> *launched = [self launchWaitingAt:now];
    item.portraitDeadline = awaitingPortrait ? now + 0.45 : 0;
    NSInteger lane = awaitingPortrait ? -1 : [self freeLaneAt:now];
    if (lane >= 0) {
        [self launch:item lane:lane at:now];
    } else {
        item.pending = YES;
        [self.waiting addObject:item];
        if (self.waiting.count > IKFlyQueueLimit) {
            IKFlyByItem *oldest = self.waiting.firstObject;
            [self.waiting removeObjectAtIndex:0];
            NSInteger spareLane = [self freeLaneAt:now];
            if (spareLane >= 0) {
                // 等头像的消息已占满队列。用现有图标起飞，保留迟到补图的机会。
                [self launch:oldest lane:spareLane at:now];
                launched = [(launched ?: @[]) arrayByAddingObject:oldest];
            } else {
                oldest.pending = NO;
                self.droppedCount++;
                if (self.itemEnded) self.itemEnded(oldest);
            }
        }
        [self schedulePump];
    }
    [self reportLaunched:launched];
    return item;
}

- (void)removeAllItems {
    NSArray<IKFlyByItem *> *ended = [self.items arrayByAddingObjectsFromArray:self.waiting];
    for (IKFlyByItem *item in self.items) {
        [item.layer removeAllAnimations];
        [item removeFromSuperview];
    }
    [self.items removeAllObjects];
    for (IKFlyByItem *item in self.waiting) item.pending = NO;
    [self.waiting removeAllObjects];
    // 之前排好的“等空行”定时任务是按被清掉的那一批算的：作废，免得新一批的排队被它挡住
    self.pumpGeneration++;
    self.scheduledPumpTime = 0;
    if (self.itemEnded) for (IKFlyByItem *item in ended) self.itemEnded(item);
}

@end
