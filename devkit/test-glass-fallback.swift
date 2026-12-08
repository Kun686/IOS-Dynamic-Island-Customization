import UIKit
import SwiftUI

// Render the production settings controls on a Catalyst host.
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

    @MainActor static func checkMovingRows() {
        struct Rows: View {
            var inserted: Bool
            var selected: Bool
            var body: some View {
                VStack(spacing: 0) {
                    if inserted { Color.clear.frame(height: 120) }
                    IKPresetSwatch(title: "极光", colors: [.red, .blue], selected: selected, action: {})
                        .frame(height: 60)
                    IKActionButton("删除", systemImage: "trash", kind: .destructive, compact: true, action: {})
                }
                .frame(width: 128, height: 230, alignment: .top)
                .background(.white)
                .environment(\.colorScheme, .light)
            }
        }
        let renderer = ImageRenderer(content: Rows(inserted: false, selected: false))
        renderer.scale = 1
        let width = 128, height = 230
        func pixels() -> [UInt8] {
            guard let image = renderer.cgImage, image.width == width && image.height == height else {
                fatalError("missing native row image")
            }
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { raw in
                let context = CGContext(data: raw.baseAddress, width: width, height: height,
                                        bitsPerComponent: 8, bytesPerRow: 4 * width,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            }
            return bytes
        }
        let unselected = pixels()
        renderer.content.selected = true
        let selected = pixels()
        func offset(_ x: Int, _ y: Int) -> Int { 4 * (y * width + x) }
        let left = offset(15, 19), right = offset(width - 16, 19)
        precondition(selected[left] > selected[left + 2] && selected[right] < selected[right + 2], "missing gradient")
        let checkArea = (6..<35).flatMap { y in (48..<80).map { x in offset(x, y) } }
        precondition(checkArea.filter { selected[$0] != unselected[$0] }.count > 80, "missing selection mark")
        let buttonArea = (60..<104).flatMap { y in (0..<width).map { x in offset(x, y) } }
        precondition(buttonArea.filter { Int(selected[$0]) - Int(selected[$0 + 1]) > 50 }.count > 20,
                     "missing destructive button label")
        renderer.content.inserted = true
        let moved = pixels()
        let size = offset(0, 104)
        let shift = offset(0, 120)
        precondition(moved[..<size].allSatisfy { $0 == 255 }, "pixels still visible at the former location")
        precondition(moved[shift..<(shift + size)].elementsEqual(selected[..<size]), "controls did not move together")
        renderer.content.inserted = false
        precondition(pixels() == selected, "controls did not return on row removal")
        print("Native rows: gradient, selection mark, destructive action and 120 pt insertion/removal passed")
    }

    @MainActor static func main() {
        checkSwitchRim()
        checkMovingRows()
    }
}
