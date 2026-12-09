import SwiftUI
import UIKit

@main
struct BeadSettingsCapture {
    @MainActor static func main() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: fixture) }
        let store = Store(preferencesPath: fixture.path)
        store.s.beadsEnabled = true
        let hud = HUDRunStatus(read: { .running }, setEnabled: { _ in })
        await hud.refresh(for: .active)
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
        stage.beads?.onTap?()
        precondition(stage.beads?.accessibilityLabel == "已复制")
        BeadSample.dismantleUIView(stage, coordinator: ())
        precondition(stage.beads?.code == nil && stage.beads?.superview == nil)
        print("Settings preview: beads, live switch to reel, refresh, replay, sample tap and teardown passed")
        let page = BeadSettingsForm(picker: .constant(nil))
            .environmentObject(store).environmentObject(hud)
            .environment(\.horizontalSizeClass, .compact).environment(\.verticalSizeClass, .regular)
            .environment(\.locale, Locale(identifier: "zh_Hans"))
            .environment(\.colorScheme, .light)
            .frame(width: 393)
            .fixedSize(horizontal: false, vertical: true)
            .background(Color(uiColor: .systemGroupedBackground))
        let renderer = ImageRenderer(content: page)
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
