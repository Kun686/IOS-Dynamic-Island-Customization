import UIKit

// Exercise the same UIKit controls and binding callbacks used by GlassAnchor
// before a WKWebView exists. No render server or JavaScript is involved.
@main
struct GlassFallbackTest {
    @MainActor static func main() {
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
