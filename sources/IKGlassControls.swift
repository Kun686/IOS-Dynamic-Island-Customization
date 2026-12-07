import SwiftUI
import WebKit

// Each native form owns one local document. Cells supply the geometry and the
// same narrow actions/bindings they used before. The native list owns scrolling.
@available(iOS 16.0, *)
private final class GlassMarker: UIView {
    let key = UUID().uuidString
    var item: [String: Any] = [:]
    var activated: (String, Any?) -> Void = { _, _ in }
    var confirmation = 0
    var accent = "#277bd2"
    private var enabled: Bool { item["disabled"] as? Bool == false }
    private var type: String { item["type"] as? String ?? "" }

    // Keep the accessibility elements in the native list's reading order.
    // A collection view can omit an overlay sibling when enumerating its cells.
    func updateAccessibility() {
        isAccessibilityElement = true
        accessibilityLabel = item["label"] as? String
        var traits: UIAccessibilityTraits = type == "slider" || type == "tabs" || type == "select" ? .adjustable : .button
        if item["selected"] as? Bool == true { traits.insert(.selected) }
        if !enabled { traits.insert(.notEnabled) }
        accessibilityTraits = traits
        if type == "switch" {
            accessibilityValue = (item["value"] as? Bool == true) ? "开" : "关"
        } else if let choices = item["choices"] as? [String], let raw = item["value"] as? String,
                  let i = Int(raw), choices.indices.contains(i) {
            accessibilityValue = choices[i]
        } else {
            accessibilityValue = item["displayValue"] as? String ?? item["detail"] as? String
        }
    }
    override func accessibilityActivate() -> Bool {
        guard enabled else { return false }
        switch type {
        case "button": activated("press", nil)
        case "switch": activated("change", !(item["value"] as? Bool ?? false))
        default: return false
        }
        return true
    }
    override func accessibilityIncrement() { adjust(by: 1) }
    override func accessibilityDecrement() { adjust(by: -1) }
    private func adjust(by direction: Int) {
        guard enabled else { return }
        if let choices = item["choices"] as? [String], let raw = item["value"] as? String,
           let i = Int(raw), choices.indices.contains(i + direction) {
            activated("change", String(i + direction))
        } else if type == "slider", let value = item["value"] as? Double, let step = item["step"] as? Double,
                  let low = item["min"] as? Double, let high = item["max"] as? Double {
            activated("change", max(low, min(high, value + Double(direction) * step)))
        }
    }
    weak var canvas: GlassCanvas?

    func attach() {
        var ancestor = superview
        while let view = ancestor {
            if let scroll = view as? UIScrollView, window != nil {
                if canvas?.superview !== scroll {
                    detach()
                    let page = scroll.subviews.compactMap { $0 as? GlassCanvas }.first ?? GlassCanvas(in: scroll)
                    canvas = page
                    page.markers.add(self)
                }
                canvas?.invalidateRows()
                return
            }
            ancestor = view.superview
        }
        detach()
    }

    func detach() {
        canvas?.remove(self)
        canvas = nil
    }

    override func didMoveToWindow() { super.didMoveToWindow(); attach() }
    override func layoutSubviews() { super.layoutSubviews(); attach() }
}

@available(iOS 16.0, *)
private final class GlassMessages: NSObject, WKScriptMessageHandler {
    weak var page: GlassCanvas?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, message.webView === page,
              let url = message.frameInfo.request.url, url == page?.entry,
              let body = message.body as? [String: Any], let event = body["event"] as? String else { return }
        page?.receive(event, id: body["id"] as? String, value: body["value"], epoch: body["epoch"] as? Int)
    }
}

@available(iOS 16.0, *)
private final class GlassCanvas: WKWebView, WKNavigationDelegate {
    let markers = NSHashTable<GlassMarker>.weakObjects()
    let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "GlassSettings")
    private var observations: [NSKeyValueObservation] = []
    private var ready = false
    private var mounted = false
    private var opticsFailed = false
    private var sequence = 0
    private var documentGeneration = 0
    private var failures = 0
    private var sentFrames: [Int:[String:CGRect]] = [:]
    private var mountedFrames: [String:CGRect] = [:]
    private var canvasFailed = false
    private var recoveryTimer: DispatchWorkItem?
    private var recoveryButton: UIButton?
    private var pending = false
    private var sending = false
    private var menuOpen = false
    private weak var dragged: GlassMarker?
    private weak var contact: GlassMarker?
    private var dragStart: Double?
    private var dragChanged = false
    private var inputEpoch = 0
    private var needsRecoveryOnReturn = false
    private var last: Data?
    private var scroll: UIScrollView? { superview as? UIScrollView }

    init(in scroll: UIScrollView) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let messages = GlassMessages()
        config.userContentController.add(messages, name: "settings")
        super.init(frame: scroll.bounds, configuration: config)
        messages.page = self
        accessibilityElementsHidden = true
        navigationDelegate = self
        isOpaque = false
        backgroundColor = .clear
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.isScrollEnabled = false
        scrollView.bounces = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scroll.addSubview(self)
        scroll.panGestureRecognizer.addTarget(self, action: #selector(listPanned(_:)))
        observations = [
            scroll.observe(\.contentOffset) { [weak self] _, _ in self?.align() },
            scroll.observe(\.bounds) { [weak self] _, _ in self?.align() },
            scroll.observe(\.contentSize) { [weak self] _, _ in self?.invalidateRows() },
            scrollView.observe(\.contentSize) { [weak self] _, _ in self?.align() }
        ]
        reloadPage()
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func listPanned(_ pan: UIPanGestureRecognizer) {
        guard pan.state == .began else { return }
        inputEpoch += 1
        cancelContact()
        invalidateRows()
    }
    private func cancelContact() {
        if dragChanged, let start = dragStart { dragged?.activated("change", start) }
        let marker = contact
        endDrag()
        contact = nil
        marker?.confirmation += 1
        invalidateRows()
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil && needsRecoveryOnReturn { showRecovery() }
    }
    private func reloadPage() {
        needsRecoveryOnReturn = false
        endDrag()
        recoveryTimer?.cancel()
        recoveryButton?.removeFromSuperview()
        recoveryButton = nil
        mounted = false
        canvasFailed = false
        opticsFailed = false
        failures = 0
        documentGeneration += 1
        sentFrames.removeAll()
        mountedFrames.removeAll()
        sending = false
        ready = false
        menuOpen = false
        last = nil
        let timeout = DispatchWorkItem { [weak self] in self?.showRecovery() }
        recoveryTimer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
        if let entry { loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent()) }
    }
    private func showRecovery() {
        guard !mounted || canvasFailed || opticsFailed else { return }
        needsRecoveryOnReturn = window == nil
        guard window != nil, recoveryButton == nil else { return }
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.tinted()
        config.title = canvasFailed ? "玻璃绘图不可用，点此重试" :
            opticsFailed ? "未收到玻璃首帧，点此重试" : "设置控件加载失败，点此重试"
        button.configuration = config
        button.addAction(UIAction { [weak self] _ in self?.reloadPage() }, for: .touchUpInside)
        addSubview(button)
        recoveryButton = button
        accessibilityElementsHidden = false
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        recoveryButton?.frame = CGRect(x: 10, y: safeAreaInsets.top + 8, width: max(0, bounds.width - 20), height: 48)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showRecovery()
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showRecovery()
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { reloadPage() }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(action.targetFrame?.isMainFrame == true && action.request.url == entry ? .allow : .cancel)
    }

    // The two scroll layers share a content origin. During rubber-banding the
    // page stays with the cells, while the native scroller handles the overshoot.
    private func align() {
        guard let scroll else { return }
        let inset = scroll.adjustedContentInset
        let size = CGSize(width: scroll.bounds.width, height: max(1, scroll.bounds.height-inset.top-inset.bottom))
        let y = max(0, min(scroll.contentOffset.y + inset.top, scroll.contentSize.height - size.height))
        let target = CGRect(origin: CGPoint(x: 0, y: y), size: size)
        if frame != target { frame = target }
        let offset = CGPoint(x: 0, y: max(0, min(y, scrollView.contentSize.height-size.height)))
        if scrollView.contentOffset != offset { scrollView.contentOffset = offset }
        if scroll.subviews.last !== self { scroll.bringSubviewToFront(self) }
        invalidateRows()
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        invalidateRows()
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if let recoveryButton, recoveryButton.frame.contains(point) { return true }
        guard mounted, bounds.contains(point) else { return false }
        return menuOpen || markers.allObjects.contains { marker in
            marker.window != nil && marker.bounds.contains(marker.convert(point, from: self))
        }
    }
    func remove(_ marker: GlassMarker) {
        if dragged === marker { endDrag() }
        markers.remove(marker)
        invalidateRows()
    }
    private func clearRecovery() {
        needsRecoveryOnReturn = false
        recoveryButton?.removeFromSuperview()
        recoveryButton = nil
        accessibilityElementsHidden = true
    }
    private func endDrag() {
        dragged?.activated("end", nil)
        dragged = nil
        dragStart = nil
        dragChanged = false
    }
    func receive(_ event: String, id: String?, value: Any?, epoch: Int?) {
        if event == "ready" { ready = true; last = nil; align(); return }
        if event == "rendererFailure" {
            canvasFailed = true
            cancelContact()
            showRecovery()
            return
        }
        if event == "optics" {
            opticsFailed = value as? Bool == false
            if opticsFailed { showRecovery() }
            else if mounted && !canvasFailed { clearRecovery() }
            return
        }
        if event == "mounted" {
            guard let version = value as? Int, let frames = sentFrames[version] else { return }
            mountedFrames = frames
            sentFrames = sentFrames.filter { $0.key > version }
            mounted = true
            recoveryTimer?.cancel()
            if !canvasFailed && !opticsFailed { clearRecovery() }
            return
        }
        if event == "popup" { menuOpen = value as? Bool == true; return }
        guard ready, let scroll, let marker = markers.allObjects.first(where: { $0.key == id }) else { return }
        let current = marker.convert(marker.bounds, to: scroll)
        let panning = scroll.panGestureRecognizer.state
        guard !requiresUnavailableCanvas(marker) else { return }
        guard epoch == inputEpoch, panning != .began, panning != .changed,
              marker.window != nil, marker.item["disabled"] as? Bool == false,
              scroll.bounds.intersects(current), let shown = mountedFrames[marker.key],
              abs(shown.midX-current.midX) < 1, abs(shown.midY-current.midY) < 1 else {
            if contact === marker { cancelContact() } else { marker.confirmation += 1; invalidateRows() }
            return
        }
        if event == "cancel" {
            if contact === marker { cancelContact() }
            return
        }
        if event == "end" {
            if dragged === marker { endDrag() }
            if contact === marker { contact = nil }
            return
        }
        if event == "contact" { contact = marker; return }
        if event == "begin" && marker.item["type"] as? String == "slider" {
            if dragged !== marker {
                endDrag()
                dragged = marker
                contact = marker
                dragStart = marker.item["value"] as? Double
                marker.activated(event, value)
            }
        } else if event == "press" || event == "change" {
            if dragged === marker { dragChanged = true }
            else if contact === marker { contact = nil }
            marker.activated(event, value)
            if marker.item["confirmedSwitch"] as? Bool == true {
                marker.confirmation += 1
                invalidateRows()
            }
        }
    }
    private func requiresUnavailableCanvas(_ marker: GlassMarker) -> Bool {
        guard canvasFailed, let type = marker.item["type"] as? String else { return false }
        return type == "slider" || type == "switch"
    }
    func invalidateRows() {
        guard ready, !pending else { return }
        pending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pending = false
            self.render()
        }
    }
    private func render() {
        guard ready, !sending, let scroll else { return }
        if scroll.subviews.last !== self { scroll.bringSubviewToFront(self) }
        let nearby = scroll.bounds.insetBy(dx: 0, dy: -120)
        let markers = self.markers.allObjects
        var frames: [String:CGRect] = [:]
        let items: [[String:Any]] = markers.compactMap { marker in
            let rect = marker.convert(marker.bounds, to: scroll)
            guard marker.window != nil, !rect.isEmpty, nearby.intersects(rect) else { return nil }
            var item = marker.item
            frames[marker.key] = rect
            item["id"] = marker.key
            item["confirmation"] = marker.confirmation
            if requiresUnavailableCanvas(marker) { item["drawingUnavailable"] = true }
            item["x"] = rect.minX
            item["y"] = rect.minY
            item["w"] = rect.width
            item["h"] = rect.height
            return item
        }.sorted { lhs, rhs in
            let left = (lhs["y"] as? CGFloat ?? 0, lhs["x"] as? CGFloat ?? 0)
            let right = (rhs["y"] as? CGFloat ?? 0, rhs["x"] as? CGFloat ?? 0)
            return left < right
        }
        let surface = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection)
        var page: [String:Any] = ["epoch": inputEpoch, "items": items, "height": max(scroll.bounds.height, scroll.contentSize.height),
            "surface": Color(uiColor: surface).hexString, "accent": markers.first?.accent ?? "#277bd2", "dark": traitCollection.userInterfaceStyle == .dark]
        guard let data = try? JSONSerialization.data(withJSONObject: page, options: [.sortedKeys]), data != last else { return }
        last = data
        sequence += 1
        page["sequence"] = sequence
        sentFrames = sentFrames.filter { $0.key >= sequence - 4 }
        sentFrames[sequence] = frames
        let generation = documentGeneration
        sending = true
        callAsyncJavaScript("window.showSettings(page)", arguments: ["page": page], in: nil, in: .page) { [weak self] result in
            guard let self, self.documentGeneration == generation else { return }
            self.sending = false
            if case .failure = result {
                self.last = nil
                self.failures += 1
                if self.failures == 1 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.invalidateRows() }
                } else {
                    self.mounted = false
                    self.ready = false
                    self.endDrag()
                    self.showRecovery()
                }
                return
            }
            self.failures = 0
            self.invalidateRows()
        }
    }
}

@available(iOS 16.0, *)
private struct GlassAnchor: UIViewRepresentable {
    @Environment(\.isEnabled) private var enabled
    @EnvironmentObject private var store: Store
    var item: [String:Any]
    var handle: (String,Any?) -> Void
    init(_ item: [String:Any], handle: @escaping (String,Any?) -> Void) {
        self.item = item; self.handle = handle
    }
    func makeUIView(context: Context) -> GlassMarker {
        let view = GlassMarker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        return view
    }
    func updateUIView(_ view: GlassMarker, context: Context) {
        view.item = item
        view.item["disabled"] = !enabled
        view.accent = store.s.accent
        view.activated = handle
        view.updateAccessibility()
        view.attach()
    }
    static func dismantleUIView(_ view: GlassMarker, coordinator: ()) { view.detach() }
}

@available(iOS 16.0, *)
struct IKGlassToggle: View {
    var title: String
    @Binding var isOn: Bool
    var compact: Bool
    var confirmed: Bool
    init(_ title: String, isOn: Binding<Bool>, compact: Bool = false, confirmed: Bool = false) {
        self.confirmed = confirmed
        self.title = title; _isOn = isOn; self.compact = compact
    }
    var body: some View {
        GlassAnchor(["type":"switch","label":title,"value":isOn,"compact":compact,"confirmedSwitch":confirmed]) { event, raw in
            if event == "change", let value = raw as? Bool, isOn != value { isOn = value }
        }
        .frame(minHeight: 48)
        .frame(maxWidth: compact ? 70 : .infinity)
    }
}

@available(iOS 16.0, *)
struct IKGlassChoice<Value: Hashable>: View {
    var title: String
    @Binding var choice: Value
    var options: [(String,Value)]
    var menu: Bool
    init(_ title: String, selection: Binding<Value>, _ options: [(String,Value)], menu: Bool = false) {
        self.title = title; _choice = selection; self.options = options; self.menu = menu
    }
    var body: some View {
        GlassAnchor(["type":menu ? "select" : "tabs","label":title,
                     "value":String(options.firstIndex { $0.1 == choice } ?? -1),"choices":options.map { $0.0 }]) { event, raw in
            if event == "change", let str = raw as? String, let i = Int(str), options.indices.contains(i) {
                choice = options[i].1
            }
        }.frame(height: menu ? 80 : 48)
    }
}

@available(iOS 16.0, *)
struct IKGlassSlider: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var displayValue: String
    var edit: (Bool) -> Void
    var body: some View {
        GlassAnchor(["type":"slider","label":title,"value":value,"min":range.lowerBound,"max":range.upperBound,"step":step,"displayValue":displayValue]) { event, raw in
            switch event {
            case "begin": edit(true)
            case "end": edit(false)
            case "change":
                guard let number = raw as? Double, number.isFinite, range.contains(number) else { return }
                let snapped = range.lowerBound + ((number-range.lowerBound)/step).rounded()*step
                let next = min(range.upperBound,max(range.lowerBound,snapped))
                if next != value { value = next }
            default: break
            }
        }.frame(height: 40)
    }
}

@available(iOS 16.0, *)
struct IKActionButton: View {
    enum Kind { case primary, secondary, destructive }
    let title: String
    var systemImage: String?
    var kind: Kind
    var iconColor: Color?
    var selected: Bool?
    var compact: Bool
    var detail: String
    var navigation: Bool
    var fill: String?
    var action: () -> Void
    @EnvironmentObject private var store: Store
    init(_ title: String, systemImage: String? = nil, kind: Kind = .secondary, compact: Bool = false,
         detail: String = "", navigation: Bool = false, fill: String? = nil, iconColor: Color? = nil, selected: Bool? = nil, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.kind = kind; self.compact = compact
        self.detail = detail; self.navigation = navigation; self.fill = fill; self.iconColor = iconColor; self.selected = selected; self.action = action
    }
    var body: some View {
        var item: [String:Any] = ["type":"button","label":title,"detail":detail,"compact":compact,"navigation":navigation]
        item["selected"] = selected
        item["tint"] = fill ?? (kind == .destructive ? "#f2adb4" : kind == .primary ? store.s.accent : nil)
        if let systemImage { item["icon"] = Self.symbol(systemImage, tint: iconColor) }
        return GlassAnchor(item) { event, _ in if event == "press" { action() } }
            .frame(minWidth: compact ? 60 : nil, maxWidth: compact ? 88 : .infinity, minHeight: 48)
    }
    private static let images = NSCache<NSString, NSString>()
    private static func symbol(_ name: String, tint: Color?) -> String? {
        let cacheKey = (name + (tint?.hexString ?? "")) as NSString
        if let cached = images.object(forKey: cacheKey) { return cached as String }
        guard let image = UIImage(systemName: name)?.withTintColor(tint.map { UIColor($0) } ?? .darkGray, renderingMode: .alwaysOriginal),
              let data = image.pngData() else { return nil }
        let uri = "data:image/png;base64," + data.base64EncodedString()
        images.setObject(uri as NSString, forKey: cacheKey)
        return uri
    }
}

@available(iOS 16.0, *)
struct IKGlassLink<Destination: View>: View {
    let title: String
    var detail: String
    var icon: String?
    var color: Color?
    @ViewBuilder var destination: () -> Destination
    @State private var active = false
    init(_ title: String, detail: String = "", icon: String? = nil, color: Color? = nil, @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title; self.detail = detail; self.icon = icon; self.color = color; self.destination = destination
    }
    var body: some View {
        IKActionButton(title, systemImage: icon, detail: detail, navigation: true, iconColor: color) { active = true }
            .background(NavigationLink(isActive: $active, destination: destination) { EmptyView() }.hidden())
    }
}

@available(iOS 16.0, *)
struct IKGlassColor: View {
    let title: String
    @Binding var hex: String
    @State private var open = false
    init(_ title: String, hex: Binding<String>) { self.title = title; _hex = hex }
    var body: some View {
        IKActionButton(title, detail: hex, fill: hex) { open = true }
            .sheet(isPresented: $open) { GlassColorSheet(hex: $hex, close: {open = false}) }
    }
}

@available(iOS 16.0, *)
private struct GlassColorSheet: UIViewControllerRepresentable {
    @Binding var hex: String
    var close: () -> Void
    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var parent: GlassColorSheet
        init(_ parent: GlassColorSheet) { self.parent = parent }
        func colorPickerViewControllerDidSelectColor(_ viewController: UIColorPickerViewController) {
            parent.hex = Color(uiColor: viewController.selectedColor).hexString
        }
        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { parent.close() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let controller = UIColorPickerViewController()
        controller.supportsAlpha = false
        controller.selectedColor = UIColor(Color(hex: hex))
        controller.delegate = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: UIColorPickerViewController, context: Context) { context.coordinator.parent = self }
}
