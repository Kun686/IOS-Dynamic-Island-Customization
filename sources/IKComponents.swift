import SwiftUI

// 设置界面用系统的 Form / List、系统字体和语义颜色，跟随系统的浅色 / 深色。
// 各设置页共用的列表控件、壁纸与灵动岛预览。

// MARK: - 设置行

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
    @EnvironmentObject private var store: Store
    @State private var editing = false
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var format = "%.0f"
    var unit = ""

    var body: some View {
        // 老配置的值可能越过当前滑杆边界。打开页面时只限制显示值，用户拖动后再保存。
        let selection = Binding(get: {
            value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : range.lowerBound
        }, set: { value = $0 })
        let shown = String(format: format, selection.wrappedValue) + unit
        VStack(alignment: .leading, spacing: 2) {
            LabeledContent(title) { Text(shown).monospacedDigit() }
            Slider(value: selection, in: range, step: step) {
                Text(title)
            } onEditingChanged: { active in
                editing = active
                store.setSliderEditing(active)
            }
            .labelsHidden()
            .tint(Color(uiColor: .systemBlue))
            .accessibilityValue(shown)
        }
        .onDisappear {
            if editing { editing = false; store.setSliderEditing(false) }
        }
        .padding(.vertical, 2)
    }
}

// 自定义时显示取色器。传入默认颜色的名称时，菜单也可以恢复该设置的默认值。
@available(iOS 16.0, *)
struct ColorModeRow: View {
    var title: String
    @Binding var mode: Int
    var color: WritableKeyPath<Settings, String>
    var defaultTitle: String?

    var body: some View {
        IKSettingsChoice(title, selection: $mode,
                      (defaultTitle.map { [($0, 3)] } ?? []) + [("强调色", 0), ("跟随封面", 1), ("自定义", 2)],
                      menu: true)
        if mode == 2 {
            IKSettingsColor("自定义\(title)", color: color)
        }
    }
}

@available(iOS 16.0, *)
extension View {
    func ikStageRow() -> some View {
        frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets())
            .listRowBackground(PreviewWallpaper())
            .listRowSeparator(.hidden)
    }
}

@available(iOS 16.0, *)
struct IKGlowPresetPicker: View {
    @Binding var selection: Int
    var accent: String

    var body: some View {
        let columns = [GridItem(.adaptive(minimum: 100), spacing: 10)]
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(IKGlowPreset.all) { preset in
                IKPresetSwatch(title: preset.name,
                              colors: preset.colors(accent: accent),
                              selected: selection == preset.id) { selection = preset.id }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: - 岛的预览

// 设置页共用的薄暮山景壁纸。在不同宽度上按比例构图，歌词所在的上半部保留天空。
@available(iOS 16.0, *)
struct PreviewWallpaper: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: w*x, y: h*y) }
            let sky = Gradient(colors: ["364B60", "627787", "B6A898"].map { Color(hex: $0) })
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(sky,
                startPoint: point(0, 0), endPoint: point(0.8, 1)))
            var far = Path()
            far.move(to: point(0, 0.62))
            far.addQuadCurve(to: point(0.56, 0.64), control: point(0.24, 0.92))
            far.addQuadCurve(to: point(1, 0.46), control: point(0.84, 0.34))
            far.addLine(to: point(1, 1)); far.addLine(to: point(0, 1)); far.closeSubpath()
            context.fill(far, with: .color(Color(hex: "71858C")))
            var near = Path()
            near.move(to: point(0, 0.71))
            near.addQuadCurve(to: point(0.62, 0.89), control: point(0.28, 0.56))
            near.addQuadCurve(to: point(1, 0.79), control: point(0.83, 0.97))
            near.addLine(to: point(1, 1)); near.addLine(to: point(0, 1)); near.closeSubpath()
            context.fill(near, with: .linearGradient(Gradient(colors: [Color(hex: "586E77"), Color(hex: "435C65")]),
                startPoint: point(0, 0.62), endPoint: point(1, 1)))
        }
        .accessibilityHidden(true)
    }
}

enum PreviewMode: Hashable { case idle, music, notif }

private struct GlassPreviewSurface: UIViewRepresentable {
    var radius: CGFloat
    var tint: Double
    var optics: IKGlassOptics
    func makeUIView(context: Context) -> IKGlassSurface { IKGlassSurface() }
    func updateUIView(_ view: IKGlassSurface, context: Context) {
        view.cornerLimit = radius
        view.tintPercent = tint
        view.optics = optics
    }
}

private extension View {
    @ViewBuilder func islandBackground(glass: Bool, tint: Double, optics: IKGlassOptics, radius: CGFloat = 36) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        if glass { clipShape(shape).background(GlassPreviewSurface(radius: radius, tint: tint, optics: optics)) }
        else { background(Color.black).clipShape(shape) }
    }
}

// 给材质预览一张有细节的底图，方便对照边缘和中心。
@available(iOS 15.0, *)
struct GlassPreviewPattern: View {
    var tonalRange = false
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let colors = tonalRange
                ? ["263858", "53738B", "B1CFC8", "E6D4A9"]
                : ["1C304C", "3D6670"]
            context.fill(Path(rect), with: .linearGradient(Gradient(colors: colors.map { Color(hex: $0) }),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            var lines = Path()
            for x in stride(from: -size.height, through: size.width, by: 18) {
                lines.move(to: CGPoint(x: x, y: 0))
                lines.addLine(to: CGPoint(x: x + size.height, y: size.height))
            }
            let ink = Gradient(colors: [.white.opacity(0.36), .white.opacity(0.20), .black.opacity(0.32)])
            context.stroke(lines, with: tonalRange ? .linearGradient(ink, startPoint: .zero,
                endPoint: CGPoint(x: size.width, y: 0)) : .color(.white.opacity(0.21)), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }
}

private struct GlassPlaybackPreview: UIViewRepresentable {
    var state: IKState
    var tint: Double
    var optics: IKGlassOptics

    final class Host: UIView {
        let island = IKIslandView()
        private var lastTarget = CGRect.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false // The enclosing SwiftUI button owns the tap.
            addSubview(island)
            island.liquidGlass = true
            island.lyricLines = 1

        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0 else { return }
            let size: CGSize
            switch island.state {
            case .musicCompact: size = CGSize(width: 96, height: 36)
            case .lyricHang: size = CGSize(width: 196, height: 42)
            default: size = CGSize(width: 288, height: 64)
            }
            let width = min(bounds.width, size.width)
            let target = CGRect(x: (bounds.width - width) / 2, y: 20, width: width, height: size.height)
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
    static func dismantleUIView(_ host: Host, coordinator: ()) { host.island.cancelGlassMorph() }

    func updateUIView(_ host: Host, context: Context) {
        host.island.glassSurface?.tintPercent = tint
        host.island.glassSurface?.optics = optics
        if host.island.state != state {
            if !host.island.bounds.isEmpty { host.island.prepareForGlassStyleChange() }
            host.island.state = state
            host.island.lyricLines = state == .lyric ? 2 : 1
            host.island.setLyric("海风轻轻掠过耳边", title: "海岸线", lineDuration: 4, elapsed: 1.6, playing: false)
            host.setNeedsLayout()
        }
    }
}

@available(iOS 16.0, *)
struct GlassOpticsPreview: View {
    var tint: Double
    var optics: IKGlassOptics
    @State private var testPattern = false
    @State private var showGlass = true
    @State private var playbackStyle = 0
    private let styles: [IKState] = [.musicCompact, .lyric, .lyricHang]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZStack {
                if testPattern { GlassPreviewPattern(tonalRange: true) } else { PreviewWallpaper() }
                Button {
                    playbackStyle = (playbackStyle + 1) % styles.count
                } label: {
                    GlassPlaybackPreview(state: styles[playbackStyle], tint: tint, optics: optics)
                        .padding(.horizontal, 12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(showGlass ? 1 : 0)
                .disabled(!showGlass)
                .accessibilityHidden(true)
            }
            .frame(height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            IKSettingsChoice("预览播放样式", selection: $playbackStyle, [("紧凑", 0), ("歌词", 1), ("悬挂", 2)])
            .disabled(!showGlass)
            IKSettingsToggle("调试用折射条纹", isOn: $testPattern)
            IKSettingsToggle("显示玻璃", isOn: $showGlass)
                .accessibilityHint("关闭可查看同一位置的原背景")
        }
        .padding(.vertical, 4)
    }
}

// 预览直接复用 HUD 的胶囊、排字和逐字时间轴。壁纸与开孔是设置页内的示意场景。
@available(iOS 16.0, *)
struct IslandPreview: View {
    var mode: PreviewMode
    var s: Settings
    var showGlow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var started = Date()

    private var state: IKState {
        switch mode {
        case .idle: return .hidden
        case .notif: return s.notif ? .notif : .hidden
        case .music:
            if !s.lyric || s.defaultMusicView == 1 { return .musicCompact }
            return s.defaultMusicView == 2 ? .lyricHang : .lyric
        }
    }

    var body: some View {
        Group {
            if !reduceMotion && (state == .lyric || state == .lyricHang) {
                TimelineView(.periodic(from: started, by: 5)) { stage(lineStart: $0.date) }
            } else {
                stage(lineStart: started)
            }
        }
        .frame(height: 140)
        .clipped()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mode == .music ? (s.placement == 0 ? "音乐预览，胶囊位于系统岛下方" : "音乐预览，胶囊覆盖系统岛") :
                            (mode == .idle ? "待机预览" : (s.notif ? "通知预览" : "通知已关闭")))
    }

    private func stage(lineStart: Date) -> some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let cutoutY = state == .notif && s.placement == 1 ? 12 + s.coverOffsetY : 12
            let cutout = CGRect(x: (width - 108) / 2, y: cutoutY, width: 108, height: 31)
            let frame = sampleFrame(width: width, cutout: cutout)
            ZStack(alignment: .topLeading) {
                if state != .hidden {
                    PreviewCapsule(state: state, s: s, cutout: cutout, frame: frame,
                                   showGlow: showGlow, reduceMotion: reduceMotion,
                                   lineStart: lineStart)
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                Capsule().fill(.black).frame(width: cutout.width, height: cutout.height)
                    .position(x: cutout.midX, y: cutout.midY)
                if mode == .notif && !s.notif {
                    Text("通知已关闭").font(.footnote).foregroundStyle(.black.opacity(0.75))
                        .frame(maxWidth: .infinity).offset(y: cutout.maxY + 10)
                }
            }
        }
    }

    private func sampleFrame(width: CGFloat, cutout: CGRect) -> CGRect {
        if state == .notif {
            return s.notificationSampleFrame(viewport: CGSize(width: width, height: 140), cutout: cutout)
        }
        let cover = s.placement == 1
        let wide = max(1, min(width - 24, 360))
        let style: CapsuleStyle
        let w: CGFloat, h: CGFloat
        switch state {
        case .musicCompact:
            style = .compact; w = cover ? 240 : 84; h = cover ? cutout.height + s.coverExtraHeight : 34
        case .lyricHang:
            style = .hang; w = cover ? 240 : 300; h = cover ? cutout.height + 22 : 30
        default:
            style = .lyric; w = wide
            h = cover ? cutout.height + (s.lyricLines >= 2 ? 55 : 39) : (s.lyricLines >= 2 ? 58 : 46)
        }
        let adjustment = s.capsuleLayouts[style.rawValue] ?? CapsuleAdjustment()
        let baseW = min(w, wide)
        let baseY = cover ? cutout.minY - s.coverExtraHeight / 2 + s.coverOffsetY : cutout.maxY + 7
        let size = CGSize(width: min(wide, max(64, baseW + adjustment.left + adjustment.right)),
                          height: min(140, max(28, h + adjustment.top + adjustment.bottom)))
        return CGRect(x: min(width - size.width, max(0, (width - baseW) / 2 - adjustment.left + adjustment.x)),
                      y: min(140 - size.height, max(0, baseY - adjustment.top + adjustment.y)),
                      width: size.width, height: size.height)
    }
}

@available(iOS 16.0, *)
private struct PreviewCapsule: UIViewRepresentable {
    let state: IKState
    let s: Settings
    let cutout: CGRect
    let frame: CGRect
    let showGlow: Bool
    let reduceMotion: Bool
    let lineStart: Date
    private static let lyrics = ["海风轻轻掠过耳边", "远山倒映在水面上", "灯火落在安静海湾",
                                 "晚潮漫过白色沙岸", "星光铺满来时的路", "天边渐渐亮起晨光"]
    private static let wordEnds = [0.55, 0.95, 1.70, 2.15, 2.78, 3.35, 3.90, 4.45]
    private static let words: [[AnyHashable: Any]] = wordEnds.indices.map { i in
        let start: Double = i == 0 ? 0 : wordEnds[i - 1]
        return ["location": i, "length": 1, "start": start, "end": wordEnds[i]]
    }

    final class Host: UIView {
        let capsule = IKIslandView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            capsule.frame = bounds
            capsule.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            // IKIslandView 将背光插在自己的同级，背景与胶囊都留在预览容器里。
            addSubview(capsule)
        }
        required init?(coder: NSCoder) { fatalError() }
    }

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ host: Host, context: Context) {
        let view = host.capsule
        view.state = state
        view.liquidGlass = s.liquidGlass
        view.glassSurface?.tintPercent = s.glassTintPercent
        view.glassSurface?.optics = s.glassOptics
        view.coversCutout = s.placement == 1 && cutout.intersects(frame)
        view.cutoutWidth = cutout.width + 2 * abs(frame.midX - cutout.midX)
        view.cutoutBand = max(0, cutout.maxY - frame.minY)
        view.lyricLines = state == .lyricHang ? 1 : s.lyricLines
        view.lyricAlignment = s.lyricAlignment
        view.lyricOffsetX = s.lyricOffsetX
        view.lyricOffsetY = s.lyricOffsetY
        view.lyricFontSize = s.lyricFontSize
        view.lyricFontStyle = s.lyricFontStyle
        view.lyricEffect = s.lyricEffect
        view.accent = .lightGray
        view.lyricColor = UIColor(s.previewColor(mode: s.lyricColorMode, custom: s.lyricColor))
        view.lyricBaseColor = s.lyricBaseColorMode == 3 ? nil : UIColor(s.previewColor(mode: s.lyricBaseColorMode, custom: s.lyricBaseColor))
        view.titleColor = UIColor(s.previewColor(mode: s.titleColorMode, custom: s.titleColor))
        view.artistColor = UIColor(s.previewColor(mode: s.artistColorMode, custom: s.artistColor))
        view.hangSquareCover = !s.spin
        view.cover.setSpinning(s.spin && !reduceMotion, period: s.spinSeconds)
        view.setBarsAnimating(false)
        view.glowColors = s.glowColors.map { UIColor($0) }
        view.glowSeconds = s.glowSeconds
        view.backlightRadius = s.backlightRadius
        view.glowBorder = showGlow && s.glowBorder
        view.glowBacklight = showGlow && s.glowBacklight && !reduceMotion
        view.showsProgress = s.progressRing && state != .notif
        view.ringColor = UIColor(s.previewColor(mode: s.ringColorMode, custom: s.ringColor))
        view.progress = 0.36
        if state == .notif {
            view.notifTitleColor = UIColor(Color(hex: s.notifTitleColor))
            view.notifMessageColor = UIColor(Color(hex: s.notifMessageColor))
            view.setNotifTitle("发送者", message: "通知内容预览")
        } else if state == .lyric || state == .lyricHang {
            let lines = Self.lyrics
            let step = Int(lineStart.timeIntervalSinceReferenceDate / 5) % lines.count
            let index = reduceMotion ? lines.count / 2 : (step + lines.count) % lines.count
            let previous = s.showPastLyrics ? Array(lines.prefix(index).reversed()) : []
            view.setLyricContextBefore(previous, after: Array(lines.dropFirst(index + 1)),
                                       lineNumber: UInt(index + 1), playSession: "preview")
            let elapsed = reduceMotion ? 2 : min(5, max(0, -lineStart.timeIntervalSinceNow) + 0.55)
            view.setLyric(lines[index], title: "海岸线", artist: "示例歌手", words: Self.words, lineDuration: 5,
                          elapsed: elapsed, playing: !reduceMotion)
        }
    }

    static func dismantleUIView(_ host: Host, coordinator: ()) {
        let view = host.capsule
        view.invalidateLyricProgress()
        view.cover.setSpinning(false, period: 0)
        view.glowBacklight = false
    }
}

// 过渡动画的演示：一个模拟的系统岛，下面的胶囊按所选风格出现、停留、收起、再出现。
// trigger 每变一次就从头播一遍，与音乐预览共用壁纸。
@available(iOS 16.0, *)
struct TransitionStage: View {
    var style: Int
    var trigger: Int
    var accent: Color
    var liquidGlass = false
    var glassTintPercent = 3.0
    var glassOptics = IKDefaultGlassOptics()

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
            .islandBackground(glass: liquidGlass, tint: glassTintPercent, optics: glassOptics)
            .scaleEffect(!shown && style == 3 ? 0.6 : 1)
            .opacity(!shown && inPlace ? 0 : 1)
            .offset(y: tucked ? 5 : 48)

            // 模拟的系统岛，盖在上面
            Capsule().fill(Color.black).frame(width: 126, height: 37)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 112, alignment: .top)
        .padding(.top, 10)
        .task(id: trigger) {
            guard trigger != 0 else { return }
            play()
        }
        .accessibilityHidden(true)
    }
}
