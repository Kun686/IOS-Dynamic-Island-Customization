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

    // type == "row" 用到的那几件：图标块、副标题、行尾的取值 / 色块 / 箭头或对勾
    private lazy var content = UIStackView()
    private lazy var iconTile = UIView()
    private lazy var iconView = UIImageView()
    private lazy var captionLabel = UILabel()
    private lazy var titles = UIStackView()
    private lazy var detailLabel = UILabel()
    private lazy var swatch = UIView()
    private lazy var accessory = UIImageView()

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

    // 一行的原生样子：图标块 + 标题（行首）…… 取值 / 色块 / 箭头（行尾）。
    // 玻璃接管之前、或者网页根本画不出来时，看到的就是这一份
    private func buildRowContent(in button: UIButton) {
        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .white
        iconTile.layer.cornerRadius = 7
        iconTile.layer.cornerCurve = .continuous
        iconTile.addSubview(iconView)
        iconTile.widthAnchor.constraint(equalToConstant: 29).isActive = true
        iconTile.heightAnchor.constraint(equalToConstant: 29).isActive = true
        iconTile.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: iconTile.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconTile.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 17),
            iconView.heightAnchor.constraint(equalToConstant: 17),
        ])
        captionLabel.font = .preferredFont(forTextStyle: .footnote)
        captionLabel.adjustsFontForContentSizeCategory = true
        captionLabel.textColor = .secondaryLabel
        captionLabel.numberOfLines = 2
        titles.axis = .vertical
        titles.alignment = .leading
        titles.spacing = 2
        titles.addArrangedSubview(titleLabel)
        titles.addArrangedSubview(captionLabel)
        detailLabel.font = .preferredFont(forTextStyle: .body)
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.textColor = .secondaryLabel
        detailLabel.textAlignment = .right
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        swatch.layer.cornerRadius = 12
        swatch.layer.borderWidth = 1
        swatch.layer.borderColor = UIColor.separator.cgColor
        swatch.widthAnchor.constraint(equalToConstant: 24).isActive = true
        swatch.heightAnchor.constraint(equalToConstant: 24).isActive = true
        swatch.translatesAutoresizingMaskIntoConstraints = false
        accessory.contentMode = .scaleAspectFit
        accessory.setContentHuggingPriority(.required, for: .horizontal)
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 12
        content.isUserInteractionEnabled = false
        for view in [iconTile, titles, spacer, detailLabel, swatch, accessory] as [UIView] { content.addArrangedSubview(view) }
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: button.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: button.trailingAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            content.topAnchor.constraint(greaterThanOrEqualTo: button.topAnchor),
        ])
    }

    private func updateRowContent() {
        updateGradient()
        let fill = (item["iconFill"] as? String).map { UIColor(Color(hex: $0)) }
        iconTile.backgroundColor = fill
        if let name = item["iconName"] as? String {
            iconView.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
            iconView.tintColor = fill == nil ? .label : .white
        } else {
            iconView.image = nil
        }
        iconTile.isHidden = iconView.image == nil
        // 紧凑的一行（渐变色块）标题画在色块外面，里面不要再来一遍
        titleLabel.text = item["compact"] as? Bool == true ? nil : item["label"] as? String
        titleLabel.textColor = .label
        captionLabel.text = item["caption"] as? String
        captionLabel.isHidden = captionLabel.text?.isEmpty != false
        detailLabel.text = item["detail"] as? String
        detailLabel.isHidden = detailLabel.text?.isEmpty != false
        if let hex = item["swatch"] as? String {
            swatch.backgroundColor = UIColor(Color(hex: hex))
            swatch.isHidden = false
        } else {
            swatch.isHidden = true
        }
        let selected = item["check"] as? Bool == true
        if item["chevron"] as? Bool == true {
            accessory.image = UIImage(systemName: "chevron.forward",
                                      withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small))
            accessory.tintColor = .tertiaryLabel
        } else if item["check"] != nil {
            accessory.image = UIImage(systemName: "checkmark",
                                      withConfiguration: UIImage.SymbolConfiguration(weight: .semibold))
            accessory.tintColor = UIColor(Color(hex: accent))
        } else {
            accessory.image = nil
        }
        accessory.alpha = (item["check"] != nil && !selected) ? 0 : 1
        accessory.isHidden = accessory.image == nil
    }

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
            case "row":
                let button = UIButton(type: .custom)
                button.addTarget(self, action: #selector(press), for: .touchUpInside)
                buildRowContent(in: button)
                control = button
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
        } else if type == "row" {
            updateRowContent()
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
        if item["selected"] as? Bool == true || item["check"] as? Bool == true { traits.insert(.selected) }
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
        case "button", "row": activated("press", nil)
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
    // 按住开关、拖滑杆时，玻璃透镜和它的阴影会探出控件那一格（官方组件的画布本来就比轨道大）。
    // 遮罩要放出这一圈，否则透镜外侧会被切平（审查 #643）。命中判定不跟着放大，仍然只认控件本身
    private static let paintOutsets: [String: CGSize] = [
        "switch": CGSize(width: 12, height: 6),    // 轨道 63.9 pt，按住时透镜半宽 29.3 pt，最多探出 8.3 pt
        "slider": CGSize(width: 26, height: 8),    // 按住时透镜半宽 45.9 pt，两端最多探出约 20 pt
        "row": CGSize(width: 10, height: 6),       // 官方按钮按住时每侧涨 MAX_GROW_PX = 6 pt，静止时下面还有一层阴影
        "button": CGSize(width: 10, height: 6),
    ]
    func paintRect(in view: UIView) -> CGRect {
        let rect = convert(bounds, to: view)
        guard let outset = Self.paintOutsets[type] else { return rect }
        return rect.insetBy(dx: -outset.width, dy: -outset.height)
    }

    // 渐变色块（流光预设）在原生这一层用 CAGradientLayer 画，选中的加一圈描边
    private var gradientLayer: CAGradientLayer?
    private func updateGradient() {
        guard let hexes = item["gradient"] as? [String], !hexes.isEmpty else {
            gradientLayer?.removeFromSuperlayer()
            gradientLayer = nil
            return
        }
        let layer = gradientLayer ?? {
            let fresh = CAGradientLayer()
            fresh.startPoint = CGPoint(x: 0, y: 0.5)
            fresh.endPoint = CGPoint(x: 1, y: 0.5)
            fresh.cornerRadius = 10
            fresh.cornerCurve = .continuous
            fresh.borderWidth = 1
            control?.layer.insertSublayer(fresh, at: 0)
            gradientLayer = fresh
            return fresh
        }()
        let selected = item["check"] as? Bool == true
        layer.colors = hexes.map { UIColor(Color(hex: $0)).cgColor }
        layer.borderWidth = selected ? 2.5 : 1
        layer.borderColor = selected ? UIColor(Color(hex: accent)).cgColor : UIColor.separator.cgColor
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
    override func layoutSubviews() {
        super.layoutSubviews()
        row.frame = bounds
        if let gradientLayer, let control {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            gradientLayer.frame = control.bounds
            CATransaction.commit()
        }
        attach()
    }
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
            // 只有整格都在网页视口里才交给玻璃：卡在视口下沿（原生列表画得到、网页画不到）的那一行
            // 交出去只会被切成半截，还不如留着原生的样子（审查 #647 建议 2）
            let inViewport = bounds.contains(marker.convert(marker.bounds, to: self))
            marker.showGlass(active && inViewport && matchesFrame(marker) && !requiresUnavailableCanvas(marker))
            if marker.usesGlass {
                rects.append(marker.paintRect(in: self))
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
@available(iOS 16.0, *)
struct IKSettingsLink<Destination: View>: View {
    let title: String
    var detail: String
    var icon: String?
    var color: Color?
    @ViewBuilder var destination: () -> Destination

    init(_ title: String, detail: String = "", icon: String? = nil, color: Color? = nil,
         @ViewBuilder destination: @escaping () -> Destination) {
        self.title = title
        self.detail = detail
        self.icon = icon
        self.color = color
        self.destination = destination
    }

    var body: some View {
        NavigationLink(destination: destination()) {
            HStack(spacing: 12) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(color ?? .gray, in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                }
                Text(title)
                Spacer(minLength: 6)
                if !detail.isEmpty {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 32)
        }
    }
}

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
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                    if !detail.isEmpty { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Color(uiColor: .systemBlue)) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

@available(iOS 16.0, *)
struct IKSettingsColor: View {
    let title: String
    @Binding var hex: String
    @State private var open = false
    init(_ title: String, hex: Binding<String>) { self.title = title; _hex = hex }

    var body: some View {
        Button { open = true } label: {
            LabeledContent(title) {
                Text(hex.uppercased()).font(.subheadline.monospacedDigit())
                Circle().fill(Color(hex: hex)).frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(.secondary.opacity(0.35)))
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $open) {
            IKColorDrawer(title: title, initial: hex) { hex = $0 }
        }
    }
}

// 渐变色块：底下是渐变，上面是一层 clear 玻璃，选中的加一个勾和描边
@available(iOS 16.0, *)
struct IKGlassSwatch: View {
    var title: String
    var colors: [String]
    var selected: Bool
    var action: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            GlassAnchor(["type":"row","label":title,"compact":true,"gradient":colors,
                         "check":selected,"clear":true]) { event, _ in if event == "press" { action() } }
                .frame(height: 38)
            // 点名字也要能选中这一套预设（审查 #647 细节）
            Button(action: action) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
    }
}

// SF 符号转成网页用的位图，按名字和颜色缓存
@available(iOS 16.0, *)
enum IKSymbolImage {
    private static let cache = NSCache<NSString, NSString>()
    static func dataURI(_ name: String, tint: Color?) -> String? {
        let key = (name + (tint?.hexString ?? "")) as NSString
        if let cached = cache.object(forKey: key) { return cached as String }
        let config = UIImage.SymbolConfiguration(weight: .semibold)
        guard let image = UIImage(systemName: name, withConfiguration: config)?
                .withTintColor(tint.map { UIColor($0) } ?? .label, renderingMode: .alwaysOriginal),
              let data = image.pngData() else { return nil }
        let uri = "data:image/png;base64," + data.base64EncodedString()
        cache.setObject(uri as NSString, forKey: key)
        return uri
    }
}

// MARK: - 玻璃控件

@available(iOS 16.0, *)
struct IKSettingsToggle: View {
    let title: String
    @Binding var isOn: Bool
    let compact: Bool

    init(_ title: String, isOn: Binding<Bool>, compact: Bool = false) {
        self.title = title; _isOn = isOn; self.compact = compact
    }

    var body: some View {
        let control = Toggle(title, isOn: $isOn)
            .toggleStyle(.switch)
            .tint(Color(uiColor: .systemGreen))
        if compact { control.labelsHidden().fixedSize() }
        else { control }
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
        GlassAnchor(["type":"tabs","label":title,
                     "value":String(options.firstIndex { $0.1 == choice } ?? -1),"choices":options.map { $0.0 }]) { event, raw in
            if event == "change", let str = raw as? String, let i = Int(str), options.indices.contains(i) {
                choice = options[i].1
            }
        }
    }
    var body: some View {
        if menu {
            Picker(title, selection: $choice) {
                ForEach(options.indices, id: \.self) { index in
                    Text(options[index].0).tag(options[index].1)
                }
            }
            .pickerStyle(.menu)
            .tint(.secondary)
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
        if !compact {
            Button(role: kind == .destructive ? .destructive : nil, action: action) {
                HStack {
                    if let systemImage { Image(systemName: systemImage).foregroundColor(iconColor) }
                    Text(title)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(kind == .destructive ? .red : Color(uiColor: .systemBlue))
        } else {
            compactButton
        }
    }

    private var compactButton: some View {
        var item: [String:Any] = ["type":"button","label":title,"compact":true]
        item["tint"] = kind == .destructive ? "#f2adb4" : kind == .primary ? store.s.accent : nil
        if let systemImage { item["icon"] = IKSymbolImage.dataURI(systemImage, tint: iconColor ?? (scheme == .dark ? .white : .black)) }
        return GlassAnchor(item) { event, _ in if event == "press" { action() } }
            .frame(width: IKGlassMetrics.compactWidth(title, icon: systemImage != nil), height: 44)
    }
}

// 设置文件使用 24 位 sRGB，拖动期间只更新抽屉内的草稿。
struct IKColorDraft {
    private var rgb: UInt32
    init(_ hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        rgb = digits.count == 6 ? UInt32(digits, radix: 16) ?? 0 : 0
    }
    var hex: String { String(format: "#%06X", rgb) }

    enum Channel: Int, CaseIterable {
        case red = 16, green = 8, blue = 0
        var label: String {
            switch self { case .red: return "红"; case .green: return "绿"; case .blue: return "蓝" }
        }
    }

    subscript(channel: Channel) -> Double {
        get { Double((rgb >> channel.rawValue) & 255) }
        set {
            guard newValue.isFinite else { return }
            let byte = UInt32(min(255, max(0, newValue.rounded())))
            rgb = (rgb & ~(255 << channel.rawValue)) | (byte << channel.rawValue)
        }
    }
}

@available(iOS 16.0, *)
struct IKColorDrawer: View {
    let title: String
    let save: (String) -> Void
    @State private var draft: IKColorDraft
    @Environment(\.dismiss) private var dismiss

    init(title: String, initial: String, save: @escaping (String) -> Void) {
        self.title = title
        self.save = save
        _draft = State(initialValue: IKColorDraft(initial))
    }

    private let palette = [("红", "#FF453A"), ("橙", "#FF9F0A"), ("黄", "#FFD60A"), ("绿", "#34C759"),
                           ("青", "#30B0C7"), ("蓝", "#007AFF"), ("紫", "#AF52DE"), ("粉", "#FF375F"),
                           ("白", "#FFFFFF"), ("黑", "#000000")]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Circle().fill(Color(hex: draft.hex)).frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(.secondary.opacity(0.4)))
                        Text(draft.hex).font(.body.monospacedDigit())
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 2)], spacing: 0) {
                        ForEach(palette, id: \.1) { name, hex in
                            let color = Color(hex: hex)
                            Button { draft = IKColorDraft(hex) } label: {
                                Circle().fill(color)
                                    .overlay(Circle().strokeBorder(.secondary.opacity(0.35)))
                                    .overlay { if hex == draft.hex {
                                        Image(systemName: "checkmark").foregroundStyle(color.ikOnColor)
                                    } }
                                    .frame(width: 30, height: 30)
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(name + "色")
                            .accessibilityAddTraits(hex == draft.hex ? .isSelected : [])
                        }
                    }
                    ForEach(IKColorDraft.Channel.allCases, id: \.self) { channel in
                        let name = channel.label
                        let value = Binding(get: { draft[channel] }, set: { draft[channel] = $0 })
                        HStack(spacing: 12) {
                            Text(name)
                            Slider(value: value, in: 0...255, step: 1) { Text(name) }
                                .accessibilityValue(String(Int(value.wrappedValue)))
                            Text(String(Int(value.wrappedValue))).monospacedDigit().frame(minWidth: 32, alignment: .trailing)
                        }.frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { save(draft.hex); dismiss() } }
            }
        }
        .tint(Color(uiColor: .systemBlue))
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}
