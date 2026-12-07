import SwiftUI
import WebKit

struct GlassRecoveryNotice {
    static let changed = Notification.Name("IKGlassSettingsRecovery")
    let page: UUID
    let code: String?
    let retry: () -> Void
}

@available(iOS 16.0, *)
private final class NativeChoiceButton: UIButton {
    private(set) var menuOpen = false
    var menuClosed: (() -> Void)?
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        menuOpen = true
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: UIContextMenuInteractionAnimating?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        let closed = { [weak self] in self?.menuOpen = false; self?.menuClosed?() }
        if let animator { animator.addCompletion { closed() } } else { DispatchQueue.main.async { closed() } }
    }
}

// Each native form owns one local document. Cells supply the geometry and the
// same narrow actions/bindings they used before. The native list owns scrolling.
@available(iOS 16.0, *)
final class GlassMarker: UIView {
    let key = UUID().uuidString
    var item: [String: Any] = [:]
    var activated: (String, Any?) -> Void = { _, _ in }
    var confirmation = 0
    var accent = "#277bd2"
    private var enabled: Bool { item["disabled"] as? Bool == false }
    private var type: String { item["type"] as? String ?? "" }
    private let row = UIStackView()
    private let titleLabel = UILabel()
    private var control: UIControl?
    private var installedType = ""
    private var sliderEditing = false
    private var options: [String] = []
    var usesGlass: Bool { row.isHidden }

    override init(frame: CGRect) {
        super.init(frame: frame)
        row.alignment = .center
        row.spacing = 8
        row.accessibilityElementsHidden = true
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 2
        addSubview(row)
    }
    required init?(coder: NSCoder) { fatalError() }

    // Native and web controls dispatch through the same binding. Keep this
    // control mounted and up to date even while a confirmed glass row owns input.
    func updateNativeControl() {
        if type != installedType {
            finishNativeDrag()
            row.arrangedSubviews.forEach { $0.removeFromSuperview() }
            options = []
            installedType = type
            switch type {
            case "switch":
                let toggle = UISwitch()
                toggle.addTarget(self, action: #selector(toggleChanged(_:)), for: .valueChanged)
                row.addArrangedSubview(titleLabel)
                toggle.setContentHuggingPriority(.required, for: .horizontal)
                control = toggle
            case "slider":
                let slider = UISlider()
                slider.addTarget(self, action: #selector(startNativeDrag), for: .touchDown)
                slider.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
                slider.addTarget(self, action: #selector(finishNativeDrag), for: [.touchUpInside,.touchUpOutside,.touchCancel])
                control = slider
            case "tabs":
                let segments = UISegmentedControl()
                segments.addTarget(self, action: #selector(segmentChanged(_:)), for: .valueChanged)
                control = segments
            default:
                let button: UIButton
                if type == "select" {
                    let picker = NativeChoiceButton(type: .system)
                    picker.menuClosed = { [weak self] in self?.canvas?.invalidateRows() }
                    picker.showsMenuAsPrimaryAction = true
                    button = picker
                }
                else {
                    button = UIButton(type: .system)
                    button.addTarget(self, action: #selector(press), for: .touchUpInside)
                }
                control = button
            }
            if let control { row.addArrangedSubview(control) }
        }
        control?.isEnabled = enabled
        let label = item["label"] as? String ?? ""
        let choices = item["choices"] as? [String] ?? []
        let index = Int(item["value"] as? String ?? "") ?? -1
        if let toggle = control as? UISwitch {
            titleLabel.text = item["compact"] as? Bool == true ? nil : label
            toggle.isOn = item["value"] as? Bool == true
        } else if let slider = control as? UISlider {
            slider.minimumValue = Float(item["min"] as? Double ?? 0)
            slider.maximumValue = Float(item["max"] as? Double ?? 1)
            if !slider.isTracking { slider.value = Float(item["value"] as? Double ?? 0) }
        } else if let segments = control as? UISegmentedControl {
            if choices != options {
                segments.removeAllSegments()
                for (idx, name) in choices.enumerated() { segments.insertSegment(withTitle: name, at: idx, animated: false) }
                options = choices
            }
            segments.selectedSegmentIndex = index
        } else if let button = control as? UIButton {
            var config = UIButton.Configuration.tinted()
            config.title = label
            config.subtitle = item["detail"] as? String
            if type == "select" {
                config.subtitle = choices.indices.contains(index) ? choices[index] : nil
                button.menu = UIMenu(children: choices.enumerated().map { idx, name in
                    UIAction(title: name, state: idx == index ? .on : .off) { [weak self] _ in
                        self?.deliver("change", String(idx))
                    }
                })
            }
            if let tint = item["tint"] as? String { config.baseForegroundColor = .label; config.baseBackgroundColor = UIColor(Color(hex:tint)) }
            if item["selected"] as? Bool == true { config.image = UIImage(systemName: "checkmark"); config.imagePadding = 5 }
            button.configuration = config
        }
    }
    func showGlass(_ available: Bool) {
        row.isHidden = available && !sliderEditing && control?.isTracking != true && control?.isHighlighted != true
            && (control as? NativeChoiceButton)?.menuOpen != true
    }
    private func deliver(_ event: String, _ value: Any? = nil) {
        guard enabled, !usesGlass else { return }
        activated(event, value)
    }
    @objc private func press() { deliver("press") }
    @objc private func toggleChanged(_ toggle: UISwitch) {
        let proposed = toggle.isOn
        if item["confirmedSwitch"] as? Bool == true { toggle.isOn = item["value"] as? Bool == true }
        deliver("change", proposed)
    }
    @objc private func segmentChanged(_ segments: UISegmentedControl) { deliver("change", String(segments.selectedSegmentIndex)) }
    @objc private func sliderChanged(_ slider: UISlider) {
        let low = item["min"] as? Double ?? 0
        let high = item["max"] as? Double ?? 1
        deliver("change", min(high, max(low, Double(slider.value))))
    }
    @objc private func startNativeDrag() {
        guard enabled, !sliderEditing else { return }
        sliderEditing = true
        deliver("begin")
    }
    @objc private func finishNativeDrag() {
        guard sliderEditing else { return }
        sliderEditing = false
        activated("end", nil)
        canvas?.invalidateRows()
    }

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
    fileprivate weak var canvas: GlassCanvas?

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
        finishNativeDrag()
        showGlass(false)
        canvas?.remove(self)
        canvas = nil
    }

    override func didMoveToWindow() { super.didMoveToWindow(); attach() }
    override func layoutSubviews() { super.layoutSubviews(); row.frame = bounds; attach() }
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

// Match visual ownership to the exact layout and component instance committed
// by React. A late draw notification may only change its own commit.
struct GlassPagePaint {
    struct Row {
        let rect: CGRect
        let confirmation: Int
    }
    private var pending: [Int:[String:Row]] = [:]
    private var frames: [String:Row] = [:]
    private var drawn = Set<String>()
    private(set) var sequence = -1
    mutating func submitted(_ number: Int, rows: [String:Row]) {
        pending = pending.filter { $0.key >= number - 4 }
        pending[number] = rows
    }
    mutating func commit(_ number: Int, ids: [String]) -> Bool {
        guard number > sequence, let rows = pending[number] else { return false }
        sequence = number
        frames = rows
        pending = pending.filter { $0.key > number }
        update(number, ids: ids)
        return true
    }
    mutating func update(_ number: Int, ids: [String]) {
        guard number == sequence else { return }
        drawn = Set(ids).intersection(frames.keys)
    }
    static func aligned(origin: CGPoint, offset: CGPoint) -> Bool {
        abs(origin.x-offset.x)<0.5 && abs(origin.y-offset.y)<0.5
    }
    func owns(_ id: String, rect: CGRect, confirmation: Int) -> Bool {
        guard drawn.contains(id), let row = frames[id] else { return false }
        return row.confirmation == confirmation && row.rect.equalTo(rect)
    }
}

@available(iOS 16.0, *)
struct GlassProcessRecovery {
    private var lastAttempt: TimeInterval?
    mutating func takeRetry(visible: Bool, active: Bool, now: TimeInterval) -> Bool {
        guard visible, active, lastAttempt.map({ now - $0 >= 30 }) ?? true else { return false }
        lastAttempt = now
        return true
    }
}

@available(iOS 16.0, *)
private final class GlassCanvas: WKWebView, WKNavigationDelegate {
    let markers = NSHashTable<GlassMarker>.weakObjects()
    let entry = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "GlassSettings")
    private var observations: [NSKeyValueObservation] = []
    private var ready = false
    private var mounted = false
    private let visibleGlass = CAShapeLayer()
    private var paint = GlassPagePaint()
    func submitLayout(_ number: Int, rows: [String:GlassPagePaint.Row]) { paint.submitted(number, rows:rows) }
    private var failed = false
    private var logged = Set<String>()
    private let pageID = UUID()
    private var issue: String?
    private var sequence = 0
    private var documentGeneration = 0
    private var failures = 0
    private var canvasFailed = false
    private var recoveryTimer: DispatchWorkItem?
    private var processRecovery = GlassProcessRecovery()
    private var pageNavigation: WKNavigation?
    private var maskRects: [CGRect]?
    private var pending = false
    private var sending = false
    private var menuOpen = false
    private weak var dragged: GlassMarker?
    private weak var contact: GlassMarker?
    private var dragStart: Double?
    private var dragChanged = false
    private var inputEpoch = 0
    private var popupOwner: String?
    private var last: Data?
    private var scroll: UIScrollView? { superview as? UIScrollView }

    init(in scroll: UIScrollView) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let messages = GlassMessages()
        config.userContentController.add(messages, name: "settings")
        config.userContentController.addUserScript(WKUserScript(source: """
            const glassFault = (kind, line = 0) =>
              window.webkit.messageHandlers.settings.postMessage({event:'fault',value:{kind,line}});
            window.addEventListener('error', e => glassFault('script', e.lineno));
            window.addEventListener('unhandledrejection', () => glassFault('promise'));
            document.addEventListener('webglcontextlost', () => glassFault('context'), true);
            """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        super.init(frame: scroll.bounds, configuration: config)
        messages.page = self
        accessibilityElementsHidden = true
        navigationDelegate = self
        visibleGlass.path = CGMutablePath()
        layer.mask = visibleGlass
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
            scrollView.observe(\.contentOffset) { [weak self] _, _ in self?.updateOwnership() },
            scrollView.observe(\.contentSize) { [weak self] _, _ in self?.align() }
        ]
        NotificationCenter.default.addObserver(self, selector: #selector(returnedToForeground(_:)),
                                               name: UIApplication.didBecomeActiveNotification, object: nil)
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
        if window == nil { publishNotice(nil) }
        else if failed && issue == "process" {
            if !recoverVisibleProcess() { publishNotice("process") }
        } else if failed { reloadPage() }
        else if let issue { publishNotice(issue) }
    }
    private func reloadPage() {
        if issue != nil { issue = nil; publishNotice(nil) }
        endDrag()
        inputEpoch += 1
        contact = nil
        failed = false
        canvasFailed = false
        failures = 0
        documentGeneration += 1
        sending = false
        ready = false
        resetPresentation()
        last = nil
        watchForCommit()
        if let entry { pageNavigation = loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent()) }
        else { fail("file") }
    }
    private func watchForCommit() {
        recoveryTimer?.cancel()
        let timeout = DispatchWorkItem { [weak self] in self?.fail("timeout") }
        recoveryTimer = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)
    }
    private func report(_ code: String) {
        if logged.insert(code).inserted { IKPrefs.log("GlassSettings " + code) }
        if issue != code {
            issue = code
            if window != nil { publishNotice(code) }
        }
    }
    private func publishNotice(_ code: String?) {
        let notice = GlassRecoveryNotice(page: pageID, code: code, retry: { [weak self] in self?.reloadPage() })
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: GlassRecoveryNotice.changed, object: notice)
        }
    }
    private func resetPresentation() {
        mounted = false
        menuOpen = false
        popupOwner = nil
        paint = GlassPagePaint()
        updateOwnership()
    }
    private func fail(_ code: String) {
        report(code)
        failed = true
        ready = false
        recoveryTimer?.cancel()
        documentGeneration += 1
        cancelContact()
        resetPresentation()
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if navigation === pageNavigation && (error as NSError).code != NSURLErrorCancelled { fail("navigation") }
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if navigation === pageNavigation && (error as NSError).code != NSURLErrorCancelled { fail("load") }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        fail("process")
        recoverVisibleProcess()
    }
    @objc private func returnedToForeground(_ note: Notification) { recoverVisibleProcess() }
    @discardableResult private func recoverVisibleProcess() -> Bool {
        guard failed, issue == "process",
              processRecovery.takeRetry(visible: window != nil, active: UIApplication.shared.applicationState == .active,
                                        now: ProcessInfo.processInfo.systemUptime) else { return false }
        reloadPage()
        return true
    }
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
        updateOwnership()
        invalidateRows()
    }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        invalidateRows()
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard mounted, viewportAligned, bounds.contains(point) else { return false }
        return menuOpen || markers.allObjects.contains { marker in
            marker.usesGlass && matchesFrame(marker) && marker.bounds.contains(marker.convert(point, from: self))
        }
    }
    private func matchesFrame(_ marker: GlassMarker) -> Bool {
        guard let scroll, marker.window != nil else { return false }
        return paint.owns(marker.key, rect: marker.convert(marker.bounds, to: scroll), confirmation: marker.confirmation)
    }
    private var viewportAligned: Bool {
        guard let scroll else { return false }
        let origin = convert(bounds.origin, to: scroll)
        return GlassPagePaint.aligned(origin:origin,offset:scrollView.contentOffset)
    }
    // The same decision reveals pixels and routes input. The web view can
    // render while masked; a late old frame cannot obscure a recycled cell.
    fileprivate func updateOwnership() {
        var rects: [CGRect] = []
        var hasOwner = false
        let active = mounted && viewportAligned
        for marker in markers.allObjects {
            marker.showGlass(active && matchesFrame(marker) && !requiresUnavailableCanvas(marker))
            if marker.usesGlass {
                rects.append(marker.convert(marker.bounds, to: self))
                if marker.key == popupOwner { hasOwner = true }
            }
        }
        if let dragged, !dragged.usesGlass { endDrag() }
        menuOpen = popupOwner != nil && hasOwner
        if menuOpen { rects = [bounds] }
        if maskRects == rects && visibleGlass.frame == bounds { return }
        maskRects = rects
        let path = CGMutablePath()
        for rect in rects { path.addRect(rect) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        visibleGlass.frame = bounds
        visibleGlass.path = path
        CATransaction.commit()
    }
    func remove(_ marker: GlassMarker) {
        if dragged === marker { endDrag() }
        markers.remove(marker)
        updateOwnership()
        invalidateRows()
    }
    private func endDrag() {
        dragged?.activated("end", nil)
        dragged = nil
        dragStart = nil
        dragChanged = false
    }
    func receive(_ event: String, id: String?, value: Any?, epoch: Int?) {
        guard !failed else { return }
        if event == "fault", let info = value as? [String:Any],
           let code = info["kind"] as? String, ["script","promise","context"].contains(code) {
            let line = max(0,min(999999,info["line"] as? Int ?? 0))
            fail("\(code)/\(line)")
            return
        }
        if event == "ready" { ready = true; last = nil; align(); return }
        if event == "paintTimeout", !canvasFailed, let status = value as? [String:Any],
           status["sequence"] as? Int == paint.sequence, let code = status["type"] as? String,
           ["button","switch","slider","select","tabs"].contains(code) {
            report("paint/" + code)
            return
        }
        if event == "paintRestored", value as? Int == paint.sequence, issue?.hasPrefix("paint/") == true {
            issue = nil
            publishNotice(nil)
            return
        }
        if event == "rendererFailure" {
            canvasFailed = true
            report("canvas")
            cancelContact()
            updateOwnership()
            return
        }
        if event == "mounted" {
            guard let commit = value as? [String:Any], let version = commit["sequence"] as? Int,
                  let ids = commit["ids"] as? [String], paint.commit(version, ids: ids) else { return }
            mounted = true
            if version == sequence { recoveryTimer?.cancel() }
            updateOwnership()
            return
        }
        if event == "drawn", let proof = value as? [String:Any], let version = proof["sequence"] as? Int,
           let ids = proof["ids"] as? [String] {
            paint.update(version, ids: ids)
            updateOwnership()
            return
        }
        if event == "popup" {
            popupOwner = value as? Bool == true ? id : nil
            updateOwnership()
            return
        }
        guard ready, let scroll, let marker = markers.allObjects.first(where: { $0.key == id }) else { return }
        let current = marker.convert(marker.bounds, to: scroll)
        let panning = scroll.panGestureRecognizer.state
        guard viewportAligned, marker.usesGlass, matchesFrame(marker), epoch == inputEpoch, panning != .began, panning != .changed,
              marker.window != nil, marker.item["disabled"] as? Bool == false,
              scroll.bounds.intersects(current) else {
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
        updateOwnership()
        guard ready, !sending, let scroll else { return }
        if scroll.subviews.last !== self { scroll.bringSubviewToFront(self) }
        let nearby = scroll.bounds.insetBy(dx: 0, dy: -120)
        let markers = self.markers.allObjects
        var frames: [String:GlassPagePaint.Row] = [:]
        let items: [[String:Any]] = markers.compactMap { marker in
            let rect = marker.convert(marker.bounds, to: scroll)
            guard marker.window != nil, !rect.isEmpty, nearby.intersects(rect) else { return nil }
            var item = marker.item
            frames[marker.key] = GlassPagePaint.Row(rect: rect, confirmation: marker.confirmation)
            item["id"] = marker.key
            item["confirmation"] = marker.confirmation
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
        submitLayout(sequence, rows:frames)
        let generation = documentGeneration
        sending = true
        watchForCommit()
        callAsyncJavaScript("window.showSettings(page)", arguments: ["page": page], in: nil, in: .page) { [weak self] result in
            guard let self, self.documentGeneration == generation else { return }
            self.sending = false
            if case .failure = result {
                self.last = nil
                self.failures += 1
                if self.failures == 1 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.invalidateRows() }
                } else {
                    self.fail("bridge")
                }
                return
            }
            self.failures = 0
            self.invalidateRows()
        }
    }
}

#if IK_GLASS_WINDOW
// Simulator harness injection at the same commit boundary as a React ACK.
@available(iOS 16.0, *)
extension GlassMarker {
    var verificationWebView: WKWebView? { canvas }
    func verifyWebCommit(_ rows: [GlassMarker]) {
        guard let canvas, let parent = canvas.superview else { preconditionFailure("missing web view") }
        let frames = Dictionary(uniqueKeysWithValues:rows.map {
            ($0.key, GlassPagePaint.Row(rect:$0.convert($0.bounds,to:parent),confirmation:$0.confirmation))
        })
        canvas.submitLayout(9,rows:frames)
        canvas.receive("mounted",id:nil,value:["sequence":9,"ids":rows.map(\.key)],epoch:nil)
    }
}
#endif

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
        view.isAccessibilityElement = true
        return view
    }
    func updateUIView(_ view: GlassMarker, context: Context) {
        if view.item["type"] as? String != item["type"] as? String ||
            view.item["label"] as? String != item["label"] as? String ||
            view.item["choices"] as? [String] != item["choices"] as? [String] { view.confirmation += 1 }
        view.item = item
        view.item["disabled"] = !enabled
        view.accent = store.s.accent
        view.activated = handle
        view.updateNativeControl()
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
    @Environment(\.colorScheme) private var scheme
    init(_ title: String, systemImage: String? = nil, kind: Kind = .secondary, compact: Bool = false,
         detail: String = "", navigation: Bool = false, fill: String? = nil, iconColor: Color? = nil, selected: Bool? = nil, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.kind = kind; self.compact = compact
        self.detail = detail; self.navigation = navigation; self.fill = fill; self.iconColor = iconColor; self.selected = selected; self.action = action
    }
    var body: some View {
        var item: [String:Any] = ["type":"button","label":title,"detail":detail,"compact":compact,"navigation":navigation]
        item["selected"] = selected
        item["tint"] = fill ?? (kind == .destructive ? "#f2adb4" : kind == .primary ? store.s.accent : nil)
        if let systemImage { item["icon"] = Self.symbol(systemImage, tint: iconColor ?? (scheme == .dark ? .white : .black)) }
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
