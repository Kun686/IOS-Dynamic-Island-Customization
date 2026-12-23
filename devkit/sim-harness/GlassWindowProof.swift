import UIKit
import WebKit

// Exercise the shipped document with no simulated pixels or commit messages.
@MainActor func verifyRestingGlass(in window: UIWindow) {
    let root = UIViewController()
    window.rootViewController = root
    window.makeKeyAndVisible()
    let scroll = UIScrollView(frame: root.view.bounds)
    scroll.contentInsetAdjustmentBehavior = .never
    root.view.addSubview(scroll)
    scroll.contentSize = scroll.bounds.size
    let items: [[String:Any]] = [
        ["type":"switch", "label":"显示歌词", "value":false, "disabled":false],
        ["type":"slider", "label":"玻璃厚度", "value":6.0, "min":0.0, "max":24.0, "step":0.5, "disabled":false]
    ]
    let rows = items.enumerated().map { index, item in
        let row = GlassMarker(frame:CGRect(x:16,y:96+index*80,width:300,height:56))
        row.item = item
        row.updateNativeControl()
        scroll.addSubview(row)
        return row
    }
    let start = CACurrentMediaTime()
    var stableSince: CFTimeInterval?
    func check() {
        let now = CACurrentMediaTime()
        if rows.allSatisfy(\.usesGlass) { stableSince = stableSince ?? now }
        else { stableSince = nil }
        if let stableSince, now - stableSince >= 2.1 {
            guard let page = rows[0].verificationWebView else { fatalError("missing live WebKit page") }
            let inspect = """
                Array.from(document.querySelectorAll('[data-control] canvas'), canvas => {
                  const x = Math.floor(canvas.width/2), h = canvas.height;
                  const rgba = canvas.getContext('2d').getImageData(x,0,1,h).data;
                  let ink = 0;
                  for (let i=3; i<rgba.length; i+=4) if (rgba[i]) ink++;
                  return {ink, centre:rgba[4*Math.floor(h/2)+3]};
                })
                """
            let timeout = DispatchWorkItem { fatalError("timed out reading the live WebKit canvas") }
            DispatchQueue.main.asyncAfter(deadline:.now()+3, execute:timeout)
            page.evaluateJavaScript(inspect) { result, error in
                timeout.cancel()
                guard error == nil, let pixels = result as? [[String:Int]], pixels.count == 2,
                      pixels.allSatisfy({ ($0["ink"] ?? 0) > 0 }), rows.allSatisfy(\.usesGlass)
                else { fatalError("missing resting output: \(String(describing:error))") }
                NSLog("IKH resting WebKit tracks passed: %@", String(describing:pixels))
            }
            return
        }
        precondition(now - start < 10, "resting switch/slider never retained glass ownership")
        DispatchQueue.main.asyncAfter(deadline:.now()+0.1) { check() }
    }
    check()
}

// The harness runs this inside its normal UIApplication lifecycle.
@MainActor func verifyGlassWindowRouting(in window: UIWindow) {
    let root = UIViewController()
    window.rootViewController = root
    window.isHidden = false
    defer { window.isHidden = true }
    root.view.frame = window.bounds
    let scroll = UIScrollView(frame:CGRect(x:0,y:0,width:320,height:400))
    scroll.contentInsetAdjustmentBehavior = .never
    root.view.addSubview(scroll)
    scroll.contentSize = CGSize(width:320,height:1100)
    var actions: [String] = []
    let rows = [("上",550),("下",600)].map { name,y in
        let row = GlassMarker(frame:CGRect(x:0,y:y,width:320,height:50))
        row.item = ["type":"button","label":name,"disabled":false]
        row.activated = { event,_ in if event=="press" { actions.append(name) } }
        row.updateNativeControl()
        scroll.addSubview(row)
        row.layoutIfNeeded()
        return row
    }
    guard let page = rows[0].verificationWebView else { fatalError("missing production web overlay") }
    page.scrollView.contentSize = CGSize(width:320,height:800)
    scroll.contentOffset.y = 400
    rows[0].verifyWebCommit(rows)
    precondition(rows.allSatisfy(\.usesGlass),"aligned web rows should be visible")
    scroll.contentOffset.y = 450  // WebKit's old document can still only scroll to 400.
    precondition(page.frame.minY == 450 && page.scrollView.contentOffset.y == 400)
    precondition(rows.allSatisfy { !$0.usesGlass })
    let point = rows[1].convert(CGPoint(x:155,y:25),to:window)
    guard let hit = window.hitTest(point,with:nil), hit.isDescendant(of:rows[1]),
          let button = hit as? UIButton ?? hit.superview as? UIButton else { fatalError("wrong native hit at displaced viewport") }
    for action in button.actions(forTarget:rows[1],forControlEvent:.touchUpInside) ?? [] {
        rows[1].perform(NSSelectorFromString(action),with:button)
    }
    precondition(actions == ["下"])
    page.scrollView.contentSize.height = 1100
    precondition(rows.allSatisfy(\.usesGlass))
    precondition(window.hitTest(point,with:nil)?.isDescendant(of:page) == true)
    print("Window hit passed: native 450 vs web 400, only lower button fires, aligned web takes ownership again")
}
