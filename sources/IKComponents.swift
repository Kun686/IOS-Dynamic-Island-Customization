import SwiftUI

// 设置界面用系统的 Form / List、系统字体和语义颜色，跟随系统的浅色 / 深色。
// 这个文件里是各页共用的部件：操作按钮的样式、岛的预览（深色舞台）、流光描边和呼吸背光、几种设置行

// MARK: - 操作按钮

// 操作按钮的样式：圆角矩形底色 + 清晰的文字，一眼看得出能点。
// 按下：缩到 0.96（偏硬的弹簧）并出现较深的内阴影；松开：用阻尼较小的弹簧回弹，会略微超过 1 再回到 1。
// 主要（强调色实底）/ 次要（系统灰底）/ 破坏性（红）三种外观
@available(iOS 16.0, *)
struct IKPressButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, destructive }
    var kind: Kind = .secondary
    var compact = false   // 紧凑：不撑满整行，用在行尾的小按钮（复制、删除）
    var tick = 0          // 动作每触发一次加一（由 IKActionButton 传进来），用来给轻点补一次按压反馈

    func makeBody(configuration: Configuration) -> some View {
        IKPressButtonBody(configuration: configuration, kind: kind, compact: compact, tick: tick)
    }
}

@available(iOS 16.0, *)
private struct IKPressButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: IKPressButtonStyle.Kind
    let compact: Bool
    let tick: Int

    @EnvironmentObject private var store: Store
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false
    @State private var pressedAt = Date.distantPast
    @State private var longReleaseAt = Date.distantPast

    // 压下：偏硬、基本不回弹。松开：阻尼比 0.42，从 0.96 回到 1 时会冲过头约 1%
    private static let pressSpring = Animation.spring(response: 0.16, dampingFraction: 0.86)
    private static let releaseSpring = Animation.spring(response: 0.34, dampingFraction: 0.42)

    private var fill: Color {
        switch kind {
        case .primary: return Color(hex: store.s.accent)
        case .secondary: return Color(UIColor.secondarySystemFill)
        case .destructive: return Color.red.opacity(scheme == .dark ? 0.24 : 0.14)
        }
    }

    private var text: Color {
        switch kind {
        case .primary: return Color(hex: store.s.accent).ikOnColor
        case .secondary: return .primary
        case .destructive: return .red
        }
    }

    var body: some View {
        let pressed = configuration.isPressed || pulse
        let shape = RoundedRectangle(cornerRadius: compact ? 9 : 12, style: .continuous)
        configuration.label
            .font(compact ? .subheadline.weight(.semibold) : .body.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundColor(text)
            .padding(.horizontal, compact ? 12 : 14)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 34 : 46)
            .background {
                shape.fill(fill)
                // 内阴影单独一层，按下时淡入：上边缘压暗，看起来是陷下去的
                shape.fill(fill.shadow(.inner(color: .black.opacity(scheme == .dark ? 0.75 : 0.42), radius: 5, x: 0, y: 3)))
                    .opacity(pressed ? 1 : 0)
            }
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
            .animation(pressed ? Self.pressSpring : Self.releaseSpring, value: pressed)
            .padding(.vertical, compact ? 5 : 0)
            .contentShape(Rectangle())
            .onChange(of: configuration.isPressed) { down in
                if down { pressedAt = Date() }
                else if Date().timeIntervalSince(pressedAt) > 0.12 { longReleaseAt = Date() }
            }
            .onChange(of: tick) { _ in
                // 列表里的触摸有延迟，轻点时 isPressed 往往一闪而过，看不出按压。
                // 这种情况补一次完整的“压下 → 回弹”；已经按住、看到过压下的（刚刚才松手）不再补
                DispatchQueue.main.async {
                    guard Date().timeIntervalSince(longReleaseAt) > 0.3 else { return }
                    pulse = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.11) { pulse = false }
                }
            }
    }
}

// 用上面样式的操作按钮：“全部启用”“回到正中”“从相册选择”这类
@available(iOS 16.0, *)
struct IKActionButton: View {
    var title: String
    var systemImage: String?
    var kind: IKPressButtonStyle.Kind
    var compact: Bool
    var action: () -> Void

    @State private var tick = 0

    init(_ title: String, systemImage: String? = nil, kind: IKPressButtonStyle.Kind = .secondary,
         compact: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.kind = kind
        self.compact = compact
        self.action = action
    }

    var body: some View {
        Button {
            tick += 1
            action()
        } label: {
            HStack(spacing: 6) {
                if let systemImage = systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .buttonStyle(IKPressButtonStyle(kind: kind, compact: compact, tick: tick))
    }
}

// 一行里并排几个可点的小块（流光预设的色块）用的样式：按下时缩一点
@available(iOS 16.0, *)
struct IKSwatchButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

// MARK: - 设置行

// 首页列表里的图标：和系统设置一样，彩色圆角方块里一个白色的 SF Symbol
@available(iOS 16.0, *)
struct IKSettingsIcon: View {
    var systemName: String
    var color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 29, height: 29)
            .background(color, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .accessibilityHidden(true)
    }
}

// 应用图标（或自定义的通知图标）。没有图时用系统灰底占位
@available(iOS 16.0, *)
struct IKAppIcon: View {
    var image: UIImage?
    var size: CGFloat
    var round = false   // 会话头像显示成圆的

    var body: some View {
        Group {
            if let image = image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(UIColor.tertiarySystemFill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: round ? size / 2 : size * 0.225, style: .continuous))
        .accessibilityHidden(true)
    }
}

// 带标题和当前数值的滑块
@available(iOS 16.0, *)
struct SliderRow: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var format = "%.0f"
    var unit = ""

    var body: some View {
        let shown = String(format: format, value) + unit
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) { Text(shown).monospacedDigit() }
            Slider(value: $value, in: range, step: step) { Text(title) }
                .accessibilityValue(shown)
        }
        .padding(.vertical, 2)
    }
}

// 颜色来源：强调色 / 跟随封面 / 自定义（自定义时多出一行取色器）。allowsDefault 时多一个“默认”（白色）
@available(iOS 16.0, *)
struct ColorModeRow: View {
    var title: String
    @Binding var mode: Int
    @Binding var hex: String
    var allowsDefault = false

    var body: some View {
        Picker(title, selection: $mode) {
            if allowsDefault { Text("默认（白色）").tag(3) }
            Text("强调色").tag(0)
            Text("跟随封面").tag(1)
            Text("自定义").tag(2)
        }
        .pickerStyle(.menu)
        if mode == 2 {
            ColorPicker("自定义\(title)", selection: Binding(
                get: { Color(hex: hex) },
                set: { hex = $0.hexString }), supportsOpacity: false)
        }
    }
}

// MARK: - 流光描边与呼吸背光

// 流光描边：渐变沿边缘旋转，seconds 秒转一圈
@available(iOS 16.0, *)
struct IKGlowBorder<S: InsettableShape>: View {
    var colors: [Color]
    var seconds: Double
    var shape: S
    var lineWidth: CGFloat = 2

    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let turn = (t / max(seconds, 0.5)).truncatingRemainder(dividingBy: 1)
            // 首尾接上同一个颜色，转起来没有接缝
            shape.strokeBorder(
                AngularGradient(colors: colors + colors.prefix(1), center: .center, angle: .degrees(turn * 360)),
                lineWidth: lineWidth)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// 与悬浮窗使用相同的发光位置、半径和呼吸周期。
@available(iOS 16.0, *)
struct IKGlowBacklight<S: InsettableShape>: View {
    var colors: [Color]
    var radius: CGFloat
    var glass: Bool
    var shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let pad = ceil(3 * radius)
            let shell = CGRect(origin: CGPoint(x: pad, y: pad), size: geo.size)
            TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { time in
                let phase = reduceMotion ? 0.5 : 0.5 - 0.5 * cos(time.date.timeIntervalSinceReferenceDate * 2 * .pi / 5.2)
                Canvas { context, size in
                    if glass {
                        var outside = Path(CGRect(origin: .zero, size: size))
                        outside.addPath(shape.path(in: shell))
                        context.clip(to: outside, style: FillStyle(eoFill: true))
                    }
                    let inset = max(6, 24 - radius * 0.375)
                    let span = max(0, shell.width - 2 * inset)
                    let width = span / 3 * 1.3
                    let height = max(4, min(shell.height * 0.4, 22))
                    for i in 0..<3 {
                        let x = min(span - width, max(0, span / 3 * CGFloat(i) - (width - span / 3) / 2))
                        let rect = CGRect(x: pad + inset + x, y: shell.maxY - height - 4, width: width, height: height)
                        var light = context
                        light.opacity = 0.35 + 0.65 * phase
                        light.addFilter(.shadow(color: colors[i * colors.count / 3], radius: radius * (0.5 + 0.5 * phase),
                                                y: radius * 0.4, options: .shadowOnly))
                        light.fill(Path(roundedRect: rect, cornerRadius: height / 2), with: .color(.white))
                    }
                }
            }
            .frame(width: shell.width + 2 * pad, height: shell.height + 2 * pad)
            .position(x: shell.width / 2, y: shell.height / 2)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

@available(iOS 16.0, *)
struct IKGlowModifier<S: InsettableShape>: ViewModifier {
    var s: Settings
    var shape: S

    func body(content: Content) -> some View {
        content
            .background {
                if s.glowBacklight {
                    IKGlowBacklight(colors: s.glowColors, radius: s.backlightRadius, glass: s.liquidGlass, shape: shape)
                }
            }
            .overlay {
                if s.glowBorder && !s.liquidGlass { IKGlowBorder(colors: s.glowColors, seconds: s.glowSeconds, shape: shape) }
            }
    }
}

@available(iOS 16.0, *)
extension View {
    // 给预览里的胶囊加上流光描边和呼吸背光（各自的开关打开时才画）。shape 要和胶囊自己的外形一致
    func ikGlow<S: InsettableShape>(_ s: Settings, shape: S) -> some View {
        modifier(IKGlowModifier(s: s, shape: shape))
    }

    // 岛的预览舞台：占满一整行，深色底
    func ikStageRow() -> some View {
        frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.ikStage)
            .listRowSeparator(.hidden)
    }
}

// 流光预设：一排带渐变色的小色块，选中的有勾和描边
@available(iOS 16.0, *)
struct IKGlowPresetPicker: View {
    @Binding var selection: Int
    var accent: String

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(IKGlowPreset.all) { preset in
                let on = preset.id == selection
                let colors = preset.colors(accent: accent)
                Button {
                    selection = preset.id
                } label: {
                    VStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(AngularGradient(colors: colors + colors.prefix(1), center: .center))
                            .frame(width: 34, height: 34)
                            .overlay {
                                if on {
                                    Image(systemName: "checkmark")
                                        .font(.footnote.weight(.bold))
                                        .foregroundColor(.white)
                                        .shadow(color: .black.opacity(0.7), radius: 1.5)
                                }
                            }
                            .padding(4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(on ? Color.primary : Color.clear, lineWidth: 2))
                        Text(preset.name)
                            .font(.caption2)
                            .foregroundColor(on ? .primary : .secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(IKSwatchButtonStyle())
                .accessibilityLabel(preset.name)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - 岛的预览

// 旋转的唱片占位。真机上岛里显示的是实际专辑封面
@available(iOS 16.0, *)
struct Disc: View {
    var size: CGFloat
    var spinning: Bool
    var seconds: Double
    var accent: Color

    var body: some View {
        TimelineView(.animation(paused: !spinning)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let angle = (t / max(seconds, 1)).truncatingRemainder(dividingBy: 1) * 360
            ZStack {
                Circle().fill(AngularGradient(
                    stops: [
                        .init(color: Color(hex: "3A3A44"), location: 0), .init(color: Color(hex: "3A3A44"), location: 0.25),
                        .init(color: Color(hex: "1C1C22"), location: 0.25), .init(color: Color(hex: "1C1C22"), location: 0.5),
                        .init(color: Color(hex: "3A3A44"), location: 0.5), .init(color: Color(hex: "3A3A44"), location: 0.75),
                        .init(color: Color(hex: "1C1C22"), location: 0.75), .init(color: Color(hex: "1C1C22"), location: 1),
                    ], center: .center))
                Circle().fill(accent).frame(width: size * 0.36, height: size * 0.36)
                    .overlay(Circle().stroke(Color.black, lineWidth: size * 0.06))
            }
            .frame(width: size, height: size)
            .rotationEffect(.degrees(angle))
        }
        .accessibilityHidden(true)
    }
}

enum PreviewMode: Hashable { case idle, music, notif }

// Draw the portrait screen's top portion in page coordinates. The caption is in device points.
struct NotificationLayoutPreview: UIViewRepresentable {
    let musicPlaying: Bool
    let adjustment: CapsuleAdjustment

    final class Host: UIView {
        private let monitor = IKSystemIslandMonitor()
        private lazy var layout: IKController = IKController(layoutMonitor: monitor)
        var adjustment = CapsuleAdjustment()
        var musicPlaying = false
        let stage = UIView()
        let island = IKIslandView()
        let cutout = UIView()
        let caption = UILabel()

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            isUserInteractionEnabled = false
            addSubview(stage)
            stage.addSubview(cutout)
            stage.addSubview(island)
            cutout.backgroundColor = .black
            caption.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            caption.textColor = .secondaryLabel
            caption.textAlignment = .center
            addSubview(caption)
            NotificationCenter.default.addObserver(self, selector: #selector(monitorChanged(_:)),
                name: .IKSystemIslandDidChange, object: monitor)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { monitor.stop() } else { monitor.start(); refresh() }
        }

        @objc private func monitorChanged(_ note: Notification) { if window != nil { refresh() } }

        func refresh() {
            let edges = UIEdgeInsets(top: adjustment.top, left: adjustment.left, bottom: adjustment.bottom, right: adjustment.right)
            let frame = layout.configureNotificationPreview(island, musicPlaying: musicPlaying,
                outsets: edges, translation: CGPoint(x: adjustment.x, y: adjustment.y))
            caption.text = String(format: "%.0f × %.0f pt　左 %.0f　上 %.0f", frame.width, frame.height, frame.minX, frame.minY)
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            let screen = UIScreen.main.bounds.size
            let width = min(screen.width, screen.height)
            let height = max(240, island.frame.maxY + 8)
            let scale = min(bounds.width / max(1, width), max(0, bounds.height - 24) / height)
            stage.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            stage.transform = CGAffineTransform(scaleX: scale, y: scale)
            stage.center = CGPoint(x: bounds.midX, y: height * scale / 2)
            cutout.frame = island.nativeIslandFrame
            cutout.layer.cornerRadius = cutout.bounds.height / 2
            caption.frame = CGRect(x: 0, y: bounds.height - 22, width: bounds.width, height: 20)
        }
    }

    func makeUIView(context: Context) -> Host { Host() }
    func updateUIView(_ view: Host, context: Context) {
        view.adjustment = adjustment
        view.musicPlaying = musicPlaying
        view.refresh()
    }
}

private struct GlassPreviewSurface: UIViewRepresentable {
    var radius: CGFloat
    var tint: Double
    var band: Double
    func makeUIView(context: Context) -> IKGlassSurface { IKGlassSurface() }
    func updateUIView(_ view: IKGlassSurface, context: Context) {
        view.cornerLimit = radius
        view.tintPercent = tint
        view.refractionWidth = band
    }
}

private extension View {
    @ViewBuilder func islandBackground(glass: Bool, tint: Double, band: Double, radius: CGFloat = 36) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if glass { clipShape(shape).background(GlassPreviewSurface(radius: radius, tint: tint, band: band)) }
        else { background(Color.black).clipShape(shape) }
    }
}

// 给材质预览一张有细节的底图，方便对照边缘和中心。
@available(iOS 15.0, *)
struct GlassPreviewPattern: View {
    var lightHalf = false
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: [
                Color(red: 0.11, green: 0.19, blue: 0.30),
                Color(red: 0.24, green: 0.40, blue: 0.44)
            ]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            let light = CGRect(x: size.width / 2, y: 0, width: size.width / 2, height: size.height)
            if lightHalf { context.fill(Path(light), with: .color(.white)) }
            var lines = Path()
            for x in stride(from: -size.height, through: size.width, by: 18) {
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x + size.height, y: size.height))
            }
            context.stroke(lines, with: .color(.white.opacity(0.21)), lineWidth: 2)
            if lightHalf {
                context.clip(to: Path(light))
                context.stroke(lines, with: .color(.black.opacity(0.6)), lineWidth: 2)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct GlassPlaybackPreview: UIViewRepresentable {
    var state: IKState
    var tint: Double
    var band: Double

    final class Host: UIView {
        let island = IKIslandView()
        private var lastTarget = CGRect.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false // The enclosing SwiftUI button owns the tap.
            addSubview(island)
            island.liquidGlass = true
            island.lyricLines = 1
            island.setTitle("歌词预览", subtitle: "", playing: false)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0 else { return }
            let size: CGSize
            switch island.state {
            case .musicCompact: size = CGSize(width: 88, height: 34)
            case .lyricHang: size = CGSize(width: 172, height: 40)
            default: size = CGSize(width: 240, height: 54)
            }
            let width = min(bounds.width, size.width)
            let target = CGRect(x: (bounds.width - width) / 2, y: 12, width: width, height: size.height)
            guard target != lastTarget else { return }
            if lastTarget.isEmpty {
                island.frame = target
            } else {
                island.morphGlass(to: target)
            }
            lastTarget = target
        }
    }

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ host: Host, context: Context) {
        host.island.glassSurface?.tintPercent = tint
        host.island.glassSurface?.refractionWidth = band
        if host.island.state != state {
            host.island.state = state
            host.setNeedsLayout()
        }
    }
}

@available(iOS 16.0, *)
struct GlassOpticsPreview: View {
    var tint: Double
    var band: Double
    @State private var showGlass = true
    @State private var playbackStyle = 0
    private let styles: [IKState] = [.lyric, .lyricHang, .musicCompact]

    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                GlassPreviewPattern(lightHalf: true)
                if showGlass {
                    Button {
                        playbackStyle = (playbackStyle + 1) % styles.count
                    } label: {
                        GlassPlaybackPreview(state: styles[playbackStyle], tint: tint, band: band)
                            .padding(.horizontal, 16)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("预览下一种玻璃播放样式")
                }
            }
            .frame(height: 86)
            if showGlass { Text("轻点胶囊可切换播放样式").font(.caption).foregroundStyle(.secondary) }
            Picker("折射对照", selection: $showGlass) {
                Text("原背景").tag(false)
                Text("玻璃").tag(true)
            }
            .pickerStyle(.segmented)
        }
    }
}

// 岛的预览。里面的颜色都是岛自己的颜色，不跟随系统外观
@available(iOS 16.0, *)
struct IslandPreview: View {
    var mode: PreviewMode
    var s: Settings

    var body: some View {
        let accent = Color(hex: s.accent)
        let pill = RoundedRectangle(cornerRadius: 36, style: .continuous)
        VStack(spacing: 10) {
            switch mode {
            case .idle:
                Capsule().fill(Color.black).frame(width: 126, height: 37)
            case .music:
                let compact = s.defaultMusicView == 1 || !s.lyric
                if compact {
                    HStack(spacing: 12) {
                        Disc(size: 27, spinning: s.spin, seconds: s.spinSeconds, accent: accent)
                        Spacer(minLength: 0)
                        Image(systemName: "waveform").foregroundColor(accent).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12)
                    .frame(maxWidth: s.placement == 1 ? 240 : 88)
                    .frame(height: 38)
                    .islandBackground(glass: s.liquidGlass, tint: s.glassTintPercent, band: s.glassRefractionWidth)
                    .ikGlow(s, shape: pill)
                } else if s.defaultMusicView == 2 {
                    HangCapsulePreview(s: s, accent: accent)
                } else {
                    LyricCapsulePreview(s: s, accent: accent)
                }
            case .notif:
                if s.notif {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color(hex: "2A2A31"))
                            .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("发送者").font(.system(size: 16, weight: .bold)).foregroundColor(Color(hex: s.notifTitleColor))
                            Text("通知内容预览").font(.system(size: 13)).foregroundColor(Color(hex: s.notifMessageColor))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: 320)
                    .frame(height: 76)
                    .islandBackground(glass: s.liquidGlass, tint: s.glassTintPercent, band: s.glassRefractionWidth)
                    .ikGlow(s, shape: pill)
                } else {
                    Capsule().fill(Color.black).frame(width: 126, height: 37)
                    Text("已关闭，通知仍走系统横幅").font(.footnote).foregroundColor(Color.white.opacity(0.6))
                }
            }
        }
        .frame(height: 96)
        .padding(.horizontal, 12)
        .background { if s.liquidGlass { GlassPreviewPattern() } }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: mode)
    }
}

// 歌词态的预览。文字位置和岛上的算法一致：居中、自定义都以整个胶囊的中线为准，
// 自定义再加偏移；文字只在封面右边那块区域里移动，到边就停住
@available(iOS 16.0, *)
struct LyricCapsulePreview: View {
    var s: Settings
    var accent: Color

    private static let sample = "正在唱的这一句歌词"

    private func width(_ text: String, size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: weight)]).width) + 1
    }

    var body: some View {
        let size = CGFloat(s.lyricFontSize)
        let two = s.lyricLines >= 2
        let titleColor = s.previewColor(mode: s.titleColorMode, custom: s.titleColor)
        let lyricColor = s.previewColor(mode: s.lyricColorMode, custom: s.lyricColor)
        let lyricSize = two ? max(11, size - 3) : size
        let lines: [(String, CGFloat, UIFont.Weight)] = two
            ? [("歌名", size, .bold), (Self.sample, lyricSize, .regular)]
            : [(Self.sample, lyricSize, .bold)]
        let custom = s.lyricAlignment == 3
        let disc: CGFloat = two ? 54 : 38
        let pill = RoundedRectangle(cornerRadius: 36, style: .continuous)
        GeometryReader { geo in
            let W = geo.size.width, H = geo.size.height
            let areaX = 12 + disc + 12, areaW = max(0, W - areaX - 16)
            let mid = W / 2 + (custom ? CGFloat(s.lyricOffsetX) : 0)
            let lineHeight: [CGFloat] = two ? [size + 6, lyricSize + 5] : [size + 6]
            let blockH = lineHeight.reduce(0, +)
            let dy = custom ? max(-(H - blockH) / 2 + 3, min((H - blockH) / 2 - 3, CGFloat(s.lyricOffsetY))) : 0
            ZStack(alignment: .topLeading) {
                Disc(size: disc, spinning: s.spin, seconds: s.spinSeconds, accent: accent)
                    .position(x: 12 + disc / 2, y: H / 2)
                ForEach(lines.indices, id: \.self) { i in
                    let line = lines[i]
                    let tw = min(areaW, width(line.0, size: line.1, weight: line.2))
                    let spare = areaW - tw
                    let x: CGFloat = s.lyricAlignment == 0 ? 0
                        : (s.lyricAlignment == 2 ? spare : max(0, min(spare, mid - areaX - tw / 2)))
                    let y = (H - blockH) / 2 + dy + lineHeight[..<i].reduce(0, +) + lineHeight[i] / 2
                    Group {
                        if two && i == 0 {
                            Text(line.0).font(.system(size: line.1, weight: .bold)).foregroundColor(titleColor).lineLimit(1)
                        } else {
                            LyricSample(color: lyricColor, font: .system(size: line.1, weight: two ? .regular : .bold),
                                        filled: s.lyricEffect == 1, glass: s.liquidGlass)
                        }
                    }
                    .frame(width: tw, alignment: .leading)
                    .position(x: areaX + x + tw / 2, y: y)
                }
                // 胶囊中线，方便看出“居中”是对着哪里
                if s.lyricAlignment == 1 || custom {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: H - 16)
                        .position(x: W / 2, y: H / 2)
                }
            }
        }
        .frame(maxWidth: 320)
        .frame(height: two ? 76 : 58)
        .islandBackground(glass: s.liquidGlass, tint: s.glassTintPercent, band: s.glassRefractionWidth)
        .ikGlow(s, shape: pill)
        .accessibilityHidden(true)
    }
}

// 悬挂歌词的预览：比系统岛只高一点的胶囊，左边方形专辑图、右边音柱，
// 中间上半部是开孔（用深灰示意），开孔正下方一行居中的小字歌词
@available(iOS 16.0, *)
struct HangCapsulePreview: View {
    var s: Settings
    var accent: Color

    private var artwork: some View {
        RoundedRectangle(cornerRadius: s.placement == 1 ? 6 : 4, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: "3A3A44"), accent.opacity(0.7)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    var body: some View {
        let lyricColor = s.previewColor(mode: s.lyricColorMode, custom: s.lyricColor)
        let small = CGFloat(max(11, min(13, s.lyricFontSize - 4)))
        let lyric = LyricSample(color: lyricColor, font: .system(size: small, weight: .medium), filled: s.lyricEffect == 1, glass: s.liquidGlass)
        Group {
            if s.placement == 1 {
                ZStack(alignment: .top) {
                    HStack(spacing: 8) {
                        artwork.frame(width: 27, height: 27)
                        Spacer(minLength: 0)
                        Image(systemName: "waveform").font(.system(size: 16, weight: .semibold)).foregroundColor(accent)
                    }
                    .padding(.horizontal, 10)
                    .frame(maxHeight: .infinity)
                    // 开孔示意
                    Capsule().fill(Color(hex: "16161A")).frame(width: 96, height: 28).padding(.top, 5)
                    lyric.padding(.top, 35)
                }
                .frame(width: 250, height: 54)
            } else {
                HStack(spacing: 8) {
                    artwork.frame(width: 20, height: 20)
                    lyric.frame(maxWidth: .infinity)
                    Image(systemName: "waveform").font(.system(size: 13, weight: .semibold)).foregroundColor(accent)
                }
                .padding(.horizontal, 6)
                .frame(width: 230, height: 30)
            }
        }
        .islandBackground(glass: s.liquidGlass, tint: s.glassTintPercent, band: s.glassRefractionWidth)
        .ikGlow(s, shape: Capsule())
        .accessibilityHidden(true)
    }
}

// 一句示例歌词。填色动效时前半句是歌词颜色、后半句是没唱到的底色
@available(iOS 16.0, *)
struct LyricSample: View {
    var color: Color
    var font: Font
    var filled: Bool
    var glass = false

    var body: some View {
        let text = Text("正在唱的这一句歌词").font(font).lineLimit(1)
        if filled {
            text.foregroundColor(Color.white.opacity(glass ? 0.82 : 0.5))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        text.foregroundColor(color)
                            .fixedSize()
                            .frame(width: geo.size.width * 0.55, alignment: .leading)
                            .clipped()
                    }
                }
        } else {
            text.foregroundColor(color)
        }
    }
}

// 过渡动画的演示：一个模拟的系统岛，下面的胶囊按所选风格出现、停留、收起、再出现。
// trigger 每变一次就从头播一遍。同样画在深色舞台上（调用处加 ikStageRow）
@available(iOS 16.0, *)
struct TransitionStage: View {
    var style: Int
    var trigger: Int
    var accent: Color
    var liquidGlass = false
    var glassTintPercent = 3.0
    var glassRefractionWidth = 6.0

    @State private var shown = true
    @State private var run = 0

    private var appear: Animation {
        switch style {
        case 1: return .spring(response: 0.42, dampingFraction: 1.0)
        case 2: return .easeInOut(duration: 0.3)
        case 3: return .spring(response: 0.45, dampingFraction: 0.58)
        case 4: return .spring(response: 0.6, dampingFraction: 0.4)
        default: return .spring(response: 0.5, dampingFraction: 0.62)
        }
    }

    // 淡入和缩放是原地出现，其余是从岛里长出来
    private var inPlace: Bool { style == 2 || style == 3 }

    private func play() {
        run += 1
        let current = run
        var snap = Transaction()
        snap.disablesAnimations = true
        withTransaction(snap) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard current == run else { return }
            withAnimation(appear) { shown = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
            guard current == run else { return }
            withAnimation(.easeIn(duration: 0.3)) { shown = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard current == run else { return }
            withAnimation(appear) { shown = true }
        }
    }

    var body: some View {
        let tucked = !shown && !inPlace
        ZStack(alignment: .top) {
            HStack(spacing: 10) {
                Circle().fill(Color(hex: "3A3A44")).frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(Color.white.opacity(0.85)).frame(width: 92, height: 8)
                    Capsule().fill(accent).frame(width: 136, height: 7)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .opacity(tucked ? 0 : 1)
            .frame(width: tucked ? 112 : 248, height: tucked ? 26 : 54)
            .islandBackground(glass: liquidGlass, tint: glassTintPercent, band: glassRefractionWidth)
            .scaleEffect(!shown && style == 3 ? 0.6 : 1)
            .opacity(!shown && inPlace ? 0 : 1)
            .offset(y: tucked ? 5 : 48)

            // 模拟的系统岛，盖在上面
            Capsule().fill(Color.black).frame(width: 126, height: 37)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112, alignment: .top)
        .background { if liquidGlass { GlassPreviewPattern() } }
        .padding(.top, 10)
        .task(id: trigger) {
            guard trigger != 0 else { return }
            play()
        }
        .accessibilityHidden(true)
    }
}
