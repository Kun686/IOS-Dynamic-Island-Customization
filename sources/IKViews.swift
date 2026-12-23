import SwiftUI
import CryptoKit
import Photos
import PhotosUI
import UniformTypeIdentifiers

// 供 Objective-C 的主程序调用：整个 App 的界面
@objc(IKSettingsFactory)
public final class IKSettingsFactory: NSObject {
    @MainActor @objc public static func makeSettingsViewController() -> UIViewController {
        if #available(iOS 16.0, *) {
            let navigation = SettingsNavigation()
            navigation.recordLifecycle(.launch)
            return UIHostingController(rootView: IKSettingsRoot(navigation: navigation))
        }
        return UIViewController()
    }

    @MainActor @objc public static func prepareSettingsSurface(_ window: UIView, page: UIViewController) {
        let surface = UIColor.systemGroupedBackground
        window.backgroundColor = surface
        window.isOpaque = true
        page.view.backgroundColor = surface
        page.view.isOpaque = true
        window.layoutIfNeeded()
        page.view.layoutIfNeeded()
    }
}

// 界面跟随系统的浅色 / 深色，这里不再强制深色；强调色继续作为各种系统控件的 tint
@available(iOS 16.0, *)
struct IKSettingsRoot: View {
    @StateObject private var store = Store()
    let navigation: SettingsNavigation
    var body: some View {
        SettingsStack()
            .modifier(IKSettingsLifecycle())
            .environmentObject(navigation)
            .environmentObject(store)
            .tint(Color(hex: store.s.accent))
    }
}

@available(iOS 16.0, *)
struct SettingsStack: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    var body: some View {
        NavigationStack(path: Binding(get: { navigation.path }, set: {
            navigation.navigate($0, active: UIApplication.shared.applicationState == .active)
        })) {
            HomeView().navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .notifications: NotifyView()
                case .codes: BeadSettingsView()
                case .lyrics: LyricView()
                case .cover: CoverView()
                case .appearance: AppearanceView()
                case .about: AboutView()
                case .layout(let style): CapsuleLayoutEditor(style: style, previewID: navigation.editorID)
                case .app(let id): NotificationAppDestination(id: id)
                }
            }
        }
    }
}

// MainApplicationDelegate owns a UIWindow directly, including on iOS 16.
@available(iOS 16.0, *)
struct IKSettingsLifecycle: ViewModifier {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var navigation: SettingsNavigation
    @StateObject private var hud = HUDRunStatus(read: { IKReadHUDRunState() }, setEnabled: { SetHUDEnabled($0) })
    @State private var scenePhase = ScenePhase.inactive
    @StateObject private var notificationPreview = NotificationPreviewSession()
    @StateObject private var updates = IKUpdateCenter()
    @State private var updateHeight: PresentationDetent = .large

    func body(content: Content) -> some View {
        Group {
            if updates.required {
                ScrollView { IKUpdateNotice(updates: updates) }
                    .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            } else {
                Group {
                    if updates.firstCheckPending {
                        ProgressView("正在检查使用权限…")
                    } else if updates.needsAuthorization {
                        NavigationStack { IKAuthorizationView(updates: updates) }
                    } else {
                        content
                    }
                }
                    .sheet(isPresented: Binding(get: { updates.offer && !updates.required }, set: {
                        if !$0 { updates.later() }
                    }), onDismiss: { updateHeight = .large }) {
                        ScrollView { IKUpdateNotice(updates: updates) }
                            .presentationDetents([.medium, .large], selection: $updateHeight)
                            .presentationDragIndicator(.visible)
                    }
            }
        }
            .environmentObject(updates)
            .environmentObject(hud)
            .environmentObject(notificationPreview)
            .environment(\.scenePhase, scenePhase)
            .task { await updates.launch() }
            .onAppear {
                switch UIApplication.shared.applicationState {
                case .active: scenePhase = .active
                case .background: scenePhase = .background
                default: scenePhase = .inactive
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                NotificationEditorTrace.shared.setForeground(true)
                scenePhase = .active
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                navigation.savePosition()
                NotificationEditorTrace.shared.setForeground(false)
                scenePhase = .inactive
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                updates.enteredBackground()
                navigation.recordLifecycle(.background)
                scenePhase = .background
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                navigation.recordLifecycle(.foreground)
                Task { await updates.reopened() }
            }
            .onChange(of: scenePhase) { phase in
                // 在岛上切换过播放样式的话，回到设置时把“默认播放样式”读回来
                if phase == .background { store.cachedNotificationApps = nil }
                if phase == .active { store.reloadHUDKeys() } else { store.setSliderEditing(false) }
            }
    }
}

@available(iOS 16.0, *)
extension Store {
    // 某个应用的通知是否交给灵动岛（应用列表和应用详情页共用）
    func notifEnabled(_ id: String) -> Binding<Bool> {
        Binding(
            get: { self.s.notifApps.contains(id) },
            set: { on in
                if on { if !self.s.notifApps.contains(id) { self.s.notifApps.append(id) } }
                else { self.s.notifApps.removeAll { $0 == id } }
            })
    }
}

// MARK: - 首页

@available(iOS 16.0, *)
struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject private var hud: HUDRunStatus
    @Environment(\.scenePhase) private var scenePhase
    @State private var mode: PreviewMode = .music

    private var runningDescription: String {
        if store.saveFailed { return "保存失败：没有写入配置文件的权限。" }
        if hud.switching { return "正在切换…" }
        guard let state = hud.state else { return "正在读取运行状态…" }
        switch state {
        case .stopped: return "未启动。打开后岛才会出现。"
        case .running: return "运行中，更改即时生效。"
        default: return "无法确认灵动岛的运行状态。"
        }
    }

    // 各功能行右边的当前状态小字
    private var notifStatus: String { store.s.notif ? "\(store.s.notifApps.count) 个应用" : "关闭" }
    private var lyricStatus: String {
        guard store.s.lyric else { return "关闭" }
        switch store.s.defaultMusicView {
        case 1: return "紧凑态"
        case 2: return "悬挂歌词"
        default: return "歌词态"
        }
    }
    private var coverStatus: String {
        let parts = [store.s.spin ? "转动" : nil, store.s.progressRing ? "进度环" : nil].compactMap { $0 }
        return parts.isEmpty ? "关闭" : parts.joined(separator: " · ")
    }
    private var appearanceStatus: String { store.s.placement == 1 ? "覆盖系统岛" : "系统岛下方" }
    private var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
    }

    var body: some View {
        List {
            Section {
                IslandPreview(mode: mode, s: store.s)
                    .ikStageRow()
                    .background(SettingsScrollMarker(route: nil))
                Picker("预览内容", selection: $mode) {
                    Text("待机").tag(PreviewMode.idle)
                    Text("音乐").tag(PreviewMode.music)
                    Text("通知").tag(PreviewMode.notif)
                }
                .pickerStyle(.segmented)
            }

            Section {
                // 开关这一行只放一行字：两行文字时图标按第一行对齐，和下面各行的图标对不齐（用户 #204）。状态写到这一组下面
                IKSettingsToggle("运行", isOn: Binding(get: { hud.state == .running }, set: { on in Task { await hud.setRunning(on) } }))
                .disabled(hud.switching || hud.state == nil || hud.state == .unavailable)
                if hud.state == .unavailable {
                    IKActionButton("重新读取运行状态") { Task { await hud.refresh() } }
                }
            } footer: {
                Text(runningDescription)
                    .foregroundColor(store.saveFailed ? .red : nil)
            }

            Section {
                IKSettingsLink("应用通知", route: .notifications, detail: notifStatus, icon: "bell.badge.fill", color: .red)
                IKSettingsLink("验证码", route: .codes, detail: store.s.beadsEnabled ? BeadPicker.style.label(in: store.s) : "关闭",
                               icon: "drop.fill", color: .teal)
                IKSettingsLink("歌词", route: .lyrics, detail: lyricStatus, icon: "music.mic", color: .pink)
                IKSettingsLink("封面与进度", route: .cover, detail: coverStatus, icon: "opticaldisc", color: .orange)
                IKSettingsLink("外观与动画", route: .appearance, detail: appearanceStatus, icon: "sparkles", color: .indigo)
            }

            Section {
                IKSettingsLink("关于", route: .about, detail: version, icon: "info.circle.fill", color: .gray)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("灵动岛")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            // 通知应用默认全部打开：只在第一次（配置里从来没有选过应用）做一次，之后完全听用户的
            guard !store.s.notifDefaultsApplied else { return }
            let fill = store.notifAppsEmptyAtLaunch && store.s.notifApps.isEmpty
            let ids = fill ? await Task.detached { AppList.load(icons: false).map(\.id) }.value : []
            if fill && store.s.notifApps.isEmpty && !ids.isEmpty { store.s.notifApps = ids }
            store.s.notifDefaultsApplied = true
        }
        .task(id: scenePhase) {
            await hud.refresh(for: scenePhase)
        }
    }
}

// Mounted inside a list row or scroll content, including on iOS 16.
@available(iOS 16.0, *)
private struct SettingsScrollMarker: UIViewRepresentable {
    let route: SettingsRoute?
    @EnvironmentObject var navigation: SettingsNavigation
    final class Marker: UIView {
        weak var navigation: SettingsNavigation?
        var route: SettingsRoute?
        override func didMoveToWindow() { super.didMoveToWindow(); attach() }
        override func layoutSubviews() { super.layoutSubviews(); attach() }
        func attach() {
            guard window != nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let scroll = view as? UIScrollView { navigation?.attach(scroll, route: route); return }
                ancestor = view.superview
            }
        }
    }
    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }
    func updateUIView(_ marker: Marker, context: Context) {
        marker.route = route
        marker.navigation = navigation
        marker.attach()
    }
}

// MARK: - 相册选图

// 0.6.7 用 PHPickerViewController + NSItemProvider.loadDataRepresentation 取图，真机上报
// “NSItemProviderErrorDomain -1000：Cannot load representation of type public.jpeg”。现在的顺序：
//   1. 弹出选择器之前先申请照片权限（PHPhotoLibrary.requestAuthorization(for: .readWrite)）；
//   2. 选择器用 PHPickerConfiguration(photoLibrary: .shared()) 创建，结果里带 assetIdentifier；
//   3. 有权限并且拿到标识：PHAsset + PHImageManager.requestImageDataAndOrientation 直接要图片数据，不经过 NSItemProvider；
//   4. 第 3 步拿不到（没授权、受限访问里没有这张、请求失败）：退回 NSItemProvider（先要数据，再要 UIImage 转 PNG）。
// 全都失败时的提示里带上每一步的 domain / code，并告诉用户两条出路
struct IKPhotoError: LocalizedError {
    var step: String
    var underlying: NSError?
    var errorDescription: String? {
        guard let e = underlying else { return "\(step)失败" }
        return "\(step)失败（\(e.domain) \(e.code)：\(e.localizedDescription)）"
    }
}

// 两种方式都没读到图片
struct IKPhotoPickFailure: LocalizedError {
    var library: String    // 直接向照片库要数据这一步为什么没成
    var provider: String   // 选择器给的 NSItemProvider 这一步为什么没成
    var errorDescription: String? {
        let app = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String) ?? "灵动岛"
        return "\(library)；\(provider)。可以到“系统设置 → \(app) → 照片”里允许访问照片后重试，或者改用“从文件选择”。"
    }
}

enum IKPhotoLibraryAccess {
    // Info.plist 里没有 NSPhotoLibraryUsageDescription 时，调用授权接口会被系统直接终止进程，这种情况下不去碰照片库
    static var declared: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSPhotoLibraryUsageDescription") != nil
    }

    static func describe(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "可访问全部照片"
        case .limited: return "只能访问选中的部分照片"
        case .denied: return "已拒绝"
        case .restricted: return "被系统限制"
        case .notDetermined: return "还没有选择"
        @unknown default: return "未知状态 \(status.rawValue)"
        }
    }

    // 申请读写权限。还没问过时系统会弹出授权框，问过了直接返回当前状态。回调在主线程
    static func request(_ done: @escaping (PHAuthorizationStatus) -> Void) {
        guard declared else { done(.denied); return }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async { done(status) }
        }
    }
}

// 第 3 步：按标识直接向照片库要原图数据。回调 (数据, 没拿到的原因)，可能在任意线程
func IKLoadPhotoFromLibrary(identifier: String?, completion: @escaping (Data?, String?) -> Void) {
    guard IKPhotoLibraryAccess.declared else {
        completion(nil, "Info.plist 里没有照片用途说明，没有直接读照片库")
        return
    }
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else {
        completion(nil, "没有照片访问权限（\(IKPhotoLibraryAccess.describe(status))）")
        return
    }
    guard let identifier = identifier, !identifier.isEmpty else {
        completion(nil, "选择器没有给出照片标识")
        return
    }
    guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).firstObject else {
        completion(nil, status == .limited ? "这张照片不在允许访问的那部分照片里" : "照片库里找不到这张照片")
        return
    }
    let options = PHImageRequestOptions()
    options.isNetworkAccessAllowed = true       // 只存在 iCloud 里的照片先下载
    options.deliveryMode = .highQualityFormat   // 只回调一次，给最终结果
    options.version = .current                  // 用户编辑过的照片取编辑后的样子
    PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, _, _, info in
        if let data = data, !data.isEmpty { completion(data, nil); return }
        let error = info?[PHImageErrorKey] as? NSError
        let cancelled = (info?[PHImageCancelledKey] as? NSNumber)?.boolValue ?? false
        let reason = IKPhotoError(step: "向照片库读取原图", underlying: error).errorDescription ?? "向照片库读取原图失败"
        completion(nil, cancelled ? reason + "，请求被取消" : reason)
    }
}

// 第 4 步（备用）：选择器给的 NSItemProvider。先要图片数据，不行再要 UIImage 对象转 PNG
func IKLoadImageData(from provider: NSItemProvider, completion: @escaping (Result<Data, Error>) -> Void) {
    let type = provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: .image) == true } ?? UTType.image.identifier
    provider.loadDataRepresentation(forTypeIdentifier: type) { data, error in
        if let data = data, !data.isEmpty { completion(.success(data)); return }
        let first = error as NSError?
        guard provider.canLoadObject(ofClass: UIImage.self) else {
            completion(.failure(IKPhotoError(step: "读取图片数据", underlying: first)))
            return
        }
        provider.loadObject(ofClass: UIImage.self) { object, error2 in
            if let image = object as? UIImage, let png = image.pngData(), !png.isEmpty {
                completion(.success(png))
            } else {
                completion(.failure(IKPhotoError(step: "读取图片数据和图片对象", underlying: (error2 as NSError?) ?? first)))
            }
        }
    }
}

// 读出相册里选中的那张照片：先第 3 步，不行再第 4 步。completion 可能在任意线程
func IKLoadPickedPhoto(_ result: PHPickerResult, completion: @escaping (Result<Data, Error>) -> Void) {
    IKLoadPhotoFromLibrary(identifier: result.assetIdentifier) { data, libraryReason in
        if let data = data { completion(.success(data)); return }
        IKLoadImageData(from: result.itemProvider) { fallback in
            switch fallback {
            case .success:
                completion(fallback)
            case .failure(let error):
                completion(.failure(IKPhotoPickFailure(library: libraryReason ?? "没有直接读到照片库里的原图",
                                                       provider: error.localizedDescription)))
            }
        }
    }
}

// 系统的照片选择器。选完立刻回调（nil 表示取消），由调用的页面收起选择器再读图，
// 这样从 iCloud 下载原图的那几秒里用户看到的是页面上的进度，而不是停住不动的选择器
@available(iOS 16.0, *)
struct IKPhotoPicker: UIViewControllerRepresentable {
    var onPick: (PHPickerResult?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        // 带上照片库，结果里才有 assetIdentifier
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 1
        // 备用的 NSItemProvider 也要原始格式（HEIC 就给 HEIC），不让选择器先转成 JPEG：少一步转码，保存时本来就会重新解码
        config.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (PHPickerResult?) -> Void
        init(onPick: @escaping (PHPickerResult?) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            onPick(results.first)
        }
    }
}

// MARK: - 验证码

@available(iOS 16.0, *)
struct BeadSettingsView: View {
    @EnvironmentObject private var store: Store
    @State private var picker: BeadPicker?

    var body: some View {
        ScrollView {
            BeadSettingsForm(picker: $picker).background(SettingsScrollMarker(route: .codes))
        }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("验证码")
            .confirmationDialog(picker?.rawValue ?? "", isPresented: Binding(get: { picker != nil },
                set: { if !$0 { picker = nil } }), titleVisibility: .visible, presenting: picker) { choice in
                ForEach(choice.choices, id: \.0) { value, label in
                    Button(label) { store.s[keyPath: choice.field] = value }
                }
                Button("取消", role: .cancel) {}
            }
    }
}

enum BeadPicker: String {
    case style = "显示样式", placement = "显示位置", stay = "停留时长", color = "显示颜色"
    var choices: [(Int, String)] {
        switch self {
        case .style:
            let styles: [(IKCodeDisplayStyle, String)] = [(.beads, "落珠"), (.reel, "拨轮滚字"), (.film, "显影"),
                                                          (.neon, "霓虹"), (.orbit, "星轨"), (.matrix, "点阵"),
                                                          (.envelope, "信封团子"), (.ghost, "水滴小幽灵"), (.lock, "滚滚小锁"),
                                                          (.rabbit, "兔耳躲猫猫"), (.ribbon, "蝴蝶结丝带"), (.bubble, "泡泡糖"), (.pennants, "云朵彩旗")]
            return styles.map { ($0.rawValue, $1) }
        case .placement: return [(IKCodePlacement.automatic.rawValue, "跟随样式"), (IKCodePlacement.belowIsland.rawValue, "岛下方"),
                                 (IKCodePlacement.topCorner.rawValue, "顶部角落")]
        case .stay: return [(5, "5 秒"), (8, "8 秒"), (12, "12 秒"), (0, "直到点按")]
        case .color: return [(0, "跟随强调色"), (1, "玻璃"), (2, "自定义")]
        }
    }
    var field: WritableKeyPath<Settings, Int> {
        switch self {
        case .style: return \.codeStyle
        case .placement: return \.codePlacement
        case .stay: return \.beadStay
        case .color: return \.beadColorMode
        }
    }
    func label(in settings: Settings) -> String {
        choices.first { $0.0 == settings[keyPath: field] }?.1 ?? ""
    }
}

@available(iOS 16.0, *)
struct BeadSettingsForm: View {
    @Binding var picker: BeadPicker?
    @EnvironmentObject private var store: Store
    @State private var preview = 0
    private let apps = ["信息", "邮件", "Gmail", "Outlook", "QQ 邮箱", "网易邮箱大师"]

    private func group<Rows: View>(_ title: String? = nil, @ViewBuilder rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let title { Text(title).font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 0, content: rows)
                .padding(.horizontal, 14).padding(.vertical, 4)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>) -> some View {
        IKChoiceRow(title, selected: value.wrappedValue) { value.wrappedValue.toggle() }
            .accessibilityRepresentation { Toggle(title, isOn: value) }
    }

    private func choiceRow(_ choice: BeadPicker) -> some View {
        Button { picker = choice } label: {
            LabeledContent(choice.rawValue) {
                Text(choice.label(in: store.s))
                Image(systemName: "chevron.up.chevron.down").font(.caption).accessibilityHidden(true)
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            group {
                toggle("显示验证码", $store.s.beadsEnabled)
                Divider()
                choiceRow(.style)
                choiceRow(.placement)
                Button {
                    preview += 1
                } label: {
                    Label("预览一次", systemImage: "play.circle").frame(minHeight: 44)
                }
                if preview > 0 {
                    BeadSample(revision: preview, settings: store.s)
                        .frame(height: 110)
                        .background { PreviewWallpaper() }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel("\(BeadPicker.style.label(in: store.s))动效示例")
                }
            }
            group("来源") {
                ForEach(Array(zip(IKBeadSourceIDs(), apps)), id: \.0) { id, name in
                    toggle(name, Binding(get: { store.s.beadSources.contains(id) }, set: { enabled in
                        if enabled { store.s.beadSources.insert(id) } else { store.s.beadSources.remove(id) }
                    }))
                }
            }
            group("外观与停留") {
                choiceRow(.stay)
                choiceRow(.color)
                if store.s.beadColorMode == 2 { IKSettingsColor("自定义颜色", color: \.beadColor) }
            }
            group("交互与隐私") {
                toggle("录屏时隐藏", $store.s.beadHideCaptured)
                toggle("触感反馈", $store.s.beadHaptics)
            }
            Text("轻点号码或向上轻扫，可提前收回。").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(16)
        .onChange(of: store.s.codeStyle) { _ in if preview == 0 { preview = 1 } }
        .onChange(of: store.s.codePlacement) { _ in if preview == 0 { preview = 1 } }
    }
}

@available(iOS 16.0, *)
struct BeadSample: UIViewRepresentable {
    var revision: Int
    var settings: Settings

    final class Stage: UIView {
        let island = UIView()
        var beads: IKCodeBeadsView?
        var revision = 0
        var codeStyle = -1
        var placement = -1
        override func layoutSubviews() {
            super.layoutSubviews()
            island.frame = CGRect(x: (bounds.width - 88) / 2, y: 7, width: 88, height: 24)
            island.layer.cornerRadius = 12
            beads?.frame = bounds
            beads?.islandBottom = island.frame.maxY
            beads?.occupiedIsland = island.frame
        }
    }
    func makeUIView(context: Context) -> Stage {
        let stage = Stage()
        stage.island.isUserInteractionEnabled = false
        stage.island.backgroundColor = .black
        stage.addSubview(stage.island)
        return stage
    }
    func updateUIView(_ stage: Stage, context: Context) {
        play(in: stage)
    }
    func play(in stage: Stage) {
        guard stage.revision != revision || stage.codeStyle != settings.codeStyle || stage.placement != settings.codePlacement else { return }
        stage.revision = revision
        stage.codeStyle = settings.codeStyle
        stage.placement = settings.codePlacement
        stage.beads?.clear()
        let tint = settings.beadColorMode == 1 ? UIColor(white: 0.83, alpha: 1) :
            UIColor(Color(hex: settings.beadColorMode == 2 ? settings.beadColor : settings.accent))
        guard let beads = IKCodeBeadsView(code: "048210", tint: tint, classic: !settings.liquidGlass,
                                          duration: Double(settings.beadStay), reduceMotion: UIAccessibility.isReduceMotionEnabled,
                                          style: IKCodeDisplayStyle(rawValue: settings.codeStyle) ?? .beads) else { return }
        stage.beads = beads
        beads.placement = IKCodePlacementForValue(settings.codePlacement)
        stage.addSubview(beads)
        stage.setNeedsLayout()
        stage.layoutIfNeeded()
        beads.hapticsOnTap = settings.beadHaptics
        beads.onEnd = { [weak stage] in stage?.beads = nil }
        beads.start()
    }
    static func dismantleUIView(_ stage: Stage, coordinator: ()) { stage.beads?.clear() }
}

// MARK: - 应用通知

@available(iOS 16.0, *)
struct NotifyView: View {
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var searching: Bool
    @EnvironmentObject var store: Store
    @State private var list = NotificationAppList()
    @State private var retry = 0
    @State private var pendingDisable: Set<String>?
    @State private var query = ""
    // 已经自定义了通知图标或会话头像的应用（包名小写），列表里标出来
    @State private var customized: Set<String> = []

    private var shown: [AppInfo] {
        query.isEmpty ? list.apps : list.apps.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        List {
            Section {
                IKSettingsToggle("在灵动岛显示通知", isOn: $store.s.notif)
                    .background(SettingsScrollMarker(route: .notifications))
            } footer: {
                Text("选中的应用来通知时由灵动岛弹出。竖屏时轻点通知打开应用，向上轻扫收起。通知交付好友图片时可在岛上显示。如果微信或抖音只显示应用图标，可在系统设置 → 通知里开启该应用的“横幅”，查看系统展示的头像。")
            }

            CapsuleLayoutSection(styles: [.notification])

            Section {
                IKSettingsChoice("停留时长", selection: $store.s.notifDuration, [("3 秒", 3.0), ("5 秒", 5.0), ("8 秒", 8.0)], menu: true)
                IKSettingsColor("标题和应用名颜色", color: \.notifTitleColor)
                IKSettingsColor("正文颜色", color: \.notifMessageColor)
                IKSettingsToggle("横屏时消息飞过屏幕", isOn: $store.s.landscapeFly)
                if store.s.landscapeFly {
                    IKSettingsChoice("飞过时的动画", selection: $store.s.landscapeFlyStyle, [("彗星", 1), ("纸飞机", 2), ("跳跳", 3), ("声波", 5), ("每条随机", 4), ("简洁", 0)], menu: true)
                    SliderRow(title: "横幅不透明度", value: $store.s.landscapeFlyOpacity,
                              range: 0...100, step: 5, unit: "%")
                    if store.s.liquidGlass {
                        SliderRow(title: "横幅玻璃底色", value: $store.s.landscapeGlassTintPercent,
                                  range: 0...60, step: 1, format: "%.0f", unit: "%")
                    }
                    IKFlyPreview(style: store.s.landscapeFlyStyle, opacity: store.s.landscapeFlyOpacity, liquidGlass: store.s.liquidGlass,
                                 glassTintPercent: store.s.landscapeGlassTintPercent,
                                 titleColor: UIColor(Color(hex: store.s.notifTitleColor)),
                                 messageColor: UIColor(Color(hex: store.s.notifMessageColor)))
                        .frame(height: 62)
                        .background { PreviewWallpaper() }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(PreviewWallpaper())
                }
            } header: {
                Text("显示")
            } footer: {
                Text("横屏消息从右向左飞过，点按和滑动仍交给当前应用。设为点按收回的验证码在横屏时会于 8 秒后收回。横幅不透明度为 0% 时整条消息不可见。若仍弹出系统横幅，请在系统设置的「通知」中关闭对应 App 的「横幅」，保留「通知中心」。")
            }

            Section {
                let selected = Set(store.s.notifApps)
                let installed = Set(list.apps.map(\.id))
                let enabledCount = installed.intersection(selected).count
                LabeledContent {
                    Menu {
                        Section("对全部 \(installed.count) 个应用生效") {
                            Button { store.setNotifications(true, for: installed) } label: {
                                Label("全部启用", systemImage: "checkmark.circle")
                            }.disabled(list.phase != .ready || enabledCount == installed.count)
                            Button(role: .destructive) { pendingDisable = installed.intersection(selected) } label: {
                                Label("全部停用", systemImage: "minus.circle")
                            }.disabled(list.phase != .ready || enabledCount == 0)
                        }
                    } label: {
                        Label("批量选择", systemImage: "checklist")
                            .font(.subheadline.weight(.medium))
                            .frame(minHeight: 44)
                    }
                    .tint(Color(uiColor: .systemBlue))
                    .disabled(list.apps.isEmpty)
                } label: {
                    Text(list.showsProgress ? "正在载入应用…" : "已启用 \(enabledCount) / \(installed.count) 个")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索应用", text: $query)
                        .focused($searching)
                        .onSubmit { searching = false }
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                    if !query.isEmpty {
                        IKActionButton("清除", compact: true) { query = "" }
                    }
                    if searching {
                        IKActionButton("取消", compact: true) { query = ""; searching = false }
                    }
                }
                if list.showsProgress {
                    HStack { Spacer(); ProgressView(); Spacer() }
                } else if list.phase == .failed {
                    LabeledContent {
                        Button("重新载入") { retry += 1 }.buttonStyle(.borderless)
                    } label: {
                        Text(list.apps.isEmpty ? "没有读到应用列表" : "刷新失败，显示上次的列表")
                            .foregroundStyle(.secondary)
                    }
                } else if shown.isEmpty {
                    Text("没有匹配的应用").foregroundStyle(.secondary)
                }
                ForEach(shown) { app in
                    HStack(spacing: 12) {
                        NavigationLink(value: SettingsRoute.app(app.id)) {
                            HStack(spacing: 12) {
                                IKAppIcon(image: app.icon, size: 32)
                                Text(app.name)
                                Spacer(minLength: 4)
                                if customized.contains(app.id.lowercased()) {
                                    Text("已自定义图标").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        IKSettingsToggle(app.name, isOn: store.notifEnabled(app.id), compact: true)
                    }
                }
            } header: {
                Text("通知应用")
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("应用通知")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("停用所选的 \(pendingDisable?.count ?? 0) 个应用的通知？", isPresented: Binding(
            get: { pendingDisable != nil },
            set: { if !$0 { pendingDisable = nil } }
        ), titleVisibility: .visible, presenting: pendingDisable) { ids in
            Button("全部停用", role: .destructive) {
                store.setNotifications(false, for: ids.intersection(list.apps.map(\.id)))
            }
            Button("取消", role: .cancel) {}
        }
        .task(id: scenePhase == .active ? retry : nil) {
            guard scenePhase == .active else { return }
            list.phase = .loading
            let cached = store.cachedNotificationApps
            let result = await Task.detached(priority: .utility) {
                (cached ?? AppList.load(), Set(IKLocalAvatar.shared().bindings().compactMap { $0["bundleID"]?.lowercased() }))
            }.value
            guard !Task.isCancelled else { return }
            if !result.0.isEmpty { store.cachedNotificationApps = result.0 }
            list.finish(result.0)
            customized = result.1
        }
    }
}

@available(iOS 16.0, *)
private struct NotificationAppDestination: View {
    let id: String
    @EnvironmentObject private var store: Store
    @Environment(\.scenePhase) private var phase
    @State private var app: AppInfo?
    @State private var status = NotificationAppList.Phase.loading
    @State private var retry = 0

    var body: some View {
        Group {
            if let app {
                IKAppDetailView(app: app)
            } else if status == .failed {
                VStack {
                    Text("没有读到应用列表")
                    Button("重新载入") { retry += 1 }
                }
            } else if status == .ready {
                Text("此应用已不在通知应用列表中。")
            } else {
                ProgressView("正在载入应用…")
            }
        }
        .task(id: phase == .active ? retry : nil) {
            guard phase == .active else { return }
            let apps: [AppInfo]
            if let cached = store.cachedNotificationApps { apps = cached }
            else {
                apps = await Task.detached(priority: .utility) { AppList.load() }.value
                guard !Task.isCancelled else { return }
                if !apps.isEmpty { store.cachedNotificationApps = apps }
            }
            status = apps.isEmpty ? .failed : .ready
            if !apps.isEmpty { app = apps.first { $0.id == id } }
        }
    }
}

// 应用详情：任何应用都可以换通知图标、按会话（通知标题）设置头像；微信多一个“自动获取发送者头像”开关。
// 图片由 IKLocalAvatar 保存（title 传 nil 是应用级图标），悬浮进程弹通知时按同样的规则取
@available(iOS 16.0, *)
struct IKAppDetailView: View {
    let app: AppInfo
    @EnvironmentObject var store: Store

    private enum Scope { case icon, session }
    private struct SessionAvatar: Identifiable {
        let title: String
        let image: UIImage?
        var id: String { title }
    }

    @State private var customIcon: UIImage?
    @State private var sessions: [SessionAvatar] = []
    @State private var sessionTitle = ""
    @State private var titlePreview: UIImage?
    @State private var pendingTitle: String?   // 正在给哪个会话选图；nil 表示应用图标
    @State private var choosingPhoto = false
    @State private var choosingFile = false
    @State private var busy = false
    @State private var scope = Scope.icon      // 状态行显示在哪一组下面
    @State private var status = ""
    @State private var statusOK = true
    @State private var detail = ""

    @State private var observedAvatarHost = ""
    private var isWeChat: Bool { app.id.lowercased() == "com.tencent.xin" }
    private var trimmedTitle: String { sessionTitle.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func image(at url: URL?) -> UIImage? {
        guard let url = url, let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    private func reload() {
        let avatar = IKLocalAvatar.shared()
        observedAvatarHost = avatar.observedDouyinHost ?? ""
        customIcon = Self.image(at: avatar.image(forBundle: app.id, title: nil))
        sessions = avatar.bindings()
            .filter { ($0["bundleID"] ?? "").caseInsensitiveCompare(app.id) == .orderedSame && !($0["title"] ?? "").isEmpty }
            .map { SessionAvatar(title: $0["title"] ?? "", image: Self.image(at: $0["path"].map { URL(fileURLWithPath: $0) })) }
        refreshTitlePreview()
    }

    // 当前输入的会话已经有头像时显示一个小预览（微信按标题绑定的旧头像也算，由 IKLocalAvatar 回退到旧文件）
    private func refreshTitlePreview() {
        let title = trimmedTitle
        titlePreview = title.isEmpty ? nil : Self.image(at: IKLocalAvatar.shared().image(forBundle: app.id, title: title))
    }

    // 图标目录归悬浮进程（root）所有时，先以 root 身份把它改回 mobile 可写，再写图片。
    // 都放在后台线程：修目录要等一个子进程，缩图和写文件也不该卡住界面
    private static func write(_ work: @escaping () -> IKAvatarSaveResult) async -> (IKAvatarSaveResult, Bool) {
        await Task.detached { () -> (IKAvatarSaveResult, Bool) in
            let writable = IKEnsureDataDirectoryWritable()
            return (work(), writable)
        }.value
    }

    private func begin(_ which: Scope, title: String?) {
        scope = which
        pendingTitle = title
        status = ""
        detail = ""
    }

    private func finish(_ outcome: (IKAvatarSaveResult, Bool), success: String) {
        let (result, writable) = outcome
        busy = false
        statusOK = result.saved
        if result.saved {
            status = result.message.map { success + "。" + $0 } ?? success
        } else {
            status = (result.message ?? "保存失败")
                + (writable ? "" : "。YcLDD 数据目录仍不可写，请在首页把运行开关关掉再打开后重试。")
        }
        detail = result.detail ?? ""
        reload()
    }

    private func savedText(_ title: String?) -> String {
        title.map { "已为“\($0)”保存头像，下一条通知起生效" } ?? "已保存通知图标，下一条通知起生效"
    }

    // 弹出相册或文件选择器之前先确认本 App 的临时目录可写：系统选择器要往里拷文件，
    // 0.6.6 在真机上就是因为写不进去才报“没有储存到 tmp 的权限”和 CoreTransferable 错误 0
    private func prepare(_ which: Scope, title: String?, then present: @escaping () -> Void) {
        begin(which, title: title)
        busy = true
        Task {
            let ok = await Task.detached { IKEnsureTemporaryDirectoryWritable() }.value
            busy = false
            if !ok {
                statusOK = false
                status = "本 App 的临时目录不可写，选图可能失败；请在首页把运行开关关掉再打开后重试。"
            }
            present()
        }
    }

    private func pickPhoto(_ which: Scope, title: String?) {
        prepare(which, title: title) {
            // 先申请照片权限：有权限才能直接向照片库要原图。没给权限也照样弹出选择器（它本身不需要权限），读图时走备用方式
            IKPhotoLibraryAccess.request { _ in choosingPhoto = true }
        }
    }

    private func pickFile(_ which: Scope, title: String?) {
        prepare(which, title: title) { choosingFile = true }
    }

    private func photoPicked(_ result: PHPickerResult?) {
        choosingPhoto = false
        guard let result = result else { return } // 取消
        let title = pendingTitle, bundle = app.id
        busy = true
        IKLoadPickedPhoto(result) { loaded in
            DispatchQueue.main.async {
                switch loaded {
                case .success(let data):
                    Task {
                        let outcome = await Self.write { IKLocalAvatar.shared().saveImageData(data, bundle: bundle, title: title) }
                        finish(outcome, success: savedText(title))
                    }
                case .failure(let error):
                    busy = false
                    statusOK = false
                    status = "读取照片失败：\(error.localizedDescription)"
                    detail = ""
                }
            }
        }
    }

    private func remove(_ which: Scope, title: String?) {
        begin(which, title: title)
        busy = true
        let bundle = app.id
        Task {
            let outcome = await Self.write { IKLocalAvatar.shared().removeImage(bundle: bundle, title: title) }
            finish(outcome, success: title.map { "已移除“\($0)”的头像" } ?? "已移除自定义图标，恢复成应用自己的图标")
        }
    }

    // 状态行 + 一行自证信息，显示在刚操作过的那一组里
    @ViewBuilder private func statusRows(_ which: Scope) -> some View {
        if scope == which {
            if busy {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在处理…").foregroundStyle(.secondary)
                }
            }
            if !status.isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: statusOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(statusOK ? .green : .orange)
                        .accessibilityHidden(true)
                    Text(status).font(.footnote)
                }
            }
            // 自证信息：来源格式和尺寸、解码路径、存下来的亮度和不透明比例。头像显示发黑时把这一行截图发回来
            if !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func pickButtons(_ which: Scope, title: String?) -> some View {
        HStack(spacing: 10) {
            IKActionButton("从相册选择", systemImage: "photo.on.rectangle", kind: .primary) { pickPhoto(which, title: title) }
            IKActionButton("从文件选择", systemImage: "folder") { pickFile(which, title: title) }
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    IKAppIcon(image: app.icon, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.title3.weight(.semibold))
                        Text(app.id).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .padding(.vertical, 4)
                .background(SettingsScrollMarker(route: .app(app.id)))
                IKSettingsToggle("在灵动岛显示它的通知", isOn: store.notifEnabled(app.id))
            } footer: {
                if !store.s.notif { Text("“应用通知”的总开关现在是关的，打开后这里的选择才起作用。") }
            }

            if isWeChat {
                Section {
                    IKSettingsToggle("自动获取发送者头像", isOn: $store.s.wechatAutoAvatar)
                    IKSettingsToggle("从微信头像链接读取", isOn: $store.s.wechatLinkedAvatar)
                        .disabled(!store.s.wechatAutoAvatar)
                    IKSettingsToggle("读取企业微信联系人图片", isOn: $store.s.wechatWorkLinkedAvatar)
                        .disabled(!store.s.wechatAutoAvatar)
                } footer: {
                    Text("微信头像来自 wx.qlogo.cn，企业微信联系人图片来自 wework.qpic.cn。启用对应开关后才读取通知里的图片链接。图片服务器可见你的 IP 和请求时间，可能据此推断收到消息的时间。请求不带 Cookie。你设置的会话头像优先。")
                }
            } else if app.id.lowercased() == "com.ss.iphone.ugc.aweme" {
                Section("抖音头像链接") {
                    if !store.s.douyinAvatarHost.isEmpty {
                        Text("已允许 · " + store.s.douyinAvatarHost)
                        IKActionButton("停止联网读取头像") { store.s.douyinAvatarHost = "" }
                    }
                    if !observedAvatarHost.isEmpty && observedAvatarHost != store.s.douyinAvatarHost {
                        IKActionButton("允许从 " + observedAvatarHost + " 读取头像") {
                            store.s.douyinAvatarHost = observedAvatarHost
                        }
                    } else if observedAvatarHost.isEmpty {
                        Text("收到带头像链接的抖音通知后，可在这里选择图片域名。")
                    }
                    IKActionButton("刷新图片域名") { reload() }
                    Text("仅向你选择的域名请求头像。图片服务器可见你的 IP 和请求时间，可能据此推断收到消息的时间。请求不带 Cookie。").font(.footnote)
                }
            }

            Section {
                LabeledContent {
                    IKAppIcon(image: customIcon ?? app.icon, size: 44)
                } label: {
                    Text("当前图标")
                    Text(customIcon == nil ? "应用自己的图标" : "自定义")
                }
                VStack(spacing: 10) {
                    pickButtons(.icon, title: nil)
                    if customIcon != nil {
                        IKActionButton("移除", systemImage: "trash", kind: .destructive) { remove(.icon, title: nil) }
                    }
                }
                .padding(.vertical, 4)
                .disabled(busy)
                statusRows(.icon)
            } header: {
                Text("自定义通知图标")
            } footer: {
                Text("这个应用的所有通知都换成这张图；没有设置时显示应用自己的图标。")
            }

            Section {
                TextField("通知标题（会话名）", text: $sessionTitle)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onChange(of: sessionTitle) { _ in
                        if scope == .session { status = ""; detail = "" }
                        refreshTitlePreview()
                    }
                if let preview = titlePreview {
                    HStack(spacing: 10) {
                        IKAppIcon(image: preview, size: 36, round: true)
                        Text("这个会话已设置头像").font(.footnote).foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        IKActionButton("移除", kind: .destructive, compact: true) { remove(.session, title: trimmedTitle) }
                    }
                    .disabled(busy)
                }
                pickButtons(.session, title: trimmedTitle)
                    .padding(.vertical, 4)
                    .disabled(trimmedTitle.isEmpty || busy)
                statusRows(.session)
                ForEach(sessions) { item in
                    HStack(spacing: 10) {
                        IKAppIcon(image: item.image, size: 36, round: true)
                        Text(item.title)
                        Spacer(minLength: 8)
                        IKActionButton("删除", systemImage: "trash", kind: .destructive, compact: true) {
                            remove(.session, title: item.title)
                        }
                    }
                    .disabled(busy)
                }
            } header: {
                Text("按会话设置头像")
            } footer: {
                Text("先填通知上显示的标题（会话名或联系人名），再选图。通知标题和它完全一样时用这张头像，优先于上面的应用图标；同名会话共用一张。下一条通知起生效。")
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { reload() }
        .sheet(isPresented: $choosingPhoto) {
            IKPhotoPicker { result in photoPicked(result) }
                .ignoresSafeArea()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.image]) { result in
            do {
                let url = try result.get()
                let title = pendingTitle, bundle = app.id
                busy = true
                Task {
                    // 先整个读进内存再解码（见 IKLocalAvatar），读取期间保持安全作用域
                    let outcome = await Self.write {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return IKLocalAvatar.shared().saveImage(at: url, bundle: bundle, title: title)
                    }
                    finish(outcome, success: savedText(title))
                }
            } catch {
                if (error as NSError).code != NSUserCancelledError {
                    statusOK = false
                    status = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 歌词

// 播放诊断导出的位置：和 island.log、notif.log 在同一个目录，用 Filza 等文件管理器能直接取到
private let IKPlaybackReportPath = URL(fileURLWithPath: IKAppDataDirectory()).appendingPathComponent("playback-report.txt").path

// 从最上层的界面弹出系统分享面板。分享的是文字本身，不是文件：
// 这个无沙盒的巨魔 App 写不进系统给的临时目录，文件导出面板（fileExporter）会因此失败
@MainActor private func IKPresentShareSheet(text: String) {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    var window: UIWindow? = windows.first(where: { $0.isKeyWindow }) ?? windows.first
    if window == nil, let fallback = UIApplication.shared.delegate?.window { window = fallback }
    guard var top = window?.rootViewController else { return }
    while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
    let sheet = UIActivityViewController(activityItems: [text], applicationActivities: nil)
    if let popover = sheet.popoverPresentationController {
        popover.sourceView = top.view
        popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
    }
    top.present(sheet, animated: true)
}

@available(iOS 16.0, *)
struct LyricView: View {
    @EnvironmentObject private var navigation: SettingsNavigation
    @EnvironmentObject var store: Store
    @Environment(\.scenePhase) private var scenePhase
    @State private var choosingLyrics = false
    @State private var target: [AnyHashable: Any] = [:]
    @State private var lyricStatus = ""
    @State private var queryingTrack = false
    @State private var exportingReport = false
    @State private var selectingSamples = false
    @State private var sampleReport: String?
    @State private var pluginStatus: [String] = []
    @State private var refreshingSource = false

    // 生成诊断文本 → 写到数据目录 → 复制到剪贴板 → 弹出分享面板。
    // 写文件失败时照样复制和分享，状态行写明没保存成的原因
    private func exportReport() {
        let sample = sampleReport
        let settingsHistory = navigation.lifecycleReport
        exportingReport = true
        Task {
            let hudResponded = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                IKMusicCenter.requestPlaybackSnapshot { continuation.resume(returning: $0) }
            }
            let (text, failure) = await Task.detached { () -> (String, String?) in
                let history = IKMusicCenter.playbackDiagnosticReport()
                // 第一行是本 App 临时目录和数据目录的情况，自定义图标、导出失败时靠它判断是不是权限问题
                let requestStatus = hudResponded ? nil : "本次请求超时，下方为已保存的历史记录。需要当前快照时，请在首页确认悬浮窗已启动后再导出。"
                let text = [IKAppStorageDiagnostic(), requestStatus, history, settingsHistory, sample].compactMap { $0 }.joined(separator: "\n")
                guard IKEnsureDataDirectoryWritable() else {
                    return (text, "YcLDD 数据目录不可写，请在首页把运行开关关掉再打开后重试")
                }
                do {
                    try text.write(toFile: IKPlaybackReportPath, atomically: true, encoding: .utf8)
                    return (text, nil)
                } catch {
                    return (text, error.localizedDescription)
                }
            }.value
            exportingReport = false
            UIPasteboard.general.string = text
            if let failure = failure {
                lyricStatus = "诊断已复制到剪贴板，但没能保存成文件：\(failure)"
            } else {
                lyricStatus = "诊断已保存到 \(IKPlaybackReportPath)，并已复制到剪贴板。"
            }
            IKPresentShareSheet(text: text)
        }
    }

    // 按钮操作之前先问一次当前歌曲。问不到时在状态行说明原因；
    // 问到了，歌名和数据来源显示在“当前歌曲的数据来源”一行，再执行 action
    private func currentTrack(_ action: @escaping ([AnyHashable: Any]) -> Void) {
        queryingTrack = true
        IKMusicCenter.importTarget { track in
            queryingTrack = false
            guard let track = track else {
                lyricStatus = "请打开悬浮窗或播放器联动，再在 QQ 音乐或网易云音乐播放歌曲"
                target = [:]
                return
            }
            target = track
            lyricStatus = ""
            action(track)
        }
    }

    @MainActor
    private func refreshSource() async {
        guard !refreshingSource, !choosingLyrics, !queryingTrack else { return }
        refreshingSource = true
        defer { refreshingSource = false }
        let status = await Task.detached { IKMusicCenter.playerPluginStatus() }.value
        guard !Task.isCancelled, !choosingLyrics, !queryingTrack else { return }
        pluginStatus = status ?? []
        let track: [AnyHashable: Any]? = await withCheckedContinuation { continuation in
            IKMusicCenter.importTarget { continuation.resume(returning: $0) }
        }
        guard !Task.isCancelled, !choosingLyrics, !queryingTrack else { return }
        target = track ?? [:]
    }

    private var sourceMode: String? { target["mode"] as? String }

    private var styleNote: String {
        switch store.s.defaultMusicView {
        case 1: return "紧凑态：只显示封面和音柱。"
        case 2: return "悬挂歌词：胶囊只比系统岛高一点，左边专辑封面（开着“封面转动”时是会转的唱片）、右边音柱，开孔正下方一行居中的小字歌词。"
        default: return "歌词态：展开的胶囊里显示封面和歌词，双行时也显示歌名和歌手。"
        }
    }

    var body: some View {
        Form {
            Section {
                IslandPreview(mode: .music, s: store.s)
                    .ikStageRow()
                    .background(SettingsScrollMarker(route: .lyrics))
                IKSettingsToggle("显示歌词", isOn: $store.s.lyric)
            }

            Section {
                IKSettingsChoice("默认播放样式", selection: $store.s.defaultMusicView, [("歌词态", 0), ("悬挂歌词", 2), ("紧凑态", 1)])
                .disabled(!store.s.lyric)
            } header: {
                Text("默认播放样式")
            } footer: {
                Text(styleNote + "\n播放时点按岛，按“歌词态 → 悬挂歌词 → 紧凑态”循环切换；长按反向循环。")
            }

            CapsuleLayoutSection(styles: [.lyric, .hang, .compact])
            networkSection
            layoutSection
            effectSection
            colorSection
            sourceSection
            fileSection
        }
        .navigationTitle("歌词")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await refreshSource()
                do { try await Task.sleep(nanoseconds: 3_000_000_000) }
                catch { return }
            }
        }
        .fileImporter(isPresented: $choosingLyrics, allowedContentTypes: selectingSamples ? [.folder] : [.data]) { result in
            do {
                let url = try result.get()
                let selectedTrack = target
                let inspecting = selectingSamples
                queryingTrack = true
                Task {
                    let message: String? = await Task.detached {
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        if inspecting { return IKMusicCenter.sampleReport(at: url) }
                        // 只在 Timelines 保存文件引用，歌词在打开原文件时读取。
                        _ = IKEnsureDataDirectoryWritable()
                        return IKMusicCenter.importLyrics(at: url, target: selectedTrack)
                    }.value
                    queryingTrack = false
                    if inspecting {
                        sampleReport = message
                        lyricStatus = message == nil ? "样本文件夹无法读取" : "样本已检查，请在离开本页前点“导出播放诊断”保存结果。"
                    } else if let message = message {
                        lyricStatus = message
                    } else {
                        target = selectedTrack
                        target["mode"] = "已绑定本地时间轴"
                        lyricStatus = "已绑定到《\(selectedTrack["title"] as? String ?? "")》"
                    }
                }
            } catch {
                if (error as NSError).code != NSUserCancelledError { lyricStatus = error.localizedDescription }
            }
        }
    }

    // 行数和文字位置
    @ViewBuilder private var layoutSection: some View {
        Section {
            IKSettingsChoice("行数", selection: $store.s.lyricLines, [("单行", 1), ("双行", 2)])
            IKSettingsToggle("上方显示已唱歌词", isOn: $store.s.showPastLyrics)
        } header: {
            Text("行数")
        } footer: {
            Text("双行会显示歌名和歌手。拉高胶囊后，在播句居中。歌词区只够两行时，显示本句和下一句。")
        }

        Section {
            IKSettingsChoice("文字位置", selection: $store.s.lyricAlignment, [("靠左", 0), ("居中", 1), ("靠右", 2), ("自定义", 3)])
            if store.s.lyricAlignment == 3 {
                SliderRow(title: "左右位置", value: $store.s.lyricOffsetX, range: -100...100, step: 1)
                SliderRow(title: "上下位置", value: $store.s.lyricOffsetY, range: -10...10, step: 0.5, format: "%.1f")
                IKResetButton(title: "回到正中", scope: .lyricPosition)
                    .padding(.vertical, 4)
            }
        } header: {
            Text("文字位置")
        } footer: {
            Text(store.s.lyricAlignment == 3
                 ? "左右位置 0 是胶囊正中，正数向右；上下位置正数向下。悬浮窗运行且正在放歌时，拖动滑块会直接在屏幕顶部看到效果。文字不会压到封面、音柱和胶囊边缘，到边后就停住。"
                 : "居中按整个胶囊的中线对齐，和屏幕中线一致；左边的封面挡住时会往右让开。比胶囊宽的歌词总是从第一个字开始滚动。")
        }
    }

    // 动效和字号
    private var effectSection: some View {
        Section {
            IKSettingsChoice("动效", selection: $store.s.lyricEffect, [("逐字填色", 1), ("淡入", 2), ("无", 0)])
            IKSettingsChoice("歌词字体", selection: $store.s.lyricFontStyle,
                             [("系统", 0), ("细体", 1), ("粗黑", 2), ("描边", 3)], menu: true)
            SliderRow(title: "字号", value: $store.s.lyricFontSize, range: 13...18, step: 1)
            SliderRow(title: "时间微调", value: $store.s.lyricShift, range: -2...2, step: 0.1, format: "%+.1f", unit: " 秒")
        } header: {
            Text("动效与字号")
        } footer: {
            Text("有字时间时按字填色，有句时间时整句匀速填色。只有当前句时按换句节奏估算进度。长歌词跟着进度向左滚动。\n时间微调适用于带时间轴的歌词。歌词慢了调正值，快了调负值，播放或暂停时都会立即更新。")
        }
    }

    private var colorSection: some View {
        Section {
            ColorModeRow(title: "歌词颜色", mode: $store.s.lyricColorMode, color: \.lyricColor)
            ColorModeRow(title: "在播未唱底色", mode: $store.s.lyricBaseColorMode, color: \.lyricBaseColor, defaultTitle: "主题默认")
            ColorModeRow(title: "歌名颜色", mode: $store.s.titleColorMode, color: \.titleColor, defaultTitle: "默认（白色）")
            ColorModeRow(title: "歌手颜色", mode: $store.s.artistColorMode, color: \.artistColor)
        } header: {
            Text("颜色")
        } footer: {
            Text("当前句从未唱底色逐渐变为歌词颜色。下方按顺序显示接下来要唱的歌词，间奏提前显示下一句。")
        }
    }

    // 当前歌曲用的是哪一种歌词数据，以及 QQ 音乐 / 网易云原生同步的说明
    private var sourceSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("当前歌曲的数据来源").font(.subheadline).foregroundStyle(.secondary)
                Text(sourceMode ?? "没有读到正在播放的歌曲")
                if let title = target["title"] as? String, !title.isEmpty {
                    Text("《\(title)》").font(.footnote).foregroundStyle(.secondary)
                } else if sourceMode == nil {
                    Text("请打开悬浮窗，再在 QQ 音乐或网易云音乐播放歌曲。").font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            ForEach(pluginStatus, id: \.self) { line in
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
            IKPluginDownloads()
            IKSettingsToggle("从播放器内部读取整首歌词（实验）", isOn: $store.s.hostLyrics)
                .onChange(of: store.s.hostLyrics) { on in
                    // 每次打开都换一个编号：插件因为崩溃保护自动停用过的话，看到新编号会再试一次
                    if on { store.s.hostLyricsEpoch += 1 }
                }
        } header: {
            Text("歌词来源（播放器原生同步）")
        } footer: {
            Text("在「文件 → 下载」找到 DEB。用 TrollFools 选择 QQ 音乐或网易云音乐，移除旧版联动插件后注入对应的 DEB。重新打开播放器，开启采集和外部联动。网易云音乐出现「歌词导出」浮钮表示插件已加载。播放时打开歌词页，等待匹配。\n有字词时间时逐字填色，只有句时间时按句填色。只有当前句时，按歌词出现的位置和最近换句间隔估算进度。\n内部读取开关仅用于旧版 YcLDD 适配器。手动绑定的本地歌词优先。")
        }
    }

    // 手动指定歌词文件、诊断
    private var fileSection: some View {
        Section {
            VStack(spacing: 10) {
                IKActionButton("为当前歌曲选择歌词文件", systemImage: "doc.badge.plus", kind: .primary) {
                    currentTrack { selection in
                        if selection["live"] as? Bool == true { lyricStatus = "当前是电台或直播节目，无法按录音绑定时间轴" }
                        else { selectingSamples = false; choosingLyrics = true }
                    }
                }
                .disabled(queryingTrack)
                if sourceMode?.hasPrefix("已绑定本地时间轴") == true {
                    IKActionButton("移除这首歌的绑定", systemImage: "trash", kind: .destructive) {
                        let selectedTrack = target
                        queryingTrack = true
                        Task {
                            let message: String? = await Task.detached {
                                _ = IKEnsureDataDirectoryWritable()
                                return IKMusicCenter.removeImport(for: selectedTrack)
                            }.value
                            queryingTrack = false
                            lyricStatus = message ?? "已移除本地时间轴"
                            if message == nil { target["mode"] = nil }
                        }
                    }
                    .disabled(queryingTrack)
                }
                IKActionButton(exportingReport ? "正在导出…" : "导出播放诊断", systemImage: "square.and.arrow.up") { exportReport() }
                    .disabled(exportingReport)
                IKActionButton("检查已导出的歌词样本文件夹", systemImage: "folder") {
                    selectingSamples = true
                    choosingLyrics = true
                }
                .disabled(queryingTrack)
            }
            .padding(.vertical, 4)
            if !lyricStatus.isEmpty {
                Text(lyricStatus).font(.footnote).textSelection(.enabled)
            }
        } header: {
            Text("歌词文件与诊断")
        } footer: {
            Text("歌词文件支持带时间标签的 LRC 和明文 QRC、YRC，绑定后只对这一首歌生效。想换歌词版本时用它。")
        }
    }

    // 联网匹配：可选，默认关
    private var networkSection: some View {
        Section {
            IKSettingsToggle("缺少本机歌词时联网补全", isOn: $store.s.netLyrics)
                .onChange(of: store.s.netLyrics) { _ in
                    Task { await refreshSource() }
                }
            if store.s.netLyrics {
                IKSettingsToggle("只有当前句时也查询后续歌词", isOn: $store.s.netUpcomingLyrics)
            }
        } header: {
            Text("歌词联动来源")
        } footer: {
            Text("联网补全会用歌名和可用的歌手名查询 QQ 音乐或网易云。已有本机当前句时，只有打开后续歌词查询才会为它发起请求。时间轴与当前播放位置的原文对上后才显示后续句。")
        }
    }
}

// MARK: - 封面与进度

@available(iOS 16.0, *)
struct CoverView: View {
    @EnvironmentObject var store: Store
    var body: some View {
        Form {
            Section {
                IslandPreview(mode: .music, s: store.s)
                    .ikStageRow()
                    .background(SettingsScrollMarker(route: .cover))
                IKSettingsToggle("封面转动", isOn: $store.s.spin)
                SliderRow(title: "转一圈用时", value: $store.s.spinSeconds, range: 3...20, step: 1, unit: " 秒")
                IKSettingsToggle("暂停播放时停转", isOn: $store.s.pauseStops)
            }

            Section {
                IKSettingsToggle("播放进度环", isOn: $store.s.progressRing)
                ColorModeRow(title: "进度环颜色", mode: $store.s.ringColorMode, color: \.ringColor)
            } footer: {
                Text("进度沿胶囊边缘从顶部顺时针走，走满一圈表示这首歌播完。")
            }
        }
        .navigationTitle("封面与进度")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 外观与动画

@available(iOS 16.0, *)
private struct CapsuleLayoutSection: View {
    var styles = CapsuleStyle.allCases

    var body: some View {
        Section("胶囊位置与大小") {
            ForEach(styles, id: \.self) { style in
                IKSettingsLink(style == .notification ? "通知位置与大小" : style.title, route: .layout(style))
            }
        }
    }
}

@available(iOS 16.0, *)
private struct CapsuleLayoutEditor: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject private var hud: HUDRunStatus
    let style: CapsuleStyle
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var preview: NotificationPreviewSession
    @State private var wantsPreview = false
    let previewID: UUID
    private var livePreview: Bool {
        style == .notification && wantsPreview && scenePhase == .active && hud.state == .running
    }

    private var sampleSettings: Settings {
        var sample = store.s
        sample.notif = true
        return sample
    }

    var body: some View {
        Form {
            if style == .notification {
                Section {
                    IslandPreview(mode: .notif, s: sampleSettings).ikStageRow()
                    if hud.state == .running {
                        IKSettingsToggle("在屏幕顶部预览", isOn: $wantsPreview)
                        if preview.failed {
                            Text(wantsPreview ? "暂时无法更新顶部预览，仍可在此调整。" : "顶部预览将在几秒后自动关闭。").font(.footnote).foregroundStyle(.secondary)
                        }
                    } else if hud.state == .stopped {
                        IKActionButton(hud.switching ? "正在启动…" : "启动灵动岛并在顶部预览") {
                            wantsPreview = true
                            Task { await hud.setRunning(true) }
                        }.disabled(hud.switching)
                    } else if hud.state == .unavailable {
                        IKActionButton("重新读取灵动岛状态") { Task { await hud.refresh() } }
                    }
                } header: {
                    Text("通知预览")
                } footer: {
                    Text("页内样例的高度有限。调整到边缘时，可打开顶部预览查看实际位置。")
                }
            }
            Section {
                edge("上边", \.top)
                    .background(SettingsScrollMarker(route: .layout(style)))
                edge("下边", \.bottom)
                edge("左边", \.left)
                edge("右边", \.right)
            } header: {
                Text("四边范围")
            } footer: {
                Text("正值将该边向外扩，负值向内收。到达屏幕边缘、内容最小尺寸或覆盖模式的系统岛边界时会停住。")
            }
            Section("整体位置") {
                SliderRow(title: "左右移动", value: store.adjustment(for: style, field: \.x), range: -120...120, step: 1, format: "%.0f", unit: " pt")
                SliderRow(title: "上下移动", value: store.adjustment(for: style, field: \.y), range: -120...120, step: 1, format: "%.0f", unit: " pt")
            }
            IKResetButton(title: "还原位置与大小", scope: .capsule(style))
        }
        .onAppear {
            if style == .notification { NotificationEditorTrace.shared.begin(previewID, stage: "editor.appear") }
        }
        .task(id: scenePhase) {
            guard style == .notification else { return }
            NotificationEditorTrace.shared.record("hud.status.task", id: previewID)
            await hud.refresh(for: scenePhase)
            if !Task.isCancelled { NotificationEditorTrace.shared.record("hud.status.done", id: previewID) }
        }
        .task(id: livePreview) {
            guard style == .notification, !Task.isCancelled else { return }
            NotificationEditorTrace.shared.record("preview.task", id: previewID)
            guard livePreview else { preview.stop(previewID); return }
            preview.start(previewID)
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                if !Task.isCancelled { preview.renew(previewID) }
            }
        }
        .onDisappear {
            if style == .notification {
                preview.stop(previewID)
                NotificationEditorTrace.shared.end(previewID)
            }
        }
        .navigationTitle(style == .notification ? "通知位置与大小" : style.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func edge(_ title: String, _ field: WritableKeyPath<CapsuleAdjustment, Double>) -> some View {
        SliderRow(title: title, value: store.adjustment(for: style, field: field), range: -80...80, step: 1, format: "%.1f", unit: " pt")
    }
}

@available(iOS 16.0, *)
struct AppearanceView: View {
    @EnvironmentObject var store: Store
    @State private var demoTick = 0
    @State private var calibrating = false

    private let styles: [(Int, String, String)] = [
        (0, "回弹下落", "从岛里落下，轻微回弹"),
        (1, "柔和滑入", "从岛里平滑滑出，不回弹"),
        (2, "淡入", "原地淡入淡出"),
        (3, "缩放弹出", "原地由小变大"),
        (4, "果冻", "下落后明显晃动几下"),
    ]
    private let renew = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    // 悬浮进程换层级要先向 SpringBoard 注销窗口再重新登记。系统里有注销接口时它自己就能即时完成；
    // 没有的话（目前见过的 iOS 14.2、16.6、18.7 都有）由这里把悬浮进程重启一遍，效果一样只是慢一点
    private let liveLevel: Bool = (NSClassFromString("SBSAccessibilityWindowHostingController") as? NSObject.Type)?
        .instancesRespond(to: NSSelectorFromString("unregisterWindowWithContextID:")) ?? false

    private func restartHUD() {
        guard IsHUDEnabled() else { return }
        SetHUDEnabled(false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { SetHUDEnabled(true) }
    }

    private func setCalibrating(_ on: Bool) {
        calibrating = on
        store.setCalibrating(on)
    }

    private enum GlassAdjustment: String, CaseIterable {
        case tint = "底色深浅", thickness = "玻璃厚度", index = "折射率"
        case strength = "折射强度", width = "边缘宽度", dispersion = "色散强度"
    }
    @State private var glassAdjustment = GlassAdjustment.thickness

    private func opticalSlider(_ title: String, _ field: WritableKeyPath<IKGlassOptics, CGFloat>,
                               step: Double, format: String, unit: String) -> some View {
        let value = Binding(get: { Double(store.s.glassOptics[keyPath: field]) },
                            set: { store.s.glassOptics[keyPath: field] = CGFloat($0) })
        let range = Double(IKMinimumGlassOptics()[keyPath: field])...Double(IKMaximumGlassOptics()[keyPath: field])
        return SliderRow(title: title, value: value, range: range, step: step, format: format, unit: unit)
    }

    var body: some View {
        Form {
            Section("灵动岛主题") {
                IKSettingsChoice("主题", selection: $store.s.liquidGlass, [("经典黑", false), ("液态玻璃", true)])
                    .background(SettingsScrollMarker(route: .appearance))
                if store.s.liquidGlass {
                    GlassOpticsPreview(tint: store.s.glassTintPercent, optics: store.s.glassOptics)
                    IKSettingsChoice("调节项目", selection: $glassAdjustment,
                                  GlassAdjustment.allCases.map { ($0.rawValue, $0) }, menu: true)
                    Group {
                        switch glassAdjustment {
                        case .tint: SliderRow(title: glassAdjustment.rawValue, value: $store.s.glassTintPercent,
                                              range: 0...60, step: 1, format: "%.0f", unit: "%")
                        case .thickness: opticalSlider(glassAdjustment.rawValue, \.thickness, step: 0.5, format: "%.1f", unit: " pt")
                        case .index: opticalSlider(glassAdjustment.rawValue, \.refractiveIndex, step: 0.001, format: "%.3f", unit: "")
                        case .strength: opticalSlider(glassAdjustment.rawValue, \.strength, step: 0.05, format: "%.2f", unit: "×")
                        case .width: opticalSlider(glassAdjustment.rawValue, \.edgeWidth, step: 0.5, format: "%.1f", unit: " pt")
                        case .dispersion: opticalSlider(glassAdjustment.rawValue, \.dispersion, step: 0.05, format: "%.2f", unit: "")
                        }
                    }.id(glassAdjustment)
                    IKSettingsLink("调整通知位置与大小", route: .layout(.notification))
                    IKResetButton(title: "恢复默认玻璃设置", scope: .glass)
                    Text("支持原生玻璃的系统在默认光学参数下优先使用系统材质。厚度、强度为零或折射率为 1 时，背景不发生弯折。加宽边缘可扩大折射范围，上限为胶囊短边的一半。系统缺少色散滤镜时，色散滑杆调整冷暖高光。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            glowSection
            transitionSection
            placementSection
            CapsuleLayoutSection()
            if store.s.placement == 1 { coverSection }
            levelSection

            Section {
                IKSettingsToggle("录屏提示", isOn: $store.s.recordIndicator)
            } footer: {
                Text("开始和结束录屏各提示一次；录屏期间没放歌时显示红点和时长；想停止录屏时点一下岛，岛会让开几秒，露出系统自己的录屏指示以便点它停止。")
            }

            Section {
                IKSettingsColor("强调色", color: \.accent)
            } footer: {
                Text("强调色用于岛上的音柱、默认歌词颜色及部分设置控件。")
            }
        }
        .navigationTitle("外观与动画")
        .navigationBarTitleDisplayMode(.inline)
        // 校准时把导航栏（一直延伸到屏幕顶端）换成白底，黑色的系统岛才看得清；平时用系统默认的样子
        .toolbarBackground(calibrating ? AnyShapeStyle(Color.white) : AnyShapeStyle(Material.bar), for: .navigationBar)
        .toolbarBackground(calibrating ? .visible : .automatic, for: .navigationBar)
        .toolbarColorScheme(calibrating ? .light : nil, for: .navigationBar)
        .onReceive(renew) { _ in
            if calibrating { store.setCalibrating(true) }
        }
        .onChange(of: store.s.windowLevelBoost) { _ in
            if !liveLevel { restartHUD() }
        }
        .onChange(of: store.s.placement) { value in
            if value != 1 && calibrating { setCalibrating(false) }
        }
        .onAppear { demoTick += 1 }
        .onDisappear {
            if calibrating { setCalibrating(false) }
        }
    }

    // 流光描边与呼吸背光：预览 + 两个开关 + 颜色预设 + 转一圈用时
    private var glowSection: some View {
        Section {
            IslandPreview(mode: .music, s: store.s, showGlow: true)
                .ikStageRow()
            if !store.s.liquidGlass { IKSettingsToggle("流光描边", isOn: $store.s.glowBorder) }
            IKSettingsToggle("呼吸背光", isOn: $store.s.glowBacklight)
            if store.s.glowBacklight {
                SliderRow(title: "背光范围", value: $store.s.backlightRadius, range: 16...48, step: 1, format: "%.0f", unit: " pt")
            }
            IKGlowPresetPicker(selection: $store.s.glowPreset, accent: store.s.accent)
            if !store.s.liquidGlass {
                SliderRow(title: "转一圈用时", value: $store.s.glowSeconds, range: 2...12, step: 0.5, format: "%.1f", unit: " 秒")
            }
        } header: {
            Text("流光描边与呼吸背光")
        } footer: {
            Text("背光范围决定光晕从胶囊向外扩散的距离。经典黑可加彩色描边，玻璃主题保留透亮的边缘。“跟随封面”使用当前专辑的主色。")
        }
    }

    private var transitionSection: some View {
        Section {
            TransitionStage(style: store.s.transitionStyle, trigger: demoTick, accent: Color(hex: store.s.accent),
                            liquidGlass: store.s.liquidGlass, glassTintPercent: store.s.glassTintPercent,
                            glassOptics: store.s.glassOptics)
                .ikStageRow()
            ForEach(styles.indices, id: \.self) { i in
                let item = styles[i]
                let on = store.s.transitionStyle == item.0
                IKChoiceRow(item.1, detail: item.2, selected: on) {
                    store.s.transitionStyle = item.0
                    demoTick += 1
                    store.demoTransition()
                }
                .accessibilityHint("选中并演示")
            }
        } header: {
            Text("过渡动画")
        } footer: {
            Text("点任意一项会选中它并演示一遍；再点一次可以重播。悬浮窗在运行时，屏幕顶部的岛会同步演示。")
        }
    }

    private var placementSection: some View {
        Section {
            IKSettingsChoice("显示位置", selection: $store.s.placement, [("系统岛下方", 0), ("覆盖系统岛", 1)])
        } header: {
            Text("显示位置")
        } footer: {
            Text(store.s.placement == 0
                 ? "系统岛照常显示，歌词和通知挂在它下面，不遮挡状态栏时间。"
                 : "盖在系统岛上，把系统岛自己显示的内容（专辑图、波形等）挡住。收起时整个缩回开孔里面。")
        }
    }

    private var coverSection: some View {
        Section {
            SliderRow(title: "比开孔宽出", value: $store.s.coverExtraWidth, range: -6...40, step: 0.5, format: "%.1f")
            SliderRow(title: "比开孔高出", value: $store.s.coverExtraHeight, range: -4...16, step: 0.5, format: "%.1f")
            SliderRow(title: "上下位置", value: $store.s.coverOffsetY, range: -8...8, step: 0.5, format: "%.1f")
            IKSettingsToggle("贴合原生岛", isOn: $store.s.fitSystemIsland)
            IKSettingsToggle("显示校准描边", isOn: Binding(get: { calibrating }, set: { setCalibrating($0) }))
            IKResetButton(title: "恢复默认", scope: .cover)
                .padding(.vertical, 4)
        } header: {
            Text("覆盖范围")
        } footer: {
            Text("贴合原生岛：放歌时系统岛也在显示它自己的音乐活动，并沿着自己的轮廓画一圈线，这圈线盖不住。打开后，紧凑态和悬挂歌词会改成和原生岛同心的外形，让这圈线落在胶囊边缘，不再从内容中间穿过；把原生岛的活动划掉以后，胶囊恢复成这里调好的大小。\n打开“显示校准描边”后，没有歌曲和通知时会在屏幕顶部用红线画出胶囊在开孔处的范围，本页顶部同时变成白底，方便对着真正的系统岛调整：红线刚好把黑色的系统岛包住就合适。离开本页或 90 秒后自动关闭。\n左右方向不用手动调：悬浮窗会读取系统岛此刻的实际大小，把胶囊加宽到刚好盖住它；读不到时按系统岛紧凑显示最宽的情况留宽度。系统岛展开（长按、来电等）时胶囊会先让开，等它收回去再出现。")
        }
    }

    private var levelSection: some View {
        Section {
            IKSettingsChoice("悬浮窗层级", selection: $store.s.windowLevelBoost, [("自动", 0), ("更高", 1), ("最高", 2)])
        } header: {
            Text("悬浮窗层级")
        } footer: {
            Text((liveLevel ? "改动立即生效。" : "改动后会自动重启悬浮窗，大约 1 秒。")
                 + (store.s.placement == 1
                    ? "自动档在覆盖系统岛时使用最高层级，确保系统岛内容和开孔遮罩都不会压住胶囊；下挂模式的自动档使用标准层级。“更高”“最高”会连隐私指示灯一起盖住。如果切换后岛没有再出现，到首页把运行开关关掉再打开。"
                    : "自动档使用标准层级，已经在系统岛内容之上；“更高”“最高”会连开孔遮罩和隐私指示灯一起盖住。如果切换后岛没有再出现，到首页把运行开关关掉再打开。"))
        }
    }
}

// MARK: - 关于

@available(iOS 16.0, *)
struct IKUpdateNotes: View {
    let text: String
    @ScaledMetric(relativeTo: .body) private var maximumHeight: CGFloat = 126

    var body: some View {
        ViewThatFits(in: .vertical) {
            Text(verbatim: text).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Overflow(text: text).frame(height: maximumHeight)
        }.frame(maxHeight: maximumHeight, alignment: .topLeading)
    }

    struct Overflow: UIViewRepresentable {
        let text: String

        func makeTextView() -> UITextView {
            let view = UITextView()
            view.isEditable = false
            view.isSelectable = true
            view.backgroundColor = .clear
            view.textColor = .label
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.textContainerInset = .zero
            view.textContainer.lineFragmentPadding = 0
            view.contentInsetAdjustmentBehavior = .never
            view.text = text
            return view
        }

        func makeUIView(context: Context) -> UITextView { makeTextView() }

        func updateUIView(_ view: UITextView, context: Context) {
            guard view.text != text else { return }
            view.text = text
            view.setContentOffset(.zero, animated: false)
        }
    }
}

@available(iOS 16.0, *)
struct IKReleaseCard: View {
    @ObservedObject var updates: IKUpdateCenter
    let release: IKRelease
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !release.notes.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("本版更新").font(.headline)
                    IKUpdateNotes(text: release.notes)
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            Label {
                Text("在「文件」→「下载」点开安装包，分享给 TrollStore 安装。覆盖旧版会保留设置。")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: { Image(systemName: "folder").accessibilityHidden(true) }
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 3)
            if let target = updates.downloadPage {
                Button {
                    openURL(target) { opened in updates.downloadOpened(opened, for: release) }
                } label: {
                    Label("下载更新", systemImage: "arrow.down.circle").fontWeight(.semibold).frame(maxWidth: .infinity)
                }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
            }
            if let message = updates.downloadMessage {
                Text(verbatim: message).font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

@available(iOS 16.0, *)
struct IKUpdateNotice: View {
    @ObservedObject var updates: IKUpdateCenter
    private static let icon = UIImage(named: "icon")

    var body: some View {
        VStack(spacing: 12) {
            if let release = updates.newer {
                VStack(spacing: 8) {
                    Group {
                        if let icon = Self.icon { Image(uiImage: icon).resizable() }
                        else { Image(systemName: "app.fill").resizable().foregroundStyle(.secondary) }
                    }
                    .frame(width: 68, height: 68).clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 3).accessibilityHidden(true)
                    Text(updates.required ? "需要更新" : "发现新版本").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(verbatim: updates.versionTransition(to: release))
                        .font(.system(.subheadline, design: .rounded, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center).padding(.vertical, 10)
                if updates.required {
                    Text("当前版本已停止使用，安装新版后即可继续。").font(.subheadline)
                }
                IKReleaseCard(updates: updates, release: release)
                if updates.required {
                    Group {
                        if updates.checking { ProgressView("正在检查…") }
                        else { Button("重新检查") { Task { await updates.check(manually: true) } } }
                    }.font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                } else {
                    Button { updates.later() } label: {
                        Text("以后再说").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
                        .overlay(Capsule().strokeBorder(.secondary.opacity(0.35)).allowsHitTesting(false))
                    Button { updates.skip() } label: {
                        Text("跳过此版本").font(.footnote).frame(maxWidth: .infinity, minHeight: 44)
                    }.foregroundStyle(.secondary)
                }
            }
            if let message = updates.message { Text(message).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: 440)
        .padding(20).frame(maxWidth: .infinity)
    }
}

@available(iOS 16.0, *)
struct IKAuthorizationView: View {
    @ObservedObject var updates: IKUpdateCenter
    var renewing = false
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var qr: UIImage?
    @State private var copied = ""

    private func copyRow(_ title: String, _ value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            copied = title
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(verbatim: value).multilineTextAlignment(.trailing)
                Image(systemName: copied == title ? "checkmark" : "doc.on.doc")
            }
        }
    }

    var body: some View {
        Form {
            Section {
                SecureField("口令或授权码", text: $code)
                    .textContentType(.oneTimeCode)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.done).onSubmit { activate() }
                Button { activate() } label: {
                    Text(updates.authorizing ? "正在验证…" : "验证并使用").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .disabled(updates.checking || updates.authorizing || code.isEmpty)
            } footer: {
                if let failure = updates.authorizationMessage ?? updates.message {
                    Text(failure).foregroundStyle(.red)
                } else {
                    Text(renewing ? "验证新码后将替换原绑定。再次输入同一码不会延长有效期。" : "首次使用需要验证。验证时会绑定此安装，记录机型和授权时间。")
                }
            }
            if let access = updates.access {
                Section("如何获取") {
                    if !access.account.isEmpty { copyRow("公众号", access.account) }
                    if !access.keyword.isEmpty { copyRow("回复关键词", access.keyword) }
                    if !access.help.isEmpty {
                        Text(verbatim: access.help)
                    } else if !access.account.isEmpty && !access.keyword.isEmpty {
                        Text("在微信关注公众号，回复上方关键词获取口令。点按名称或关键词即可复制。")
                    } else {
                        Text("请向发布者获取使用口令或授权码。")
                    }
                    if let digest = access.qr {
                        Group {
                            if let qr {
                                Image(uiImage: qr).interpolation(.none).resizable().scaledToFit()
                                    .frame(maxWidth: 192).accessibilityLabel("公众号二维码")
                            } else {
                                Text("可复制公众号名称到微信搜索。").font(.footnote)
                            }
                        }.frame(maxWidth: .infinity)
                            .task(id: digest) {
                                qr = nil
                                if let bytes = try? await IKUpdateFeed.qrData(digest), !Task.isCancelled {
                                    qr = UIImage(data: bytes)
                                }
                            }
                    }
                }
            }
            Section {
                Button(updates.checking ? "正在检查…" : "重新检查授权和更新") {
                    Task { await updates.check(manually: true) }
                }.disabled(updates.checking || updates.authorizing)
                if !renewing { NavigationLink("关于与检查更新") { AboutView() } }
            }
        }.navigationTitle("使用授权")
    }

    private func activate() {
        guard !updates.checking, !updates.authorizing, !code.isEmpty else { return }
        let input = code
        Task {
            await updates.authorize(input)
            if updates.authorizationMessage == nil {
                code = ""
                if renewing { dismiss() }
            }
        }
    }
}

@available(iOS 16.0, *)
struct IKPluginDownloads: View {
    @EnvironmentObject private var updates: IKUpdateCenter

    var body: some View {
        if !updates.plugins.contains(where: { $0.id == "qqmusic" }), let plugin = IKUpdateFeed.qqPluginURL {
            Link(destination: plugin) {
                Label("下载 QQ 音乐插件 QM-YcLDD", systemImage: "arrow.down.circle")
            }
        }
        if !updates.plugins.contains(where: { $0.id == "netease" }), let plugin = IKUpdateFeed.neteasePluginURL {
            Link(destination: plugin) {
                Label("下载网易云音乐插件 NE-YcLDD", systemImage: "arrow.down.circle")
            }
        }
        ForEach(updates.plugins) { plugin in
            IKPluginDownloadRow(plugin: plugin)
        }
        if let page = IKUpdateFeed.pluginsPage {
            Link("插件安装说明", destination: page)
        }
    }
}

@available(iOS 16.0, *)
struct IKPluginDownloadRow: View {
    let plugin: IKPluginRelease
    @Environment(\.openURL) private var openURL
    @AppStorage private var lastOpened: String

    init(plugin: IKPluginRelease) {
        self.plugin = plugin
        _lastOpened = AppStorage(wrappedValue: "", "IKPluginOpened." + plugin.id)
    }

    var body: some View {
        if let url = plugin.download {
            Button {
                openURL(url) { opened in
                    if opened { lastOpened = plugin.sha256 }
                }
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label {
                        Text(verbatim: "\(plugin.name) · 下载 DEB")
                    } icon: { Image(systemName: "arrow.down.circle") }
                    Text(verbatim: plugin.downloadName ?? "版本 \(plugin.version)")
                        .font(.footnote.monospaced()).foregroundStyle(.secondary)
                    if !lastOpened.isEmpty && lastOpened != plugin.sha256 {
                        Text("上次打开下载链接后有更新").font(.caption.bold())
                    }
                    Text(verbatim: plugin.notes).font(.footnote).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            }
        }
    }
}

// Store only the small, checked PNGs. A link can carry a signature in its query.
@available(iOS 16.0, *)
actor IKAboutPortraitCache {
    static let shared = IKAboutPortraitCache(file: try? FileManager.default.url(for: .cachesDirectory, in: .userDomainMask,
        appropriateFor: nil, create: true).appendingPathComponent("IKAboutPortraits.plist"))

    private struct Entry: Codable {
        let addressHash: Data
        let png: Data
    }

    private let file: URL?
    private var latestRequest: UUID?

    init(file: URL?) { self.file = file }

    private func addressHash(_ url: URL) -> Data {
        Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
    }

    private func entries() -> [Entry] {
        guard let file, let bytes = try? Data(contentsOf: file, options: .mappedIfSafe), bytes.count <= 512 * 1024,
              let entries = try? PropertyListDecoder().decode([Entry].self, from: bytes) else { return [] }
        return entries
    }

    func cached(_ url: URL) -> Data? {
        let key = addressHash(url)
        return entries().first { $0.addressHash == key }?.png
    }

    func refresh(_ url: URL, fetch: (URL) async throws -> Data = IKUpdateFeed.avatarData) async -> Data? {
        guard !Task.isCancelled, url != IKUpdateFeed.defaultAvatarURL else { return nil }
        let request = UUID()
        latestRequest = request
        guard let bytes = try? await fetch(url), request == latestRequest, !Task.isCancelled,
              let png = IKLocalAvatar.shared().aboutPortraitPNG(bytes), !Task.isCancelled else { return nil }
        let key = addressHash(url)
        let previous = entries()
        if let file, previous.first?.addressHash != key || previous.first?.png != png {
            let recent: [Entry] = [Entry(addressHash: key, png: png)] + previous.filter { $0.addressHash != key }.prefix(2)
            if let data = try? PropertyListEncoder().encode(recent) {
                try? data.write(to: file, options: .atomic)
            }
        }
        return png
    }
}

@available(iOS 16.0, *)
struct IKAboutUpdateInfo: View {
    @ObservedObject var updates: IKUpdateCenter
    let version: String
    @State private var portrait: (url: URL, image: UIImage)?
    @State private var portraitFailed = false
    static let bundledAvatar = Bundle.main.url(forResource: "AboutAvatar", withExtension: "png",
                                               subdirectory: "Settings.bundle").flatMap { UIImage(contentsOfFile: $0.path) }

    private var avatar: UIImage? {
        if let portrait, portrait.url == updates.avatarURL { return portrait.image }
        return Self.bundledAvatar
    }

    private func refreshAvatar() async {
        let url = updates.avatarURL
        let cache = IKAboutPortraitCache.shared
        portraitFailed = false
        if let bytes = await cache.cached(url), let image = UIImage(data: bytes) {
            guard !Task.isCancelled, url == updates.avatarURL else { return }
            portrait = (url, image)
        }
        guard updates.address == IKUpdateFeed.bundledAddress, !Task.isCancelled else { return }
        do {
            let current = try await IKUpdateFeed.currentPortrait()
            guard !Task.isCancelled, url == updates.avatarURL else { return }
            guard let (latest, data) = current else {
                updates.rememberPortrait(IKUpdateFeed.defaultAvatarURL)
                portrait = nil
                return
            }
            if latest == portrait?.url { return }
            guard let png = await cache.refresh(latest, fetch: { _ in data }),
                  let image = UIImage(data: png) else { throw IKUpdateError.response }
            guard !Task.isCancelled, url == updates.avatarURL else { return }
            updates.rememberPortrait(latest)
            portrait = (latest, image)
        } catch {
            // Older sites only provide the immutable file URL in the manifest.
            guard !Task.isCancelled, url == updates.avatarURL else { return }
            if url != IKUpdateFeed.defaultAvatarURL, portrait?.url != url,
               let png = await cache.refresh(url), let image = UIImage(data: png),
               !Task.isCancelled, url == updates.avatarURL {
                portrait = (url, image)
            } else if !Task.isCancelled {
                portraitFailed = true
            }
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let avatar {
                    Image(uiImage: avatar).renderingMode(.original).resizable().scaledToFill()
                } else {
                    Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                }
            }
            .frame(width: 56, height: 56).clipShape(Circle()).accessibilityHidden(true)
            .task(id: updates.checkedAt) { await refreshAvatar() }
            VStack(alignment: .leading, spacing: 3) {
                Text("灵动岛").font(.headline)
                Text(verbatim: version).font(.subheadline).foregroundStyle(.secondary)
                if portraitFailed { Text("头像暂未刷新，请重新检查更新。").font(.caption).foregroundStyle(.secondary) }
            }
        }.padding(.vertical, 6)
        if !updates.address.isEmpty {
            Button {
                Task { await updates.check(manually: true) }
            } label: {
                HStack {
                    Text(updates.checking ? "正在检查…" : updates.message == nil ? "检查更新" : "重新检查")
                    Spacer()
                    if updates.checking { ProgressView() }
                    else { Image(systemName: "arrow.clockwise").accessibilityHidden(true) }
                }
            }
            .disabled(updates.checking)
            .accessibilityValue(updates.statusText)
        }
        if let release = updates.newer {
            Button { updates.showDetails() } label: {
                LabeledContent("查看新版详情") {
                    Text(verbatim: updates.versionTransition(to: release)).monospacedDigit()
                }
            }
        }
    }
}

@available(iOS 16.0, *)
struct AboutView: View {
    @State private var copied = false
    @State private var copiedCode = false
    @AppStorage(IKUsageDiagnostics.installation) private var installation = ""
    @EnvironmentObject private var updates: IKUpdateCenter
    @State private var history = false
    private var wechat: String { updates.about.wechat }
    private var installedNotes: [String] {
        let lines = updates.installedNotes?.split(whereSeparator: \.isNewline).map(String.init) ?? []
        return lines.isEmpty ? IKReleaseNotes.current : lines
    }
    private var historyNotes: [(version: String, summary: String)] {
        let remote = updates.pastUpdates
        let versions = Set(remote.map(\.version))
        return remote.filter { !$0.notes.isEmpty }.map { ("\($0.version)（\($0.build)）", $0.notes) }
            + IKReleaseNotes.previous.filter { !versions.contains($0.version) }
    }
    private var version: String {
        let v = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? ""
        let b = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        return b.isEmpty ? v : "\(v) (\(b))"
    }

    var body: some View {
        Form {
            Section {
                IKAboutUpdateInfo(updates: updates, version: version)
                    .background(SettingsScrollMarker(route: .about))
                if !updates.about.intro.isEmpty { Text(verbatim: updates.about.intro).font(.subheadline) }
            } footer: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(updates.statusText)
                    if let date = updates.checkedAt {
                        Text("上次成功检查 \(date.formatted(.relative(presentation: .named)))")
                    }
                }
            }

            if !updates.about.announcement.isEmpty {
                Section("公告") { Text(verbatim: updates.about.announcement).textSelection(.enabled) }
            }

            if !updates.about.author.isEmpty || !wechat.isEmpty {
                Section("联系方式") {
                    if !updates.about.author.isEmpty { LabeledContent("作者", value: updates.about.author) }
                    if !wechat.isEmpty {
                        HStack(spacing: 10) {
                            Text(verbatim: wechat).textSelection(.enabled)
                            Spacer(minLength: 8)
                            IKActionButton(copied ? "已复制" : "复制微信", systemImage: copied ? "checkmark" : "doc.on.doc", compact: true) {
                                UIPasteboard.general.string = wechat
                                copied = true
                            }
                        }.onChange(of: wechat) { _ in copied = false }
                    }
                }
            }

            if let access = updates.access, access.enabled {
                Section("使用授权") {
                    LabeledContent("状态", value: updates.needsAuthorization ? "需要验证" : access.expires == 0 ? "永久有效" : "已授权")
                    if access.expires > 0 {
                        LabeledContent("有效期至") { Text(Date(timeIntervalSince1970: Double(access.expires)), style: .date) }
                    }
                    if !updates.needsAuthorization {
                        NavigationLink("更换授权码") { IKAuthorizationView(updates: updates, renewing: true) }
                    }
                }
            } else if updates.access == nil {
                Section("使用授权") { Text("尚未取得授权设置，请检查网络和更新站版本。").font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                if let page = updates.downloadPage { Link("版本下载页", destination: page) }
                if let plugins = IKUpdateFeed.pluginsPage { Link("播放器联动插件", destination: plugins) }
                if let code = IKUsageDiagnostics.diagnosticCode(for: installation) {
                    LabeledContent("诊断编号") {
                        Text(verbatim: code).font(.body.monospacedDigit()).textSelection(.enabled)
                        Button(copiedCode ? "已复制" : "复制") {
                            UIPasteboard.general.string = code
                            copiedCode = true
                        }.buttonStyle(.borderless).accessibilityLabel("复制诊断编号")
                    }
                }
            } footer: {
                Text("反馈问题时可提供诊断编号。打开或重新进入 App 时，更新站会记录 IP、机型、iOS 和 App 版本，用于排查问题。旧版曾关闭诊断的用户升级后也会自动发送。明细保存 90 天，随机安装标识的摘要用于累计去重。")
            }

            Section {
                ForEach(Array(installedNotes.enumerated()), id: \.offset) { _, item in
                    Label { Text(verbatim: item) } icon: { Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(.secondary) }
                        .labelStyle(IKBulletLabelStyle())
                }
            } header: {
                Text("已安装版本的更新内容")
            }

            Section {
                DisclosureGroup("之前的版本", isExpanded: $history) {
                    ForEach(historyNotes, id: \.version) { note in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(note.version).font(.subheadline.weight(.semibold))
                            Text(verbatim: note.summary).font(.footnote).foregroundStyle(.secondary)
                        }.padding(.vertical, 2)
                    }
                }
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// “飞过时的动画”的预览：一小条黑底的舞台，每隔几秒放一条示例消息飞过去。换样式时马上重放
struct IKFlyPreview: UIViewRepresentable {
    var style: Int
    var opacity: Double
    var liquidGlass: Bool
    var glassTintPercent: Double
    var titleColor: UIColor
    var messageColor: UIColor

    final class Host: UIView {
        let stage = IKFlyByStage()
        var style = -1
        var titleColor = UIColor.white
        var messageColor = UIColor(white: 1, alpha: 0.8)
        private var timer: Timer?
        private var count = 0
        private static let samples = [("小明", "今晚一起吃饭吗？", "person.crop.circle.fill"), ("妈妈", "到家了说一声", "person.crop.circle.fill"), ("群聊", "周末去爬山", "person.2.circle.fill")]

        override init(frame: CGRect) {
            super.init(frame: frame)
            clipsToBounds = true
            addSubview(stage)
        }
        required init?(coder: NSCoder) { fatalError() }

        override func layoutSubviews() {
            super.layoutSubviews()
            let had = stage.bounds.width
            stage.layout(inContainer: self, orientation: .portrait)
            if had <= 0, bounds.width > 0 { restart() }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { timer?.invalidate(); timer = nil; stage.removeAllItems() } else { restart() }
        }

        func restart() {
            timer?.invalidate()
            stage.removeAllItems()
            guard window != nil, bounds.width > 0 else { return }
            fly()
            timer = Timer.scheduledTimer(withTimeInterval: 4.2, repeats: true) { [weak self] _ in self?.fly() }
        }

        private func fly() {
            stage.style = IKFlyStyle(rawValue: style) ?? .plain
            let sample = Host.samples[count % Host.samples.count]
            count += 1
            let item = stage.flyIcon(UIImage(systemName: sample.2)?.withTintColor(.systemGreen, renderingMode: .alwaysOriginal),
                                     round: true, title: sample.0, message: sample.1,
                                     titleColor: titleColor, messageColor: messageColor, duration: 4)
            item?.tint = .systemGreen
        }
    }

    func makeUIView(context: Context) -> Host { Host() }

    func updateUIView(_ view: Host, context: Context) {
        view.stage.alpha = CGFloat(opacity / 100)
        view.stage.liquidGlass = liquidGlass
        view.stage.glassTintPercent = glassTintPercent
        let changed = view.style != style || view.titleColor != titleColor || view.messageColor != messageColor
        view.style = style
        view.titleColor = titleColor
        view.messageColor = messageColor
        if changed { view.restart() }
    }
}

// 更新内容和更新检查的落点。每次发版改 current，把上一版的概要挪到 previous 的最前面
enum IKReleaseNotes {
    static let current: [String] = [
        "修复网易云音乐切回已播歌曲时，歌名显示成歌词、整首歌词不同步的问题。",
        "插件列表不全时也能找到 QQ 音乐和网易云音乐的下载入口。",
    ]
    static let previous: [(version: String, summary: String)] = [
        ("0.7.90", "新增网易云音乐歌词联动，优化换句和间奏结束时的填色过渡"),
        ("0.7.89", "QQ 音乐联动插件更名为 QM-YcLDD，手写启动链接改用 ycldd://on"),
        ("0.7.88", "应用和安装包统一使用「灵动岛」名称"),
        ("0.7.87", "减少横屏通知对触控的干扰，支持联动插件更新和授权码激活"),
        ("0.7.86", "新增联动插件下载、可配置的关于页，修正更新说明串版"),
        ("0.7.85", "修复头像变黑，断网时保留上次头像，优化下载页的机型说明"),
        ("0.7.84", "更新提示可直接选择稍后或跳过，改善头像显示，打开 App 时自动发送使用诊断"),
        ("0.7.83", "更新提示增加安装步骤，电脑下载页可扫码，关于页可复制诊断编号"),
        ("0.7.82", "下载页提供安装步骤，后台支持上传安装包、头像及查看使用诊断"),
        ("0.7.81", "内置官方更新站，重新打开 App 检查版本，关于头像由后台设置"),
        ("0.7.80", "更新站离线时沿用已知策略，可选更新可稍后提醒"),
        ("0.7.79", "启动和关于页支持检查更新，接入自建发布站"),
        ("0.7.78", "验证码改为点按收回，七款角色横穿灵动岛"),
        ("0.7.77", "设置主程序切出时释放文件锁，改善切回体验"),
        ("0.7.66", "放大胶囊时本句居中，QQ 音乐暂时停报时接续歌词进度"),
        ("0.7.65", "放大胶囊显示后续歌词，间奏预告下一句，竖屏通知可随手指上推"),
        ("0.7.64", "QQ 音乐回拖时保留已确认的歌词时间轴，多行歌词位置固定"),
        ("0.7.63", "放大歌词胶囊固定行距，歌手颜色可调，竖屏通知可上滑收起"),
        ("0.7.62", "中文歌词支持离线描边，连续换句时保留行保持原亮度"),
        ("0.7.61", "多行歌词一起换句，支持独立未唱底色与歌词字体"),
        ("0.7.60", "无词时显示曲目信息，QQ 重新关联同一文档时复用逐字时间"),
        ("0.7.59", "区分 QQ 插件连接与歌词就绪状态，为当前句估算填色进度"),
        ("0.7.58", "核对 QQ 歌曲绑定后读取独立逐字文件"),
        ("0.7.57", "接入 QQ 音乐本机接口；逐字文件读取问题在 0.7.58 修复"),
        ("0.7.56", "流光预设与行尾按钮使用原生设置行，复位增加触感"),
        ("0.7.55", "播放样式改用系统分段，恢复默认后显示保存结果"),
        ("0.7.54", "功能开关增加轨道高光，通知位置编辑页记录主线程停顿"),
        ("0.7.53", "通知应用刷新保留行位置，批量停用前确认数量"),
        ("0.7.52", "通知位置在页内调整，可开启顶部预览。功能开关增加玻璃边缘"),
        ("0.7.51", "使用系统滑杆与取色器，连续编辑合并保存"),
        ("0.7.50", "设置采用系统分组与开关，山景壁纸预览逐字歌词"),
        ("0.7.49", "玻璃行失去首帧时交还系统控件"),
        ("0.7.48", "设置页能按的东西都是玻璃，内容贴着两边排"),
        ("0.7.47", "设置页改用系统列表排版，玻璃留给控件"),
        ("0.7.46", "修复静止开关和滑杆误报绘图超时，网页被回收后可在前台恢复"),
        ("0.7.45", "设置在玻璃绘制就绪前可直接使用系统控件"),
        ("0.7.44", "设置页接入离线 Liquid Glass UI 控件"),
        ("0.7.43", "材质预览可以切换播放样式并对照原背景"),
        ("0.7.42", "修复紧凑态切到歌词态时玻璃内出现矩形接缝"),
        ("0.7.41", "修复冷启动停在正在读取运行状态"),
        ("0.7.40", "圆头高光与歌词跟随胶囊形变，滑杆拖动期间后台保存设置"),
        ("0.7.39", "通知编辑直接显示测试消息，改善玻璃光影与歌词切换"),
        ("0.7.38", "校准宽胶囊上下沿的折射，增加玻璃参数复位"),
        ("0.7.37", "五项玻璃参数可调，通知位置编辑支持真实来信"),
        ("0.7.36", "玻璃兼容材质单层取样，微信支持企业微信联系人图片"),
        ("0.7.35", "拉高歌词胶囊显示前后句，增加通知尺寸预览与水滴大小调节"),
        ("0.7.34", "四种样式独立调节四边，本机歌词优先"),
        ("0.7.33", "修正玻璃岛点按和播放截图，折射边带可调至 20 pt"),
        ("0.7.32", "按温控调节过渡帧率，水滴形变时复用遮罩"),
        ("0.7.31", "折射避开原生岛，播放诊断可查看胶囊切换的回调频率"),
        ("0.7.30", "限制大幅切换时的折射边带拉伸，温控变化时保留原生玻璃"),
        ("0.7.29", "旧系统玻璃在严重温控时保留一圈折射，歌词换句可继续回弹"),
        ("0.7.28", "三种播放样式之间加入可中途转向的水滴形变"),
        ("0.7.27", "修正横屏等图排队，导出玻璃参数回读结果"),
        ("0.7.26", "更新横屏头像、旧系统玻璃边带和联网歌词诊断"),
        ("0.7.25", "明确播放器兼容范围，复用通知头像并调整玻璃回弹"),
        ("0.7.24", "加入微信和抖音头像链接，移除文字底条，调整旧系统玻璃折射"),
        ("0.7.23", "加入头像字段诊断、歌词局部底色和按压回弹"),
        ("0.7.22", "去除玻璃音乐文字阴影，调整水滴折射和竖屏默认底色"),
        ("0.7.21", "加入通知图片 USB 采样、折射渐显和横屏独立底色"),
        ("0.7.20", "新增玻璃对照预览、底色和折射边带调节，记录通知图片请求的字段类型"),
        ("0.7.19", "使用轮廓网格折射，呼吸背光范围可调至 16–48 pt"),
        ("0.7.18", "加入液态玻璃主题、横屏声波和横幅不透明度调节"),
        ("0.7.17", "加入彗星、纸飞机和跳跳动画，播放器插件支持启动保护"),
        ("0.7.15", "横屏时消息飞过屏幕：所有横幅同速、三行排队；先到的横幅也能补图；关开关或转屏时收掉"),
        ("0.7.10", "从通知的代理地址识别图片服务，区分取图结果与跳过原因；保护悬浮窗免于重复尝试上次中断的图片服务调用"),
        ("0.7.9", "封面按通知附件显示，图片代理返回 6002 时尝试已识别的 Intents 图片服务"),
        ("0.7.8", "记录通知图片服务标识和代理标识长度，区分补送图片的回调来源"),
        ("0.7.7", "歌词诊断增加插件监听、悬浮窗读取阶段和排版坐标，手动歌词文件不可读时提示重新选择"),
        ("0.7.6", "歌词在当前播放会话中使用内存，调整贴合时的悬挂歌词下沿"),
        ("0.7.5", "启动时自检通知图片解码，按需导出悬浮窗快照"),
        ("0.7.4", "系统播放进度优先，增加悬浮窗选句和通知更新诊断"),
        ("0.7.3", "增加流媒体进度兜底，改善原生岛较窄时的悬挂歌词排版"),
        ("0.7.2", "读取通知携带的图片，修正切歌串词、重叠句提前填色和时间微调"),
        ("0.7.1", "逐字填色、歌词时间微调、关于页更新区与运行图标对齐"),
        ("0.7.0", "插件只读播放器整段歌词的入口，解析移出播放器线程；每次运行留记录，播放中连续两次被结束就自动停用内部歌词"),
        ("0.6.9", "贴合原生岛；只有录屏时小胶囊挂在系统岛下方；补上读取播放器容器的权限；App 里可以下拉控制中心"),
        ("0.6.8", "点按三种播放样式循环；悬挂歌词换句不出行、封面会转；流光描边与呼吸背光；任意应用自定义通知图标；录屏让位"),
    ]
}

@available(iOS 16.0, *)
struct IKBulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon.padding(.top, 1)
            configuration.title
        }
    }
}
