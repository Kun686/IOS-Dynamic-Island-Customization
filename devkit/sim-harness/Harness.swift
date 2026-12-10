import SwiftUI
import UIKit
import WebKit

// 仅用于模拟器里的验证，不进入产品
@main
final class HarnessAppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    var token: Int32 = 0
    let env = ProcessInfo.processInfo.environment

    func log(_ s: String) { NSLog("IKH %@", s) }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let scenario = env["IK_SCENARIO"] ?? "home"
        let w = UIWindow(frame: UIScreen.main.bounds)
        window = w
#if IK_GLASS_WINDOW
        if scenario == "glass-resting" {
            DispatchQueue.main.async { verifyRestingGlass(in:w) }
            return true
        }
        if scenario == "glass-window" {
            DispatchQueue.main.async { verifyGlassWindowRouting(in:w) }
            return true
        }
#endif
        if scenario.hasPrefix("hud") {
            w.rootViewController = UIViewController()
            w.makeKeyAndVisible()
            var o: [String: Any] = [:]
            for key in ["placement", "transitionStyle", "lyricLines", "lyricEffect", "titleColorMode", "lyricColorMode",
                        "coverExtraWidth", "coverExtraHeight", "coverOffsetY", "coverCompactSide", "calibrateUntil",
                        "lyricAlignment", "lyricOffsetX", "lyricOffsetY", "musicStyle",
                        "glowBorder", "glowBacklight", "glowPreset", "glowSeconds", "spinEnabled", "lyricShift", "landscapeFlyStyle"] {
                if let v = env["IK_" + key], let d = Double(v) { o[key] = d }
            }
            if let c = env["IK_titleColor"] { o["titleColor"] = UIColor(Color(hex: c)) }
            HarnessHUD.install(in: w, overrides: o, systemCompact: env["IK_SYSCOMPACT"] == "1")
            log("geometry | " + HarnessHUD.describeGeometry())
            notify_register_dispatch("com.ikharness.go", &token, DispatchQueue.main) { [weak self] _ in self?.runTimeline() }
        } else {
#if !IK_OLD
            // IK_PREFS 给一个可写的配置文件：默认路径在设备上写不进去，首页会一直挂着
            // “保存失败：没有写入配置文件的权限”，也就验证不了保存链路（审查 #643 建议 3）
            let checkingStyles = scenario == "lyric-style-check"
            let prefs = checkingStyles
                ? FileManager.default.temporaryDirectory.appendingPathComponent("style-\(UUID()).plist").path
                : env["IK_PREFS"] ?? Store.path
            let store = Store(preferencesPath: prefs)
            if let v = env["IK_placement"], let i = Int(v) { store.s.placement = i }
            if let v = env["IK_titleColorMode"], let i = Int(v) { store.s.titleColorMode = i }
            if let v = env["IK_titleColor"] { store.s.titleColor = v }
            if let v = env["IK_lyricColorMode"], let i = Int(v) { store.s.lyricColorMode = i }
            if let v = env["IK_lyricColor"] { store.s.lyricColor = v }
            if let v = env["IK_transitionStyle"], let i = Int(v) { store.s.transitionStyle = i }
            if let v = env["IK_defaultMusicView"], let i = Int(v) { store.s.defaultMusicView = i }
#if IK_RESTORABLE_SETTINGS
            let defaults = UserDefaults(suiteName: "IKHarness.Navigation")!
            defaults.removePersistentDomain(forName: "IKHarness.Navigation")
            let navigation = SettingsNavigation(defaults: defaults)
#endif
            let root: AnyView
            if scenario == "switch-states" {
                root = AnyView(Form {
                    IKSettingsToggle("开启", isOn: .constant(true))
                    IKSettingsToggle("关闭", isOn: .constant(false))
                    HStack {
                        Text("应用通知")
                        Spacer()
                        IKSettingsToggle("应用通知", isOn: .constant(true), compact: true)
                    }
                })
            } else {
#if IK_RESTORABLE_SETTINGS
                switch scenario {
                case "lyric", "lyric-style-check", "lyric-bottom": navigation.navigate([.lyrics])
                case "appearance", "appearance-bottom": navigation.navigate([.appearance])
                case "about": navigation.navigate([.about])
                case "notify", "notify-bottom": navigation.navigate([.notifications])
                case "codes": navigation.navigate([.codes])
                default: break
                }
                root = AnyView(SettingsStack())
#else
                switch scenario {
                case "lyric", "lyric-style-check", "lyric-bottom": root = AnyView(NavigationStack { LyricView() })
                case "appearance", "appearance-bottom": root = AnyView(NavigationStack { AppearanceView() })
                case "about": root = AnyView(NavigationStack { AboutView() })
                case "notify", "notify-bottom": root = AnyView(NavigationStack { NotifyView() })
                default: root = AnyView(NavigationStack { HomeView() })
                }
#endif
            }
            let hosted = root.modifier(IKSettingsLifecycle())
#if IK_RESTORABLE_SETTINGS
                .environmentObject(navigation)
#endif
            w.rootViewController = UIHostingController(rootView: hosted.environmentObject(store)
                .tint(Color(hex: store.s.accent)).preferredColorScheme(env["IK_LIGHT"] == "1" ? .light : .dark))
            w.makeKeyAndVisible()
            if checkingStyles {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.verifyLyricStyles(in: w, store: store, prefs: prefs)
                }
            }
#if IK_GLASS_WINDOW
            // IK_TAP=<行标题>：界面出来后找到这一行，按它，再看导航栈有没有多一层。
            // 玻璃已经接管这一行时，原生按钮按下去本来就不该有反应（输入归网页），
            // 所以这里走读屏的激活入口——它和网页按下去调用的是同一个闭包
            if let wanted = env["IK_TAP"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                    func find(_ v: UIView) -> GlassMarker? {
                        if let marker = v as? GlassMarker, marker.accessibilityLabel == wanted { return marker }
                        for sub in v.subviews { if let hit = find(sub) { return hit } }
                        return nil
                    }
                    func depth() -> Int {
                        var count = 0
                        func walk(_ c: UIViewController) {
                            if let nav = c as? UINavigationController { count += nav.viewControllers.count }
                            c.children.forEach(walk)
                        }
                        if let root = w.rootViewController { walk(root) }
                        return count
                    }
                    guard let marker = find(w) else { self?.log("tap: row not found \(wanted)"); return }
                    let before = depth()
                    let glass = marker.usesGlass
                    if glass { _ = marker.accessibilityActivate() }
                    else { marker.subviews.flatMap({ $0.subviews }).compactMap({ $0 as? UIControl }).forEach { $0.sendActions(for: .touchUpInside) } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        self?.log("tap \(wanted) glassOwned=\(glass) stack \(before)->\(depth())")
                    }
                }
            }
            // IK_WEBTAP=<行标题>：从网页那一侧真的点一下这一行。
            // 先用网页自己的 elementFromPoint 按坐标找到按钮（走一遍坐标命中），
            // 按下去停一会儿（这段时间外面截图，能看到按住时涨出来的样子），再抬起来并点击。
            // 事件经官方组件 → 消息桥 → GlassCanvas.receive → marker.activated，不是读屏那条近路（审查 #647 建议 1）
            if let wanted = env["IK_WEBTAP"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    func find(_ v: UIView) -> GlassMarker? {
                        if let marker = v as? GlassMarker, marker.accessibilityLabel == wanted { return marker }
                        for sub in v.subviews { if let hit = find(sub) { return hit } }
                        return nil
                    }
                    func depth() -> Int {
                        var count = 0
                        func walk(_ c: UIViewController) {
                            if let nav = c as? UINavigationController { count += nav.viewControllers.count }
                            c.children.forEach(walk)
                        }
                        if let root = w.rootViewController { walk(root) }
                        return count
                    }
                    guard let marker = find(w), let web = marker.verificationWebView else {
                        self?.log("webtap: row or web view not found"); return
                    }
                    let centre = marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: web)
                    // 原生这一侧：这个坐标应当被判给网页
                    let routed = web.point(inside: centre, with: nil)
                    let before = depth()
                    self?.log("webtap setup glass=\(marker.usesGlass) routed=\(routed) centre=\(Int(centre.x)),\(Int(centre.y)) web=\(Int(web.bounds.width))x\(Int(web.bounds.height))")
                    // 把网页发回原生的消息记下来，好看出 press 到底有没有发出去
                    web.evaluateJavaScript("""
                    (() => {
                      if (window.__ikLog) return 'already';
                      window.__ikLog = [];
                      const bus = window.webkit.messageHandlers.settings;
                      const real = bus.postMessage.bind(bus);
                      bus.postMessage = m => { window.__ikLog.push(m.event + (m.id ? ':' + m.id.slice(0,4) : '')); real(m); };
                      return 'hooked';
                    })()
                    """)
                    let press = """
                    (() => {
                      const el = document.elementFromPoint(\(centre.x), \(centre.y));
                      const button = el && el.closest('[data-row]')?.querySelector('button');
                      if (!button) return 'no-button:' + (el ? el.className : 'nothing');
                      const o = {bubbles:true,cancelable:true,pointerId:1,isPrimary:true,button:0,
                                 clientX:\(centre.x),clientY:\(centre.y)};
                      button.dispatchEvent(new PointerEvent('pointerdown', o));
                      window.__ikHeld = {button, o};
                      return el.closest('[data-row]').dataset.row;
                    })()
                    """
                    web.evaluateJavaScript(press) { value, _ in
                        self?.log("webtap \(wanted) routed=\(routed) down=\(value.map { "\($0)" } ?? "nil")")
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            web.evaluateJavaScript("""
                            (() => {
                              const h = window.__ikHeld; if (!h) return 'nothing-held';
                              const live = h.button.isConnected;
                              h.button.dispatchEvent(new PointerEvent('pointerup', h.o));
                              h.button.dispatchEvent(new MouseEvent('click', h.o));
                              return 'connected=' + live + ' sent=' + JSON.stringify(window.__ikLog || []);
                            })()
                            """) { up, _ in
                                self?.log("webtap release=\(up.map { "\($0)" } ?? "nil")")
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                                    web.evaluateJavaScript("JSON.stringify(window.__ikLog || [])") { log, _ in
                                        self?.log("webtap \(wanted) stack \(before)->\(depth()) sent=\(log.map { "\($0)" } ?? "nil")")
                                    }
                                }
                            }
                        }
                    }
                }
            }
#endif
            if scenario.hasSuffix("-bottom") {
                let fraction = CGFloat(Double(env["IK_SCROLL"] ?? "1") ?? 1)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    func find(_ v: UIView) -> UIScrollView? {
                        if let s = v as? UIScrollView, s.contentSize.height > s.bounds.height + 40 { return s }
                        for sub in v.subviews { if let s = find(sub) { return s } }
                        return nil
                    }
                    guard let scroll = find(w) else { return }
                    let bottom = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
                    scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top, bottom * fraction)), animated: false)
                }
            }
#endif
        }
        return true
    }

#if !IK_OLD
    private func verifyLyricStyles(in window: UIWindow, store: Store, prefs: String) {
        let titles = ["歌词态", "悬挂歌词", "紧凑态"]
        let values = [0, 2, 1]
        func picker() -> UISegmentedControl {
            var matches: [UISegmentedControl] = []
            func visit(_ view: UIView) {
                precondition(!(view is WKWebView), "web view attached to the lyric page")
                if let control = view as? UISegmentedControl,
                   (0..<control.numberOfSegments).map({ control.titleForSegment(at: $0) }) == titles {
                    matches.append(control)
                }
                view.subviews.forEach(visit)
            }
            visit(window)
            precondition(matches.count == 1, "expected one native playback picker")
            return matches[0]
        }
        func select(_ index: Int) {
            let control = picker()
            control.selectedSegmentIndex = index
            control.sendActions(for: .valueChanged)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                precondition(picker().selectedSegmentIndex == index && store.s.defaultMusicView == values[index])
                precondition(NSDictionary(contentsOfFile: prefs)?["defaultMusicView"] as? Int == values[index])
                if index == 0 {
                    self.log("lyric-style-check passed: three selections persisted without scrolling")
                    try? FileManager.default.removeItem(atPath: prefs)
                } else {
                    select(index == 1 ? 2 : 0)
                }
            }
        }
        select(1)
    }
#endif

    func at(_ t: Double, _ what: String, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            block()
            self?.log(String(format: "t=%.1f %@ | %@", t, what, HarnessHUD.describeIsland()))
        }
    }

    func rows(_ t: Double, _ what: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            self?.log(String(format: "t=%.1f %@ | %@", t, what, HarnessHUD.describeRows()))
        }
    }

    func runTimeline() {
        let m = IKMusicCenter.shared()!
        let long = "从出生那年就飘着 童年的荡秋千 随记忆一直晃到现在 吹着前奏望着天空 我想起花瓣试着掉落"
        log("go | " + HarnessHUD.describeIsland())
        m.h_setArtworkColor(.systemPink)
        if env["IK_TL"] == "interrupt" {
            let ctl = IKController.shared()!
            var clipped = 0
            let t0 = CACurrentMediaTime()
            let sampler = Timer.scheduledTimer(withTimeInterval: 1.0/60, repeats: true) { [weak self] _ in
                if !HarnessHUD.expandedContentFitsPresentation() {
                    clipped += 1
                    self?.log(String(format: "clipped at t=%.3f | %@ | %@", CACurrentMediaTime() - t0,
                                     HarnessHUD.describeIsland(), HarnessHUD.describeRows()))
                }
            }
            at(0.1, "start") { m.h_setTitle("歌曲", artist: "歌手", album: "专辑", duration: 150, playing: true) }
            at(0.16, "same geometry refresh") { ctl.refresh() }
            // 点按按 歌词态 → 悬挂歌词 → 紧凑态 → 歌词态 循环，三下回到歌词态
            at(0.22, "hang") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(0.26, "compact") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(0.30, "lyric again") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(0.37, "demo") { ctl.perform(NSSelectorFromString("playTransitionDemo")) }
            at(0.45, "restart demo") { ctl.perform(NSSelectorFromString("playTransitionDemo")) }
            at(0.55, "interrupt with notification") {
                ctl.showNotification(withBundle: "example.test", appName: "测试", title: "通知", message: "正文", avatar: nil)
            }
            at(0.61, "refresh during retraction") { ctl.refresh() }
            at(1.9, "end notification") { ctl.perform(NSSelectorFromString("dismissNotification")) }
            at(3.8, "width change while lyrics fit") {
                let prefs = IKPrefs.shared()!
                let sw = UIScreen.main.bounds.width
                let f = CGRect(x: 9, y: prefs.islandTop, width: sw - 18, height: prefs.cutoutHeight)
                HarnessHUD.setSystemFrames([NSValue(cgRect: f)])
            }
            at(3.95, "text remains visible during resize") { precondition(HarnessHUD.expandedRowsVisible()) }
            at(4.5, "check") {
                sampler.invalidate()
                precondition(clipped == 0, "clipped content in \(clipped) frames")
            }
            return
        }
        if env["IK_TL"] == "morph" {
            // 0.6.6：音乐 ↔ 通知直接变形、紧凑 ↔ 歌词时进度环跟着胶囊。逐帧检查：
            //   胶囊始终盖住模拟的系统岛紧凑态；环和胶囊同尺寸同圆角；紧凑 ↔ 歌词期间环一直可见
            let ctl = IKController.shared()!
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width
            let sys = CGRect(x: (sw - 250.67) / 2, y: p.islandTop, width: 250.67, height: p.cutoutHeight)
            var sampling = false, ringPhase = false
            var frames = 0, coverFail = 0, ringFail = 0, ringFrames = 0
            var minRing = 1.0
            var firstCover: String?, firstRing: String?
            let sampler = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
                guard sampling else { return }
                frames += 1
                if let problem = HarnessHUD.coverageProblem(forSystemRect: sys) { coverFail += 1; firstCover = firstCover ?? problem }
                if let problem = HarnessHUD.ringProblem() { ringFail += 1; firstRing = firstRing ?? problem }
                if ringPhase { ringFrames += 1; minRing = min(minRing, HarnessHUD.ringOpacity()) }
            }
            at(0.2, "system compact 250.67") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(2.0, "start sampling") { sampling = true }
            at(2.2, "notification while lyric") {
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小明", message: "今晚一起吃饭吗？", avatar: nil)
            }
            at(4.0, "dismiss -> lyric") { ctl.perform(NSSelectorFromString("dismissNotification")) }
            at(5.2, "tap -> compact") { ringPhase = true; ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(6.4, "tap -> lyric") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(7.4, "tap -> compact") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(8.4, "notification while compact") {
                ringPhase = false
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小红", message: "收到", avatar: nil)
            }
            at(9.8, "dismiss -> compact") { ctl.perform(NSSelectorFromString("dismissNotification")) }
            at(11.0, "report") {
                sampling = false
                sampler.invalidate()
                self.log(String(format: "morph frames=%d coverFail=%d ringFail=%d ringFrames=%d minRingOpacity=%.2f firstCover=%@ firstRing=%@",
                                frames, coverFail, ringFail, ringFrames, minRing, firstCover ?? "-", firstRing ?? "-"))
            }
            return
        }
        if env["IK_TL"] == "hang" || env["IK_TL"] == "record" {
            // 悬挂歌词（IK_musicStyle=2）、通知弹出、录屏提示。逐帧检查胶囊始终盖住模拟的系统岛紧凑态
            let ctl = IKController.shared()!
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width
            let sys = CGRect(x: (sw - 250.67) / 2, y: p.islandTop, width: 250.67, height: p.cutoutHeight)
            var sampling = false, frames = 0, coverFail = 0
            var firstCover: String?
            let sampler = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
                guard sampling else { return }
                frames += 1
                if let problem = HarnessHUD.coverageProblem(forSystemRect: sys) { coverFail += 1; firstCover = firstCover ?? problem }
            }
            at(0.2, "system compact 250.67") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            if env["IK_TL"] == "hang" {
                at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
                at(1.0, "lyric") { m.h_setTitle("晴天", artist: "故事的小黄花 从出生那年就飘着", album: "叶惠美", duration: 269, playing: true) }
                at(2.0, "start sampling") { sampling = true }
                at(2.2, "notification while hang") {
                    ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小明", message: "今晚一起吃饭吗？", avatar: nil)
                }
                at(4.0, "dismiss -> hang") { ctl.perform(NSSelectorFromString("dismissNotification")) }
                at(5.2, "tap -> compact") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
                at(6.4, "tap -> hang") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
                at(7.6, "recording starts while hang") { HarnessHUD.setScreenCaptured(true) }
                at(10.8, "probe hang with record dot") {}
                at(11.0, "recording stops") { HarnessHUD.setScreenCaptured(false) }
            } else {
                // 第一次从开孔里长出来那一段不算（模拟的系统岛画成了紧凑态，长出来途中本来就盖不住）
                at(0.6, "recording starts, no music") { HarnessHUD.setScreenCaptured(true) }
                at(1.4, "probe banner") { sampling = true }
                at(4.0, "probe record state") {}
                at(6.5, "probe timer") {}
                at(7.0, "music starts while recording") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
                at(8.5, "probe lyric with dot") {}
                at(9.0, "recording stops") { HarnessHUD.setScreenCaptured(false) }
                at(10.0, "probe end banner") {}
            }
            at(14.5, "report") {
                sampling = false
                sampler.invalidate()
                self.log(String(format: "%@ frames=%d coverFail=%d firstCover=%@", self.env["IK_TL"]!, frames, coverFail, firstCover ?? "-"))
            }
            return
        }
        if env["IK_TL"] == "v068" {
            // 0.6.8：换句动画不出行、点按三种样式循环、通知入场只播一遍、流光描边和背光（用 IK_glowBorder=1 等打开）
            let ctl = IKController.shared()!
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width
            let sys = CGRect(x: (sw - 250.67) / 2, y: p.islandTop, width: 250.67, height: p.cutoutHeight)
            var sampling = false, frames = 0, coverFail = 0
            var firstCover: String?
            var states: [String] = []
            let sampler = Timer.scheduledTimer(withTimeInterval: 1.0 / 120, repeats: true) { _ in
                guard sampling else { return }
                frames += 1
                if let problem = HarnessHUD.coverageProblem(forSystemRect: sys) { coverFail += 1; firstCover = firstCover ?? problem }
            }
            func shown() -> String { "\(ctl.value(forKey: "shownState") ?? "?")" }
            at(0.2, "system compact 250.67") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric A") { m.h_setTitle("晴天", artist: "你不能理所当然了你的资格", album: "叶惠美", duration: 269, playing: true) }
            at(2.0, "start sampling") { sampling = true; states.append(shown()) }
            at(3.0, "lyric B (line change)") { m.h_setTitle("晴天", artist: "我需要更多安全感", album: "叶惠美", duration: 269, playing: true) }
            at(4.0, "tap 1") { ctl.perform(NSSelectorFromString("tapped:"), with: nil); states.append(shown()) }
            at(5.0, "lyric C (line change in next style)") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(6.0, "tap 2") { ctl.perform(NSSelectorFromString("tapped:"), with: nil); states.append(shown()) }
            at(7.0, "tap 3") { ctl.perform(NSSelectorFromString("tapped:"), with: nil); states.append(shown()) }
            at(8.0, "notification") {
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小明", message: "今晚一起吃饭吗？", avatar: nil)
            }
            at(10.0, "dismiss") { ctl.perform(NSSelectorFromString("dismissNotification")) }
            at(11.5, "report") {
                sampling = false
                sampler.invalidate()
                self.log(String(format: "v068 frames=%d coverFail=%d states=%@ firstCover=%@", frames, coverFail,
                                states.joined(separator: ">"), firstCover ?? "-"))
            }
            return
        }
        if env["IK_TL"] == "flystyles" {
            // 0.7.16 飞过时的动画：三行各放一种（彗星 / 纸飞机 / 跳跳），一张截图里对比；随后再用“每条随机”连发三条
            let ctl = IKController.shared()!
            let p = IKPrefs.shared()!
            at(0.3, "rotate to landscape") {
                ctl.orientation = .landscapeRight
                ctl.suspended = true
                ctl.refresh()
            }
            let icon: (UIColor) -> UIImage = { color in
                UIGraphicsImageRenderer(size: CGSize(width: 56, height: 56)).image { ctx in
                    color.setFill()
                    ctx.fill(CGRect(x: 0, y: 0, width: 56, height: 56))
                }
            }
            at(0.6, "comet") {
                p.landscapeFlyStyle = 1
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "彗星", message: "身后拖着光尾和星屑", avatar: icon(.systemGreen))
            }
            at(0.9, "paper plane") {
                p.landscapeFlyStyle = 2
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "纸飞机", message: "牵着横幅飞", avatar: icon(.systemBlue))
            }
            at(1.2, "bounce") {
                p.landscapeFlyStyle = 3
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "跳跳", message: "一路小跳着过去", avatar: icon(.systemOrange))
            }
            at(9.5, "three at once, random styles") {
                p.landscapeFlyStyle = 4
                for i in 0..<3 {
                    ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "随机 \(i + 1)", message: "每条抽一种", avatar: icon(.systemPink))
                }
            }
            return
        }
        if env["IK_TL"] == "fly" {
            // 这条时间线核对的是排队和结束事件的次数，时刻按“简洁”样式算好的：没有指定样式时固定用简洁
            if env["IK_landscapeFlyStyle"] == nil { IKPrefs.shared()!.landscapeFlyStyle = 0 }
            // 0.7.11 横屏：岛不显示，消息从屏幕上方飞过。模拟器窗口不转，舞台自己转 90°，截图里是沿着右侧边自上而下飞
            let ctl = IKController.shared()!
            // 每条横幅结束（飞完、被清掉、从队里丢掉）时控制器发一次结束事件：这里只数，不参与
            var endedTokens: [UInt] = []
            NotificationCenter.default.addObserver(forName: Notification.Name(IKNotificationPresentationDidEndNotification), object: nil, queue: nil) { note in
                if let token = (note.userInfo?["token"] as? NSNumber)?.uintValue { endedTokens.append(token) }
            }
            // 每个探针核对一次：ended 是结束事件的次数（必须和不同编号的个数相等），flying / waiting 是舞台上在飞和排队的条数，
            // stale 是作废的定时任务到期后直接退出的次数。nil 表示这一项不核对。对不上的记下来，最后给出 verdict
            var mismatches: [String] = []
            log("verdict pending")
            let report: (String, Int, Int?, Int?, Int?) -> Void = { [weak self] what, wantEnded, wantFlying, wantWaiting, wantStale in
                let stage = ctl.value(forKey: "flyStage") as? NSObject
                let flying = (stage?.value(forKey: "items") as? [Any])?.count ?? 0
                let waiting = (stage?.value(forKey: "waiting") as? [Any])?.count ?? 0
                let stale = (stage?.value(forKey: "stalePumpsIgnored") as? NSNumber)?.intValue ?? 0
                let ended = endedTokens.count, distinct = Set(endedTokens).count
                let ok = ended == wantEnded && distinct == ended && (wantFlying ?? flying) == flying &&
                         (wantWaiting ?? waiting) == waiting && (wantStale ?? stale) == stale
                if !ok { mismatches.append(what) }
                self?.log("fly ended=\(ended) distinct=\(distinct) flying=\(flying) waiting=\(waiting) stale=\(stale) (\(what)) \(ok ? "ok" : "MISMATCH")")
            }
            at(0.3, "rotate to landscape") {
                ctl.orientation = .landscapeRight
                ctl.suspended = true
                ctl.refresh()
            }
            at(0.6, "message 1") { ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小明", message: "今晚一起吃饭吗？", avatar: nil) }
            at(1.0, "message 2 while the first is still entering") {
                ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "小红", message: "收到，我大概七点到，你们先点菜不用等我，路上有点堵", avatar: nil)
            }
            // 再连发四条：三行都占着时后面的排队，空出一行飞一条，不重叠
            at(1.4, "four more at once") {
                for (i, text) in ["第三条", "第四条：三行都占着，要排队", "第五条", "第六条"].enumerated() {
                    ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "群聊 \(i + 3)", message: text, avatar: nil)
                }
            }
            at(3.2, "probe mid-flight") { report("all six still on the way", 0, nil, nil, 0) }
            // 六条都自己飞完了：结束事件应当正好六次、六个不同的编号
            at(10.6, "probe after the first six left") { report("six flew to the end", 6, 0, 0, 0) }
            // 再来五条短的（三条在飞、两条排队，留下一个约 1.2 秒后到期的定时任务），随即转回竖屏：五条当场结束
            at(11.0, "five more at once") {
                for i in 0..<5 {
                    ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "第二批 \(i + 1)", message: "转屏前的消息", avatar: nil)
                }
            }
            at(11.3, "rotate to portrait") {
                ctl.orientation = .portrait
                ctl.suspended = false
                ctl.refresh()
                report("five cleared by the rotation", 11, 0, 0, 0)
            }
            // 转回横屏马上又来四条长的（空行要等约 2.5 秒）：第二批留下的定时任务先到期，它不该动这一批
            at(11.5, "landscape again, four long ones at once") {
                ctl.orientation = .landscapeRight
                ctl.suspended = true
                ctl.refresh()
                for i in 0..<4 {
                    ctl.showNotification(withBundle: "com.tencent.xin", appName: "微信", title: "第三批 \(i + 1)",
                                         message: "转回横屏后收到的一条很长的消息，长到横幅要用最宽的那一种，所以同一行要等两秒多才能再放一条", avatar: nil)
                }
                report("three flying, one waiting", 11, 3, 1, 0)
            }
            at(13.1, "probe after the cancelled wake-up came due") { report("the cancelled wake-up exited and the fourth still waits", 11, 3, 1, 1) }
            at(14.8, "probe after the fourth took off") { report("the fourth took off at its own time", 11, 4, 0, 1) }
            at(22.6, "probe after everything left") { [weak self] in
                report("fifteen in total, each ended once", 15, 0, 0, 1)
                // drive.py 看这一行：没有它（时间线没跑完）或者不是 PASS 都算失败
                self?.log(mismatches.isEmpty ? "verdict=PASS" : "verdict=FAIL " + mismatches.joined(separator: "; "))
            }
            return
        }
        if env["IK_TL"] == "recordtap" {
            // 0.6.9：只有录屏时胶囊挂在系统岛正下方，不和它相交；点它不会收起，也不切换
            let ctl = IKController.shared()!
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width
            let sys = CGRect(x: (sw - 177.67) / 2, y: p.islandTop, width: 177.67, height: p.cutoutHeight)
            at(0.2, "system shows its own recording indicator") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            at(0.6, "recording starts, no music") { HarnessHUD.setScreenCaptured(true) }
            at(6.5, "probe record state (below the system island)") {}
            at(7.0, "tap record capsule") { ctl.perform(NSSelectorFromString("tapped:"), with: nil) }
            at(7.8, "probe after tap (still shown)") {}
            return
        }
        if env["IK_TL"] == "fit" {
            // 0.6.9 贴合原生岛：原生岛有活动（177.67 宽）时，紧凑态 / 悬挂歌词（IK_musicStyle=1 / 2）= 原生岛四周外扩 4.5；
            // 活动消失（缩回开孔）后恢复成设置里的大小
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width
            let sys = CGRect(x: (sw - 177.67) / 2, y: p.islandTop, width: 177.67, height: p.cutoutHeight)
            let idle = CGRect(x: (sw - p.cutoutWidth) / 2, y: p.islandTop, width: p.cutoutWidth, height: p.cutoutHeight)
            at(0.2, "system music activity 177.67") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            at(0.4, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(2.6, "probe fitted") {}
            at(3.0, "system activity dismissed") { HarnessHUD.setSystemFrames([NSValue(cgRect: idle)]) }
            at(4.6, "probe regular size") {}
            at(5.0, "system activity back") { HarnessHUD.setSystemFrames([NSValue(cgRect: sys)]) }
            at(6.6, "probe fitted again") {}
            return
        }
        if env["IK_TL"] == "align" {
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(2.0, "probe") { self.log(String(format: "align firstRowCenterOffset=%.2f", HarnessHUD.firstRowCenterOffset())) }
            return
        }
        if env["IK_TL"] == "adaptive" {
            // 覆盖模式跟着系统岛的实际大小走：读不到 → 按最宽留；读得到 → 刚好盖住；系统岛展开 → 让开
            let p = IKPrefs.shared()!
            let sw = UIScreen.main.bounds.width, top = p.islandTop, h = p.cutoutHeight
            func pill(_ w: CGFloat) -> NSValue { NSValue(cgRect: CGRect(x: (sw - w) / 2, y: top, width: w, height: h)) }
            at(0.3, "track starts, system island unknown") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.2, "tap -> compact, still unknown") { IKController.shared().perform(NSSelectorFromString("tapped:"), with: nil) }
            at(2.0, "probe") {}
            at(2.2, "system: inert") { HarnessHUD.setSystemFrames([pill(p.cutoutWidth)]) }
            at(3.0, "probe") {}
            at(3.2, "system: compact 250.67") { HarnessHUD.setSystemFrames([pill(250.67)]) }
            at(4.0, "probe") {}
            at(4.2, "system: compact 320") { HarnessHUD.setSystemFrames([pill(320)]) }
            at(5.0, "probe") {}
            at(5.2, "system: 250.67 + detached circle") {
                HarnessHUD.setSystemFrames([pill(250.67), NSValue(cgRect: CGRect(x: sw / 2 + 125.33 + 8, y: top, width: h, height: h))])
            }
            at(6.0, "probe") {}
            at(6.2, "system: expanded 407x160") {
                HarnessHUD.setSystemFrames([NSValue(cgRect: CGRect(x: (sw - 407.33) / 2, y: top, width: 407.33, height: 160))])
            }
            at(7.0, "probe (should be hidden)") {}
            at(7.4, "system: back to compact 250.67") { HarnessHUD.setSystemFrames([pill(250.67)]) }
            at(8.2, "probe") {}
            at(8.4, "notification while music plays") {
                IKController.shared().showNotification(withBundle: "com.apple.MobileSMS", appName: "信息", title: "小明",
                                                       message: "今晚一起吃饭吗？", avatar: nil)
            }
            at(9.4, "probe notif") {}
            at(9.6, "system: compact 340 during notification") { HarnessHUD.setSystemFrames([pill(340)]) }
            at(10.4, "probe notif widened") {}
            return
        }
        if env["IK_TL"] == "scroll" {
            // 长歌词从头滚到尾：开头时 track 左边缘应在 0（看到文字开头），结尾时右边缘应等于行宽（看到文字末尾）
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric 1") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(5.0, "lyric 2 (long)") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: true) }
            for t in [5.4, 5.9, 6.4, 7.6] { rows(t, "rows") }
            return
        }
        if env["IK_TL"] == "marquee" {
            // 没有歌词、歌名很长：来回滚动。暂停时应停在原地，继续后从那里接着滚
            let title = "这是一个特别特别长的歌名用来检查来回滚动在暂停之后会不会跳回开头"
            at(0.3, "track starts") { m.h_setTitle(title, artist: "某某歌手", album: "专辑", duration: 269, playing: true) }
            for t in [1.5, 4.0, 4.8] { rows(t, "rows playing") }
            at(5.0, "pause") { m.h_setTitle(title, artist: "某某歌手", album: "专辑", duration: 269, playing: false) }
            for t in [5.3, 6.8] { rows(t, "rows paused") }
            at(7.0, "resume") { m.h_setTitle(title, artist: "某某歌手", album: "专辑", duration: 269, playing: true) }
            for t in [7.2, 8.6] { rows(t, "rows resumed") }
            return
        }
        if env["IK_TL"] == "resume" {
            // 长歌词唱到一半暂停，过一会儿继续：暂停期间填色和滚动应当停住，继续后接着走
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.0, "lyric 1") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
            at(7.0, "lyric 2 (long)") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: true) }
            at(9.0, "pause") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: false) }
            at(12.0, "resume") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: true) }
            return
        }
        if env["IK_TL"] == "pause" {
            at(0.3, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
            at(1.5, "pause") {
                m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: false)
                HarnessHUD.setPauseGrace(0.3)
            }
            for t in [1.9, 2.1, 2.3, 2.6, 3.0, 4.0] { at(t, "probe") {} }
            return
        }
        at(0.5, "track starts") { m.h_setTitle("晴天", artist: "周杰伦", album: "叶惠美", duration: 269, playing: true) }
        at(2.0, "lyric 1 (short)") { m.h_setTitle("晴天", artist: "故事的小黄花", album: "叶惠美", duration: 269, playing: true) }
        at(6.0, "lyric 2 (long)") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: true) }
        at(8.0, "probe mid long line") {}
        at(10.6, "pause") {
            m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: false)
            HarnessHUD.setPauseGrace(1.6)
        }
        at(12.4, "probe during vanish") {}
        at(13.2, "probe hidden") {}
        at(14.0, "demo via darwin") { notify_post("com.islandkit.demo/transition") }
        at(14.4, "probe demo appearing") {}
        at(15.4, "probe demo shown") {}
        at(16.1, "probe demo retracting") {}
        at(17.2, "probe after demo") {}
        at(18.0, "resume playing") { m.h_setTitle("晴天", artist: long, album: "叶惠美", duration: 269, playing: true) }
        at(18.9, "tap (collapse to compact)") { IKController.shared().perform(NSSelectorFromString("tapped:"), with: nil) }
        at(20.0, "probe compact") {}
        at(20.4, "notification") {
            IKController.shared().showNotification(withBundle: "com.apple.MobileSMS", appName: "信息", title: "小明",
                                                   message: "今晚一起吃饭吗？这是一条比较长的通知正文用来看截断效果是否正常", avatar: nil)
        }
        at(21.6, "probe notif") {}
    }
}
