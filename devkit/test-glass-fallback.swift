import UIKit
import SwiftUI

// Exercise the same UIKit controls and binding callbacks used by GlassAnchor
// before a WKWebView exists. No render server or JavaScript is involved.
@main
struct GlassFallbackTest {
    @MainActor static func checkSwitchRim() {
        for scheme in [ColorScheme.light, .dark] {
            for on in [false, true] {
                let rim = IKSwitchRim(isOn: on).frame(width: 51, height: 31).environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: rim)
                renderer.scale = 3
                guard let image = renderer.cgImage else { fatalError("no switch rim image") }
                let w = image.width, h = image.height
                var pixels = [UInt8](repeating: 0, count: w * h * 4)
                pixels.withUnsafeMutableBytes { bytes in
                    let ctx = CGContext(data: bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                        bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
                }
                var contrasted = 0
                for i in stride(from: 0, to: pixels.count, by: 4) {
                    // Premultiplied gray on black or white, compared with that same background.
                    let delta = scheme == .dark ? Int(pixels[i]) : Int(pixels[i+3]) - Int(pixels[i])
                    if delta >= 40 { contrasted += 1 }
                }
                precondition(contrasted > 500 && pixels[4 * ((h/2)*w + w/2) + 3] == 0)
                print("Switch rim \(scheme) on=\(on): \(contrasted) contrasting pixels; center clear")
            }
        }
    }

    @MainActor static func main() {
        checkSwitchRim()
        var recovery = GlassProcessRecovery()
        precondition(!recovery.takeRetry(visible:false,active:true,now:1))
        precondition(!recovery.takeRetry(visible:true,active:false,now:2))
        precondition(recovery.takeRetry(visible:true,active:true,now:3))
        precondition(!recovery.takeRetry(visible:true,active:true,now:4))
        precondition(recovery.takeRetry(visible:true,active:true,now:33))
        print("Web process retry passed: background, detached, foreground and repeated termination")
        var paint = GlassPagePaint()
        let rect = CGRect(x:10,y:30,width:300,height:48)
        let original = GlassPagePaint.Row(rect:rect, confirmation:4)
        func owns() -> Bool { paint.owns("a",rect:rect,confirmation:4) }
        paint.submitted(1, rows:["a":original,"b":original])
        precondition(!owns())
        precondition(paint.commit(1, ids:[]) && !owns())   // Mounted, GPU unavailable.
        paint.update(1, ids:["a","unknown"])
        precondition(owns() && !paint.owns("unknown",rect:rect,confirmation:4))
        precondition(!paint.owns("b",rect:rect,confirmation:4))
        precondition(!paint.owns("a",rect:rect.offsetBy(dx:0,dy:5),confirmation:4))
        precondition(!paint.owns("a",rect:rect,confirmation:5))
        paint.submitted(2,rows:[:])
        precondition(paint.commit(2,ids:[]) && !owns())
        paint.update(1,ids:["a"])
        precondition(!owns() && !paint.commit(1,ids:["a"]))
        paint = GlassPagePaint()
        precondition(!paint.commit(2,ids:["a"]) && !owns())
        print("Paint ownership passed: cold, mount without GPU, partial draw, moved/reused row, empty viewport, stale ACK and recovery")
        let marker = GlassMarker(frame: CGRect(x: 0,y: 0,width: 320,height: 50))
        var events: [String] = []
        var value: Any?
        marker.activated = { kind, raw in events.append(kind); value = raw }
        func configure(_ type: String, _ fields: [String:Any] = [:]) {
            marker.item = ["type":type,"label":"控制","disabled":false].merging(fields) { _, new in new }
            marker.updateNativeControl()
            marker.updateAccessibility()
            marker.layoutIfNeeded()
        }
        func control<T: UIControl>(_ type: T.Type) -> T {
            let stack = marker.subviews.compactMap { $0 as? UIStackView }.first!
            return stack.arrangedSubviews.compactMap { $0 as? T }.first!
        }
        // Dispatch the registered target/actions without a UIApplication event loop.
        func send(_ control: UIControl, _ event: UIControl.Event) {
            for action in control.actions(forTarget: marker, forControlEvent: event) ?? [] {
                marker.perform(NSSelectorFromString(action), with: control)
            }
        }
        configure("button")
        let button = control(UIButton.self)
        precondition(!marker.usesGlass && button.configuration?.title == "控制")
        // 次要动作用中性底色：整页的按钮不会糊成同一块强调色
        precondition(button.configuration?.baseBackgroundColor == .tertiarySystemFill)
        configure("button", ["tint":"#ff0000"])
        precondition(control(UIButton.self).configuration?.baseBackgroundColor != .tertiarySystemFill)
        func buttonReceivesTouch() -> Bool {
            marker.layoutIfNeeded()
            let middle = CGPoint(x:marker.bounds.midX,y:marker.bounds.midY)
            return marker.hitTest(middle, with:nil)?.isDescendant(of:button) == true
        }
        precondition(buttonReceivesTouch())
        send(button,.touchUpInside)
        precondition(events == ["press"])
        marker.showGlass(true)
        precondition(!buttonReceivesTouch())
        send(button,.touchUpInside)
        precondition(marker.usesGlass && events == ["press"])
        marker.showGlass(false)
        precondition(buttonReceivesTouch())
        send(button,.touchUpInside)
        precondition(!marker.usesGlass && events == ["press","press"])
        configure("switch", ["value":false,"confirmedSwitch":true])
        let toggle = control(UISwitch.self)
        toggle.isOn = true
        send(toggle,.valueChanged)
        precondition(value as? Bool == true && !toggle.isOn)
        configure("switch", ["value":true])
        precondition(toggle.isOn && marker.accessibilityValue == "开")
        // 开关同样只剩控件本体：标题是外面原生的一行
        precondition(marker.subviews.compactMap { $0 as? UIStackView }.first?
            .arrangedSubviews.compactMap { ($0 as? UILabel)?.text }.isEmpty == true)
        precondition(marker.accessibilityLabel == "控制")
        configure("tabs", ["choices":["甲","乙"],"value":"0"])
        let segments = control(UISegmentedControl.self)
        segments.selectedSegmentIndex = 1
        send(segments,.valueChanged)
        precondition(value as? String == "1")
        // 选择器这一行的标题由原生那一行画在行首，控件本身只显示当前值（行尾），不再重复标题
        configure("select", ["choices":["甲","乙"],"value":"1"])
        let menu = control(UIButton.self)
        precondition(menu.configuration?.title == "乙" && menu.configuration?.subtitle == nil)
        precondition(menu.menu?.children.count == 2)
        precondition((menu.menu?.children.last as? UIAction)?.state == .on)
        marker.accessibilityDecrement()
        precondition(value as? String == "0")
        configure("slider", ["min":-2.0,"max":2.0,"value":0.5,"step":0.1])
        let slider = control(UISlider.self)
        precondition(slider.minimumValue == -2 && slider.maximumValue == 2 && slider.value == 0.5)
        events.removeAll()
        send(slider,.touchDown)
        marker.showGlass(true)
        precondition(!marker.usesGlass)
        slider.value = 1.5
        send(slider,.valueChanged)
        precondition(value as? Double == 1.5)
        send(slider,.touchUpInside)
        precondition(events == ["begin","change","end"])
        marker.showGlass(true)
        precondition(marker.usesGlass)
        marker.detach()
        precondition(!marker.usesGlass)
        configure("button", ["disabled":true])
        let disabled = control(UIButton.self)
        let count = events.count
        send(disabled,.touchUpInside)
        precondition(!disabled.isEnabled && events.count == count)
        // 审查 #643 阻塞 2：按住开关 / 拖滑杆时透镜会探出控件那一格，
        // 遮罩要放出这一圈；命中判定不跟着放大，仍然只认控件本身
        let host = UIView(frame: CGRect(x:0,y:0,width:390,height:400))
        func outset(_ type: String, _ size: CGSize) -> CGRect {
            let probe = GlassMarker(frame: CGRect(x:40,y:100,width:size.width,height:size.height))
            probe.item = ["type":type,"label":"控制","disabled":false]
            probe.updateNativeControl()
            host.addSubview(probe)
            return probe.paintRect(in: host)
        }
        // 官方开关：轨道 63.93 pt，按住关闭端时透镜中心距左缘 21 pt、半宽 29.30 pt，探出 8.3 pt
        let switchPaint = outset("switch", CGSize(width:64,height:48))
        precondition(switchPaint.minX <= 40 - 8.3 && switchPaint.maxX >= 104 + 8.3)
        precondition(switchPaint.minY < 100 && switchPaint.maxY > 148)
        // 官方滑杆：按住时透镜半宽 45.9 pt，两端最多探出约 20 pt
        let sliderPaint = outset("slider", CGSize(width:300,height:40))
        precondition(sliderPaint.minX <= 40 - 20.2 && sliderPaint.maxX >= 340 + 20.2)
        // 官方按钮按住时每侧涨 MAX_GROW_PX = 6 pt，静止时下面还有一层阴影：一行玻璃和动作按钮同样要放出来
        for swelling in ["row","button"] {
            let paint = outset(swelling, CGSize(width:320,height:48))
            precondition(paint.minX <= 40 - 6 && paint.maxX >= 360 + 6)
            precondition(paint.minY <= 100 - 4 && paint.maxY >= 148 + 4)
        }
        // 不会涨也没有外挂透镜的：分段和选择器仍然画在自己那一格里
        for plain in ["tabs","select"] {
            precondition(outset(plain, CGSize(width:200,height:48)) == CGRect(x:40,y:100,width:200,height:48))
        }
        print("Paint outset passed: switch, slider, row and button release the pressed lens and shadow; tabs and select stay in their cell")
        // 一行玻璃的原生样子：标题、取值、箭头都在，按下去走的是同一个闭包
        configure("row", ["label":"应用通知","detail":"32 个应用","chevron":true,"iconName":"bell.badge.fill","iconFill":"#ff3b30"])
        let rowButton = control(UIButton.self)
        let texts = rowButton.subviews.flatMap { $0.subviews.compactMap { ($0 as? UIStackView)?.arrangedSubviews ?? [$0] } }
        precondition(!texts.isEmpty)
        func labels(_ v: UIView) -> [String] {
            ((v as? UILabel).map { [$0.text ?? ""] } ?? []) + v.subviews.flatMap(labels)
        }
        let shown = labels(rowButton).filter { !$0.isEmpty }
        precondition(shown.contains("应用通知") && shown.contains("32 个应用"))
        events.removeAll()
        send(rowButton,.touchUpInside)
        precondition(events == ["press"])
        precondition(marker.accessibilityLabel == "应用通知" && marker.accessibilityTraits.contains(.button))
        configure("row", ["label":"极光","gradient":["#35F2C5","#4AA8FF"],"check":true,"compact":true])
        precondition(control(UIButton.self).layer.sublayers?.contains { $0 is CAGradientLayer } == true)
        precondition(marker.accessibilityTraits.contains(.selected))
        print("Glass row passed: native leading title, trailing detail, shared press action, gradient swatch")
        precondition(!GlassPagePaint.aligned(origin:CGPoint(x:0,y:450),offset:CGPoint(x:0,y:400)))
        precondition(GlassPagePaint.aligned(origin:CGPoint(x:0,y:450),offset:CGPoint(x:0,y:450)))
        let viewport = UIView(frame:CGRect(x:0,y:0,width:320,height:400))
        let list = UIScrollView(frame:viewport.bounds)
        viewport.addSubview(list)
        list.contentSize = CGSize(width:320,height:1100)
        list.contentOffset.y = 450
        var tapped:[String] = []
        for (label,y) in [("上",550),("下",600)] {
            let row = GlassMarker(frame:CGRect(x:0,y:y,width:320,height:50))
            row.item = ["type":"button","label":label,"disabled":false]
            row.activated = { _,_ in tapped.append(label) }
            row.updateNativeControl()
            list.addSubview(row)
            row.layoutIfNeeded()
            row.showGlass(GlassPagePaint.aligned(origin:list.contentOffset,offset:CGPoint(x:0,y:400)))
        }
        guard let hit=viewport.hitTest(CGPoint(x:155,y:175),with:nil) as? UIButton,
              let target=hit.allTargets.first as? GlassMarker,
              let selector=hit.actions(forTarget:target,forControlEvent:.touchUpInside)?.first else {
            fatalError("expected the lower native button under the viewport point")
        }
        target.perform(NSSelectorFromString(selector),with:hit)
        precondition(tapped == ["下"])
        print("UIKit viewport hit passed: native 450 / web 400, only the lower action fired")
        print("UIKit fallback passed: navigation action, confirmed switch, segments, menu, slider ownership and flush, detach, disabled action")
    }
}
