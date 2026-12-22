import SwiftUI
import UIKit
import PDFKit

@main
struct BeadSettingsCapture {
    private final class TestScroll: UIScrollView {
        var trackingTouch = false
        override var isTracking: Bool { trackingTouch }
    }

    @MainActor static func checkNavigation() async {
        let name = "IKNavigationFixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        func nextLayout() async {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
        }
        func scroll(_ height: CGFloat) -> TestScroll {
            let view = TestScroll(frame: CGRect(x: 0, y: 0, width: 320, height: 300))
            view.contentInsetAdjustmentBehavior = .never
            view.contentInset.top = 12
            view.contentSize = CGSize(width: 320, height: height)
            return view
        }
        let nav = SettingsNavigation(defaults: defaults)
        precondition(nav.path.isEmpty)
        for page in [SettingsRoute.notifications, .codes, .lyrics, .cover, .appearance, .about] {
            nav.navigate([page])
            precondition(SettingsNavigation(defaults: defaults).path == [page])
        }
        nav.navigate([.notifications])
        let list = scroll(1200)
        nav.attach(list, route: .notifications)
        list.contentOffset.y = 408
        let route: [SettingsRoute] = [.notifications, .app("test.example")]
        nav.navigate(route)
        let detail = scroll(1100)
        nav.attach(detail, route: route.last)
        detail.contentOffset.y = 510
        nav.savePosition()
        nav.navigate([], active: false)
        precondition(nav.path == route && detail.contentOffset.y == 510, "inactive stack updates must not send a returning user home")

        let restored = SettingsNavigation(defaults: UserDefaults(suiteName: name)!)
        precondition(restored.path == route)
        nav.recordLifecycle(.background)
        nav.recordLifecycle(.foreground)
        restored.recordLifecycle(.launch)
        let pid = ProcessInfo.processInfo.processIdentifier
        let report = restored.lifecycleReport!.components(separatedBy: "\n")
        precondition(zip(report.suffix(3), ["background", "foreground", "launch"]).allSatisfy { line, event in
            line.contains("settings event=\(event) pid=\(pid) depth=2")
        })
        for _ in 0..<12 { restored.recordLifecycle(.foreground) }
        precondition(restored.lifecycleReport!.components(separatedBy: "\n").count == 13)
        let newDetail = scroll(300)
        restored.attach(newDetail, route: route.last)
        await nextLayout()
        newDetail.contentSize.height = 1100
        await nextLayout()
        precondition(newDetail.contentOffset.y == 510, "restore as soon as the app detail finishes loading")
        restored.navigate([.notifications])
        let parent = scroll(1200)
        restored.attach(parent, route: .notifications)
        await nextLayout()
        precondition(parent.contentOffset.y == 408, "Back restores the notification list position too")
        restored.navigate([.notifications, .layout(.notification)])
        let editorID = restored.editorID
        restored.navigate([], active: false)
        precondition(restored.editorID == editorID)
        NotificationEditorTrace.shared.end(editorID)
        restored.navigate([])
        precondition(SettingsNavigation(defaults: defaults).path.isEmpty, "a deliberate return home persists")
        precondition(SettingsRoute.validPrefix([.app("unknown")]).isEmpty &&
                     SettingsRoute.validPrefix([.codes, .app("test")]) == [.codes] &&
                     SettingsRoute.validPrefix([.notifications, .app("")]) == [.notifications] &&
                     SettingsRoute.validPrefix([.lyrics, .layout(.hang)]) == [.lyrics, .layout(.hang)])

        restored.navigate([.codes])
        let codes = scroll(1200)
        restored.attach(codes, route: .codes)
        codes.contentOffset.y = 600
        restored.savePosition()
        let reopened = SettingsNavigation(defaults: defaults)
        let loading = scroll(360)
        loading.trackingTouch = true
        reopened.attach(loading, route: .codes)
        await nextLayout()
        loading.trackingTouch = false
        loading.contentOffset.y = 20
        loading.contentSize.height = 1200
        await nextLayout()
        precondition(loading.contentOffset.y == 20, "an active reader's drag overrides pending restoration")
        let surfaceView = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let root = UIViewController()
        let originalView = root.view!
        surfaceView.addSubview(originalView)
        for appearance in [UIUserInterfaceStyle.light, .dark] {
            surfaceView.overrideUserInterfaceStyle = appearance
            IKSettingsFactory.prepareSettingsSurface(surfaceView, page: root)
            let traits = UITraitCollection(userInterfaceStyle: appearance)
            let surface = UIColor.systemGroupedBackground.resolvedColor(with: traits)
            precondition(root.view === originalView && root.view.superview === surfaceView && root.view.isOpaque && surfaceView.isOpaque)
            precondition(surfaceView.backgroundColor?.resolvedColor(with: traits) == surface &&
                         root.view.backgroundColor?.resolvedColor(with: traits) == surface)
        }
        print("Settings surface: same root view and opaque adaptive colors; bounded lifecycle history with PID and depth passed")
        print("Settings navigation: six pages, nested routes, inactive return, rebuilt scroll positions, deferred loading, Back and user drag passed")
    }

    @MainActor static func page(store: Store, hud: HUDRunStatus) -> some View {
        BeadSettingsForm(picker: .constant(nil))
            .environmentObject(store).environmentObject(hud)
            .environment(\.horizontalSizeClass, .compact).environment(\.verticalSizeClass, .regular)
            .environment(\.locale, Locale(identifier: "zh_Hans"))
            .environment(\.colorScheme, .light)
            .frame(width: 393)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(uiColor: .systemGroupedBackground))
    }

    // Inspect the actual SwiftUI labels, including rows conditional on HUD state.
    @MainActor static func renderedText(_ view: some View) throws -> String {
        let data = NSMutableData()
        let renderer = ImageRenderer(content: view)
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data),
                  let pdf = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            pdf.beginPDFPage(nil)
            draw(pdf)
            pdf.endPDFPage()
            pdf.closePDF()
        }
        guard let text = PDFDocument(data: data as Data)?.string else { throw CocoaError(.fileReadCorruptFile) }
        // PDFKit can extract 用 as the visually identical Kangxi radical ⽤.
        return text.precomposedStringWithCompatibilityMapping.replacingOccurrences(of: "⻚", with: "页")
            .filter { !$0.isWhitespace }
    }

    @MainActor static func checkDisplayControls(store: Store, fixture: URL, running: HUDRunStatus, stopped: HUDRunStatus) throws {
        let oldKeys = ["beadTapCopy", "beadCopyInForeground", "beadCopyVerifiedEnvironment"]
        for legacy in [false, true] {
            var raw = store.s.dict
            if legacy {
                raw[oldKeys[0]] = true
                raw[oldKeys[1]] = true
                raw[oldKeys[2]] = "99/16.6"
            }
            raw["unrelated"] = "keep"
            precondition((raw as NSDictionary).write(to: fixture, atomically: true))
            let reopened = Store(preferencesPath: fixture.path)
            for status in [running, stopped] {
                let text = try renderedText(page(store: reopened, hud: status))
                precondition(text.contains("预览一次") && text.contains("提前收回") && text.contains("触感反馈"))
                precondition(!text.contains("复制") && !text.contains("粘贴") && !text.contains("剪贴板"))
            }
            reopened.s.beadHaptics.toggle()
            let saved = NSDictionary(contentsOf: fixture)
            precondition(saved?["unrelated"] as? String == "keep" && oldKeys.allSatisfy { saved?[$0] == nil })
        }
        print("Display-only settings: no copy or paste controls on fresh/upgrade with HUD on/off; legacy keys retired on save")
    }

    @MainActor static func checkPortrait() async throws {
        let avatar = IKLocalAvatar.shared()
        let bundled = try Data(contentsOf: URL(fileURLWithPath: "Resources/Settings.bundle/AboutAvatar.png"))
        precondition(IKAboutUpdateInfo.bundledAvatar != nil && avatar.aboutPortraitPNG(bundled) != nil)
        let jpeg = UIImage(named: "icon")!.jpegData(compressionQuality: 0.9)!
        let normal = avatar.aboutPortraitPNG(jpeg)
        precondition(normal != nil && normal != avatar.aboutPortraitPNG(bundled))
        avatar.setValue(2, forKey: "simulatedThumbnailFault")
        defer { avatar.setValue(0, forKey: "simulatedThumbnailFault") }
        let recovered = avatar.aboutPortraitPNG(jpeg)
        precondition(recovered != nil && UIImage(data: recovered!)?.size.width == 160)
        avatar.setValue(0, forKey: "simulatedThumbnailFault")
        for color in [UIColor.black, .clear] {
            let empty = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { ctx in
                color.setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            }
            precondition(avatar.aboutPortraitPNG(empty) == nil)
        }
        precondition(avatar.aboutPortraitPNG(Data("<html>403</html>".utf8)) == nil)
        precondition(avatar.aboutPortraitPNG(Data(repeating: 0, count: 4 * 1024 * 1024 + 1)) == nil)
        print("About portrait: bundled PNG, JPEG, simulated black thumbnail recovery, black/transparent/HTML/oversize fallback passed")

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let addresses = (1...4).map { URL(string: "https://images.example.test/portrait?revision=\($0)")! }
        let first = addresses[0]
        let original = await IKAboutPortraitCache(file: file).refresh(first) { _ in jpeg }
        let disk = try Data(contentsOf: file)
        precondition(original == normal && disk.range(of: Data(first.absoluteString.utf8)) == nil)
        let cache = IKAboutPortraitCache(file: file)
        let restored = await cache.cached(first)
        let different = await cache.cached(addresses[1])
        let offline = await cache.refresh(first) { _ in throw URLError(.notConnectedToInternet) }
        let invalid = await cache.refresh(first) { _ in Data("bad image".utf8) }
        let retained = await cache.cached(first)
        precondition(restored == normal && different == nil && offline == nil && invalid == nil && retained == normal)
        let stale = await cache.refresh(first) { _ in
            _ = await cache.refresh(first) { _ in bundled }
            return jpeg
        }
        let refreshed = await cache.cached(first)
        precondition(stale == nil && refreshed == avatar.aboutPortraitPNG(bundled))
        let fallback = await cache.refresh(IKUpdateFeed.defaultAvatarURL) { _ in preconditionFailure("Default must stay local") }
        precondition(fallback == nil)
        for url in addresses.dropFirst() { _ = await cache.refresh(url) { _ in jpeg } }
        let expired = await cache.cached(first)
        let newest = await cache.cached(addresses[3])
        precondition(expired == nil && newest == normal)
        try Data("invalid cache".utf8).write(to: file, options: .atomic)
        let damaged = await cache.cached(addresses[3])
        precondition(damaged == nil)
        print("Portrait cache: disk reload, URL isolation, offline/invalid fallback, stale response, default, eviction and corrupt file passed")
    }

    @MainActor static func checkUpdateNotice(file: URL) async throws {
        let address = "https://updates.example.test/api.php"
        precondition(UIImage(named: "icon") != nil, "Use the shipping app icon for the update notice")
        let catalogFile = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: catalogFile) }
        let qq = IKPluginRelease(id: "qqmusic", name: "QQ 音乐", version: "0.6.7", notes: "逐字",
                                 sha256: String(repeating: "a", count: 64), file: "QM-YcLDD-0.6.7.deb")
        let ne = IKPluginRelease(id: "netease", name: "网易云音乐", version: "0.1.1", notes: "逐句",
                                 sha256: String(repeating: "b", count: 64), file: "NE-YcLDD-0.1.1.deb")
        func catalog(_ items: [IKPluginRelease]) -> IKUpdateCenter {
            IKUpdateCenter(pinned: address, build: 113, file: catalogFile, fetch: { _, _ in
                IKUpdateFeed.Manifest(release: nil, plugins: items)
            })
        }
        func pluginLabels(_ catalog: IKUpdateCenter) throws -> String {
            try renderedText(VStack { IKPluginDownloads() }.environmentObject(catalog).frame(width: 320)
                .fixedSize(horizontal: false, vertical: true))
        }
        let initial = catalog([qq, ne])
        let fallback = try pluginLabels(initial)
        precondition(fallback.contains("下载QQ音乐插件QM-YcLDD") && fallback.contains("下载网易云音乐插件NE-YcLDD"), fallback)
        await initial.launch()
        let published = try pluginLabels(initial)
        precondition(published.contains("QM-YcLDD-0.6.7.deb") && published.contains("NE-YcLDD-0.1.1.deb")
                     && !published.contains("下载网易云音乐插件") && !published.contains("下载QQ音乐插件"), published)
        for (present, missing) in [(qq, ne), (ne, qq)] {
            await catalog([present]).launch()
            let reopened = catalog([])
            precondition(reopened.plugins == [present])
            let labels = try pluginLabels(reopened)
            let missingLabel = missing.id == "netease" ? "下载网易云音乐插件NE-YcLDD" : "下载QQ音乐插件QM-YcLDD"
            let presentLabel = present.id == "qqmusic" ? "下载QQ音乐插件" : "下载网易云音乐插件"
            precondition(labels.contains(present.downloadName!) && labels.contains(missingLabel)
                         && !labels.contains(presentLabel), labels)
        }
        print("Rendered plugins: empty, both, cached QQ only and cached NetEase only at 320 pt passed")
        for required in [false, true] {
            let policy = IKUpdateCenter(pinned: address, build: 112, version: "0.7.90", file: file, fetch: { _, _ in
                IKUpdateFeed.Manifest(release: IKRelease(version: "0.7.91", build: 113, required: required,
                          downloadURL: URL(string: "https://updates.example.test/island.tipa")!, notes: IKReleaseNotes.current.joined(separator: "\n")))
            })
            await policy.launch()
            let view = IKUpdateNotice(updates: policy).frame(width: 390, height: 700)
            let text = try renderedText(view)
            guard text.contains("0.7.90→0.7.91"), text.contains("TrollStore"), text.contains("保留设置"),
                  text.contains("下载更新"), !text.contains("updates.example.test"), text.contains("切回已播歌曲"), text.contains("下载入口"), text.contains("跳过此版本") == !required,
                  text.contains("以后再说") == !required, !text.contains("更换站点"),
                  text.contains("当前版本已停止使用") == required, text.contains("重新检查") == required else {
                throw NSError(domain: "Update notice", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
            }
            if let folder = ProcessInfo.processInfo.environment["IK_UPDATE_PREVIEW_DIR"] {
                let preview = IKUpdateNotice(updates: policy).frame(width: 390)
                    .fixedSize(horizontal: false, vertical: true).background(Color(uiColor: .systemBackground))
                let renderer = ImageRenderer(content: preview)
                renderer.scale = 2
                guard let bytes = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
                try bytes.write(to: URL(fileURLWithPath: folder).appendingPathComponent(required ? "强制更新.png" : "可选更新.png"))
            }
            let offer = policy.newer!
            precondition(policy.downloadPage?.absoluteString == "https://updates.example.test/")
            policy.downloadOpened(true, for: offer)
            let reopened = try renderedText(IKUpdateNotice(updates: policy).frame(width: 320)
                .environment(\.dynamicTypeSize, .accessibility1).fixedSize(horizontal: false, vertical: true))
            precondition(reopened.contains("已打开下载页") && reopened.contains("TrollStore"))
            if !required {
                await policy.check(manually: true)
                let about = try renderedText(VStack { IKAboutUpdateInfo(updates: policy, version: "0.7.90 (112)") }.frame(width: 390))
                precondition(about.contains("灵动岛") && !about.contains("灵动岛美化") && !policy.offer && !about.contains("更新接口") && about.contains("检查更新") &&
                             about.contains("查看新版详情") && !about.contains("下载更新") && !about.contains("切回已播歌曲"))
            }
        }
        let longNotes = (1...30).map { "第 \($0) 条更新说明" }.joined(separator: "\n")
        let item = IKRelease(version: "0.8.0", build: 110, required: false, downloadURL: URL(string: address)!, notes: longNotes)
        let long = IKUpdateCenter(pinned: address, build: 104, file: file, fetch: { _, _ in IKUpdateFeed.Manifest(release: item) })
        await long.launch()
        let actions = try renderedText(IKUpdateNotice(updates: long).frame(width: 390).fixedSize(horizontal: false, vertical: true))
        precondition(["TrollStore", "下载更新", "以后再说", "跳过此版本"].allSatisfy(actions.contains))
        func notesSize(_ text: String) -> CGSize {
            let width: CGFloat = 318 // 390 pt sheet minus its horizontal insets and card padding
            let host = UIHostingController(rootView: IKUpdateNotes(text: text).frame(width: width)
                .fixedSize(horizontal: false, vertical: true))
            return host.sizeThatFits(in: CGSize(width: width, height: 720))
        }
        let viewport = notesSize(longNotes)
        let short = notesSize("一条更新")
        precondition(short.height > 0 && short.height < viewport.height && viewport.height <= 150,
                     "Short notes must fit to content and long notes must stay within the card: \(short), \(viewport)")
        let scroll = IKUpdateNotes.Overflow(text: longNotes).makeTextView()
        scroll.frame = CGRect(origin: .zero, size: viewport)
        scroll.layoutIfNeeded()
        let lastLine = scroll.caretRect(for: scroll.endOfDocument)
        precondition(scroll.isScrollEnabled && !scroll.isEditable && scroll.text == longNotes)
        precondition(lastLine.height > 0 && lastLine.midY > scroll.bounds.maxY)
        scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - viewport.height), animated: false)
        scroll.layoutIfNeeded()
        precondition(scroll.bounds.contains(CGPoint(x: lastLine.midX, y: lastLine.midY)) &&
                     scroll.caretRect(for: scroll.beginningOfDocument).maxY < scroll.bounds.minY)
        print("Long release notes: \(Int(viewport.height)) pt viewport, \(Int(scroll.contentSize.height)) pt content, line 30 visible at end")
        print("Rendered update UI: version transition, installation, handoff feedback and optional/mandatory actions passed")
    }

    @MainActor static func main() async throws {
        await checkNavigation()
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let policyFile = fixture.appendingPathExtension("updates")
        defer { try? FileManager.default.removeItem(at: policyFile) }
        try await checkPortrait()
        try await checkUpdateNotice(file: policyFile)
        let store = Store(preferencesPath: fixture.path)
        store.s.beadsEnabled = true
        let hud = HUDRunStatus(read: { .running }, setEnabled: { _ in })
        await hud.refresh(for: .active)
        let stopped = HUDRunStatus(read: { .stopped }, setEnabled: { _ in })
        await stopped.refresh(for: .active)
        try checkDisplayControls(store: store, fixture: fixture, running: hud, stopped: stopped)
        let stage = BeadSample.Stage(frame: CGRect(x: 0, y: 0, width: 361, height: 110))
        var sample = BeadSample(revision: 1, settings: store.s)
        sample.play(in: stage)
        guard let first = stage.beads, first.code == "048210", first.accessibilityHint?.contains("收回") == true else {
            preconditionFailure("The settings preview did not present the sample string")
        }
        sample.play(in: stage)
        precondition(stage.beads === first)
        store.s.codeStyle = 1
        sample.settings = store.s
        sample.play(in: stage)
        guard let reel = stage.beads else { preconditionFailure("Missing reel preview") }
        precondition(first.code == nil && reel.style == .reel)
        sample.play(in: stage)
        precondition(stage.beads === reel)
        sample.revision += 1
        sample.play(in: stage)
        precondition(reel.code == nil && stage.beads !== reel && stage.beads?.style == .reel)
        let choices = BeadPicker.style.choices
        precondition(choices.map(\.1) == ["落珠", "拨轮滚字", "显影", "霓虹", "星轨", "点阵", "信封团子", "水滴小幽灵", "滚滚小锁",
                                         "兔耳躲猫猫", "蝴蝶结丝带", "泡泡糖", "云朵彩旗"])
        for (value, _) in choices {
            store.s.codeStyle = value
            sample.settings = Store(preferencesPath: fixture.path).s
            sample.play(in: stage)
            precondition(stage.beads?.style.rawValue == value && stage.beads?.code == "048210")
        }
        let placements = BeadPicker.placement.choices
        precondition(placements.map(\.1) == ["跟随样式", "岛下方", "顶部角落"])
        for (value, _) in placements {
            store.s.codePlacement = value
            sample.settings = Store(preferencesPath: fixture.path).s
            sample.play(in: stage)
            precondition(stage.beads?.placement.rawValue == value && stage.beads?.style == .pennants)
        }
        precondition(stage.beads?.accessibilityActivate() == true && stage.beads?.accessibilityActivate() == false)
        BeadSample.dismantleUIView(stage, coordinator: ())
        precondition(stage.beads?.code == nil && stage.beads?.superview == nil)
        print("Settings preview: \(choices.count)/\(choices.count) persisted styles, replay, tap dismissal and teardown passed")
        let renderer = ImageRenderer(content: page(store: store, hud: hud))
        renderer.scale = 2
        guard let image = renderer.uiImage, let cgImage = image.cgImage, let png = image.pngData() else {
            throw CocoaError(.fileWriteUnknown)
        }
        // Headless system controls can render as yellow placeholders. Reject
        // these and empty white captures before replacing the evidence file.
        let width = 393, height = width * cgImage.height / cgImage.width
        var preview = [UInt8](repeating: 0, count: width * height * 4)
        let readable = preview.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
            var ink = 0, placeholders = 0
            for i in stride(from: 0, to: bytes.count, by: 4) {
                if bytes[i] < 80 && bytes[i+1] < 80 && bytes[i+2] < 80 { ink += 1 }
                if bytes[i] > 242 && (175...224).contains(bytes[i+1]) && bytes[i+2] < 15 { placeholders += 1 }
            }
            print("Settings pixels: ink=\(ink) placeholder=\(placeholders)")
            return ink > 50 && placeholders < 8
        }
        guard readable else {
            let diagnostics = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
            try png.write(to: diagnostics.appendingPathComponent("rejected.png"))
            throw CocoaError(.fileReadCorruptFile)
        }
        try png.write(to: output)
        print("Bead settings SwiftUI capture: \(Int(image.size.width)) × \(Int(image.size.height)) pt")
    }
}
