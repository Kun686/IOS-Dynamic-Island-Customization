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
    @MainActor static func pageText(store: Store, hud: HUDRunStatus) throws -> String {
        let data = NSMutableData()
        let renderer = ImageRenderer(content: page(store: store, hud: hud))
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
        return text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }

    @MainActor static func checkCopyControls(store: Store, fixture: URL, running: HUDRunStatus, stopped: HUDRunStatus) throws {
        guard let environment = IKBeadCopyEnvironment(),
              let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String else {
            fatalError("Missing harness build or system version")
        }
        precondition(store.s.beadTapCopy && store.s.beadCopyVerifiedEnvironment.isEmpty, "Fresh install defaults")
        for saved in ["", "previous-build/" + UIDevice.current.systemVersion, build + "/previous-system", environment] {
            store.s.beadCopyVerifiedEnvironment = saved
            for enabled in [true, false] {
                store.s.beadTapCopy = enabled
                let reopened = Store(preferencesPath: fixture.path)
                precondition(reopened.s.beadTapCopy == enabled && reopened.s.beadCopyVerifiedEnvironment == saved,
                             "Copy choice and validation result must persist independently")
                for status in [running, stopped] {
                    let text = try pageText(store: reopened, hud: status)
                    precondition(text.contains("触感反馈"), "Rendered form did not include the privacy controls")
                    guard text.contains("点按复制") else {
                        fputs("FAIL missing 点按复制 row (running=\(status.state == .running), enabled=\(enabled))\n", stderr)
                        exit(1)
                    }
                    precondition(text.contains("始终在灵动岛前台复制") == enabled)
                    precondition(reopened.s.usesForegroundCodeCopy == (saved != environment))
                    precondition(text.contains("测试复制示例号码") == (status.state == .running),
                                 "Only a running HUD can present the sample")
                    precondition(text.contains("单独测试悬浮窗复制") == (status.state == .running),
                                 "The background-only test is accessible before starting a sample")
                    precondition(text.contains("已验证跨应用复制") == (enabled && saved == environment),
                                 "The footer must reflect the current build and system")
                    precondition(text.contains("只会收回") == !enabled, "Describe the saved opt-out on reopening")
                }
            }
        }
        store.s.beadCopyVerifiedEnvironment = ""
        store.s.beadTapCopy = true
        store.s.beadCopyInForeground = true
        let foreground = Store(preferencesPath: fixture.path)
        precondition(foreground.s.beadCopyInForeground && foreground.s.beadCopyVerifiedEnvironment.isEmpty)
        let foregroundPage = try pageText(store: foreground, hud: running)
        precondition(foregroundPage.contains("尝试返回刚才的应用") && foregroundPage.contains("手动切回粘贴"))
        precondition(!foregroundPage.contains("单独测试悬浮窗复制"))
        store.s.beadCopyInForeground = false
        print("Copy settings: row visible in 16/16 states; opt-out persists on reopen; sample button and footer passed")
    }

    @MainActor static func main() async throws {
        await checkNavigation()
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let store = Store(preferencesPath: fixture.path)
        store.s.beadsEnabled = true
        let hud = HUDRunStatus(read: { .running }, setEnabled: { _ in })
        await hud.refresh(for: .active)
        let stopped = HUDRunStatus(read: { .stopped }, setEnabled: { _ in })
        await stopped.refresh(for: .active)
        try checkCopyControls(store: store, fixture: fixture, running: hud, stopped: stopped)
        let stage = BeadSample.Stage(frame: CGRect(x: 0, y: 0, width: 361, height: 110))
        var sample = BeadSample(revision: 1, settings: store.s)
        sample.play(in: stage)
        guard let first = stage.beads, first.code == "048210", first.demonstratesCopy else {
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
        stage.beads?.onTap?()
        precondition(stage.beads?.accessibilityLabel == "动效预览")
        BeadSample.dismantleUIView(stage, coordinator: ())
        precondition(stage.beads?.code == nil && stage.beads?.superview == nil)
        print("Settings preview: \(choices.count)/\(choices.count) persisted styles, replay, preview-only receipt and teardown passed")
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
