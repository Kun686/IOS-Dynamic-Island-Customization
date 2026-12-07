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
        row.distribution = .fill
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
            titleLabel.text = nil   // 标题是外面原生的一行，这里只放控件本身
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
            // 选择器（select）在原生这一层就是 iOS 自己的弹出菜单：只显示当前值和上下箭头，
            // 标题由外面的原生一行负责。其余按钮才是实心的动作按钮（主要动作用强调色）
            var config = type == "select" ? UIButton.Configuration.plain() : UIButton.Configuration.tinted()
            config.title = label
            config.subtitle = item["detail"] as? String
            config.titleLineBreakMode = .byTruncatingTail
            if type == "select" {
                config.title = choices.indices.contains(index) ? choices[index] : label
                config.subtitle = nil
                config.image = UIImage(systemName: "chevron.up.chevron.down",
                                       withConfiguration: UIImage.SymbolConfiguration(scale: .small))
                config.imagePlacement = .trailing
                config.imagePadding = 6
                config.baseForegroundColor = .secondaryLabel
                config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
                button.menu = UIMenu(children: choices.enumerated().map { idx, name in
                    UIAction(title: name, state: idx == index ? .on : .off) { [weak self] _ in
                        self?.deliver("change", String(idx))
                    }
                })
            } else if let tint = item["tint"] as? String {
                config.baseForegroundColor = .label
                config.baseBackgroundColor = UIColor(Color(hex: tint))
            } else {
                // 次要动作：中性底色，不跟强调色走，免得整页都是同一块颜色
                config.baseForegroundColor = .label
                config.baseBackgroundColor = .tertiarySystemFill
            }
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

// MARK: - 设置页的一行
//
// 参考仓库（liquid-glass）的 layout 一节定了两条规矩，这里照着做：
//   “Glass on the controls, plain panels” —— 玻璃用在控件上（按钮、分段、滑杆、开关、选择器），
//     承载它们的面板、列表行是普通元素；
//   “Every label, value and control of a panel sits on the panel's two edges” ——
//     标题贴行首、取值贴行尾，浮在中间就是摆错了位置。
// 所以这里的做法是：文字、图标、分隔线、进入下一页的箭头全部由原生列表画，
// 玻璃只负责那一个控件本身。这样网页还没加载好的时候，设置页也是一张正常的 iOS 设置页。

@available(iOS 16.0, *)
struct IKRowLabel: View {
    var title: String
    var detail: String = ""
    var icon: String? = nil
    var iconColor: Color = .accentColor
    var chevron = false

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 29, height: 29)
                    .background(iconColor, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            Text(title)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !detail.isEmpty {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)
            }
            if chevron {
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }
}

// 进入下一页的一行。整行可点，右边是箭头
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
        Button { active = true } label: {
            IKRowLabel(title: title, detail: detail, icon: icon, iconColor: color ?? .accentColor, chevron: true)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .background(NavigationLink(isActive: $active, destination: destination) { EmptyView() }.hidden())
    }
}

// 从几项里选一项的一行：选中的打勾（iOS 的老规矩），不是一排色块
@available(iOS 16.0, *)
struct IKChoiceRow: View {
    let title: String
    var detail: String
    var selected: Bool
    var action: () -> Void
    init(_ title: String, detail: String = "", selected: Bool, action: @escaping () -> Void) {
        self.title = title; self.detail = detail; self.selected = selected; self.action = action
    }
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    if !detail.isEmpty {
                        Text(detail).font(.footnote).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

// 取色的一行：标题贴行首，色块和色号贴行尾
@available(iOS 16.0, *)
struct IKGlassColor: View {
    let title: String
    @Binding var hex: String
    @State private var open = false
    init(_ title: String, hex: Binding<String>) { self.title = title; _hex = hex }
    var body: some View {
        Button { open = true } label: {
            HStack(spacing: 12) {
                Text(title).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(hex.uppercased()).font(.footnote.monospaced()).foregroundStyle(.secondary)
                Circle()
                    .fill(Color(hex: hex))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            }
            .frame(minHeight: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(hex)
        .sheet(isPresented: $open) { GlassColorSheet(hex: $hex, close: { open = false }) }
    }
}

// MARK: - 玻璃控件

// 开关：标题由原生画，玻璃只画开关本体（参考仓库：Switch 居中放在一行里）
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
    private var control: some View {
        GlassAnchor(["type":"switch","label":title,"value":isOn,"compact":true,"confirmedSwitch":confirmed]) { event, raw in
            if event == "change", let value = raw as? Bool, isOn != value { isOn = value }
        }
        .frame(width: IKGlassMetrics.switchWidth, height: IKGlassMetrics.row)
    }
    var body: some View {
        if compact {
            control
        } else {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                control
            }
        }
    }
}

// 选项：少数几项并排（分段），多项收进选择器。选择器那一行同样是“标题贴行首、取值贴行尾”
@available(iOS 16.0, *)
struct IKGlassChoice<Value: Hashable>: View {
    var title: String
    @Binding var choice: Value
    var options: [(String,Value)]
    var menu: Bool
    init(_ title: String, selection: Binding<Value>, _ options: [(String,Value)], menu: Bool = false) {
        self.title = title; _choice = selection; self.options = options; self.menu = menu
    }
    private var control: some View {
        GlassAnchor(["type":menu ? "select" : "tabs","label":title,
                     "value":String(options.firstIndex { $0.1 == choice } ?? -1),"choices":options.map { $0.0 }]) { event, raw in
            if event == "change", let str = raw as? String, let i = Int(str), options.indices.contains(i) {
                choice = options[i].1
            }
        }
    }
    var body: some View {
        if menu {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                Spacer(minLength: 8)
                control.frame(width: IKGlassMetrics.selectWidth(options.map { $0.0 }), height: IKGlassMetrics.row)
            }
        } else {
            control.frame(maxWidth: .infinity).frame(height: IKGlassMetrics.row)
        }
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

// 参考仓库给了固定的行高档位（40 / 48 pt）和控件宽度，这里统一从一处取
@available(iOS 16.0, *)
enum IKGlassMetrics {
    static let row: CGFloat = 48          // 一行里所有控件同一个高度
    static let switchWidth: CGFloat = 64
    // 选择器按最长的一项定宽：太窄会把选项截断，太宽会把标题挤没
    static func selectWidth(_ options: [String]) -> CGFloat {
        min(216, max(104, ceil(textWidth(options)) + 58))
    }
    // 行尾的小按钮按自己的字定宽，不用一个固定值，否则“复制”“检查”这种会被截成“复…”
    static func compactWidth(_ title: String, icon: Bool) -> CGFloat {
        min(168, max(68, ceil(textWidth([title])) + (icon ? 30 : 0) + 34))
    }
    private static func textWidth(_ strings: [String]) -> CGFloat {
        let font = UIFont.preferredFont(forTextStyle: .body)
        return strings.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    }
}

// 动作按钮：玻璃。文字居中是按钮本来的样子（参考仓库的 GlassButton 就是这样）
@available(iOS 16.0, *)
struct IKActionButton: View {
    enum Kind { case primary, secondary, destructive }
    let title: String
    var systemImage: String?
    var kind: Kind
    var iconColor: Color?
    var compact: Bool
    var action: () -> Void
    @EnvironmentObject private var store: Store
    @Environment(\.colorScheme) private var scheme
    init(_ title: String, systemImage: String? = nil, kind: Kind = .secondary, compact: Bool = false,
         iconColor: Color? = nil, action: @escaping () -> Void) {
        self.title = title; self.systemImage = systemImage; self.kind = kind; self.compact = compact
        self.iconColor = iconColor; self.action = action
    }
    var body: some View {
        var item: [String:Any] = ["type":"button","label":title,"compact":compact]
        item["tint"] = kind == .destructive ? "#f2adb4" : kind == .primary ? store.s.accent : nil
        if let systemImage { item["icon"] = Self.symbol(systemImage, tint: iconColor ?? (scheme == .dark ? .white : .black)) }
        let width = compact ? IKGlassMetrics.compactWidth(title, icon: systemImage != nil) : nil
        return GlassAnchor(item) { event, _ in if event == "press" { action() } }
            .frame(width: width)
            .frame(maxWidth: compact ? nil : .infinity, minHeight: compact ? 40 : IKGlassMetrics.row)
    }
    private static let images = NSCache<NSString, NSString>()
    private static func symbol(_ name: String, tint: Color?) -> String? {
        let cacheKey = (name + (tint?.hexString ?? "")) as NSString
        if let cached = images.object(forKey: cacheKey) { return cached as String }
        guard let image = UIImage(systemName: name)?.withTintColor(tint.map { UIColor($0) } ?? .label, renderingMode: .alwaysOriginal),
              let data = image.pngData() else { return nil }
        let uri = "data:image/png;base64," + data.base64EncodedString()
        images.setObject(uri as NSString, forKey: cacheKey)
        return uri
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
