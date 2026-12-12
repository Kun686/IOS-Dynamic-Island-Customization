import Foundation
import SwiftUI

@main
struct AppearanceSettingsTest {
    static func main() throws {
        var checks = 0
        func check(_ passed: Bool, _ name: String) {
            if !passed { fputs("FAIL \(name)\n", stderr); exit(1) }
            checks += 1
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("preferences.plist")
        let resetFolder = folder.appendingPathComponent("reset")
        let resetURL = resetFolder.appendingPathComponent("prefs.plist")
        let resetStore = Store(preferencesPath: resetURL.path)
        let defaults = Settings()
        let migrated = Settings(dict: ["notifApps": ["com.apple.MobileSMS", "com.google.Gmail", "example.chat"]])
        check(migrated.beadsEnabled && migrated.beadSources == ["com.apple.mobilesms", "com.google.gmail"] &&
              migrated.beadHideCaptured && migrated.beadStay == 8 && migrated.codeStyle == 0, "old delivery choices migrate to beads")
        var custom = Settings(dict: ["notif": false, "beadsEnabled": true, "beadSources": ["com.apple.mobilemail"],
                                     "beadStay": 0, "codeStyle": 1, "beadColorMode": 2, "beadColor": "#A012BC",
                                     "beadHaptics": false, "beadTapCopy": false, "beadHideCaptured": false])
        custom = Settings(dict: custom.dict)
        check(custom.beadsEnabled && !custom.notif && custom.beadSources == ["com.apple.mobilemail"] &&
              custom.beadStay == 0 && custom.codeStyle == 1 && custom.beadColorMode == 2 && custom.beadColor == "#A012BC" &&
              !custom.beadHaptics && custom.dict["beadTapCopy"] == nil && !custom.beadHideCaptured, "bead settings survive reopening")
        let invalidBeads = Settings(dict: ["beadStay": -1, "beadColorMode": 99, "codeStyle": -1, "beadSources": ["example.chat"]])
        check(invalidBeads.beadStay == 8 && invalidBeads.beadColorMode == 0 && invalidBeads.codeStyle == 0 && invalidBeads.beadSources.isEmpty,
              "invalid choices fall back and unsupported sources stay excluded")
        check(resetStore.restore(.glass) == .alreadyDefault && !FileManager.default.fileExists(atPath: resetURL.path),
              "defaults need no write")
        resetStore.s.glassOptics.thickness = 19
        check(resetStore.restore(.glass) == .saveFailed, "restore reports a failed write")
        try FileManager.default.createDirectory(at: resetFolder, withIntermediateDirectories: false)
        check(resetStore.restore(.glass) == .restored && !resetStore.saveFailed, "retry writes in-memory defaults")
        var edit = resetStore.s
        edit.glassOptics = IKMaximumGlassOptics()
        edit.glassTintPercent = 53
        edit.landscapeGlassTintPercent = 7
        edit.liquidGlass = true
        edit.lyricOffsetX = -20
        edit.lyricOffsetY = 8
        edit.coverExtraWidth = 17
        edit.coverExtraHeight = 9
        edit.coverOffsetY = 2
        edit.capsuleLayouts = ["hang": CapsuleAdjustment(["left": 9]), "compact": CapsuleAdjustment(["x": -4])]
        resetStore.s = edit
        let externalReset = NSMutableDictionary(contentsOf: resetURL)!
        externalReset["defaultMusicView"] = 2
        externalReset["olderKey"] = "keep"
        try externalReset.write(to: resetURL)
        resetStore.setSliderEditing(true)
        resetStore.s.glassTintPercent = 42
        check(resetStore.restore(.glass) == .restored, "restore commits through a pending drag")
        resetStore.setSliderEditing(false)
        let disk = Store(preferencesPath: resetURL.path).s
        check(IKEqualGlassOptics(disk.glassOptics, defaults.glassOptics) && disk.glassTintPercent == defaults.glassTintPercent,
              "all five optics and tint reopen at defaults")
        check(disk.liquidGlass && disk.landscapeGlassTintPercent == 7 && disk.defaultMusicView == 2 &&
              disk.coverExtraWidth == 17 && disk.lyricOffsetX == -20 &&
              NSDictionary(contentsOf: resetURL)?["olderKey"] as? String == "keep", "restore is scoped")
        let fileNumber = try FileManager.default.attributesOfItem(atPath: resetURL.path)[.systemFileNumber] as? NSNumber
        check(resetStore.restore(.glass) == .alreadyDefault, "repeat reports already at defaults")
        let afterGlassReset = try FileManager.default.attributesOfItem(atPath: resetURL.path)[.systemFileNumber] as? NSNumber
        check(fileNumber != nil && fileNumber == afterGlassReset, "repeat does not replace the file")
        check(resetStore.restore(.lyricPosition) == .restored && resetStore.restore(.cover) == .restored &&
              resetStore.restore(.capsule(.hang)) == .restored, "position resets report saved")
        let positions = Store(preferencesPath: resetURL.path).s
        check(positions.lyricOffsetX == 0 && positions.lyricOffsetY == 0 && positions.coverExtraWidth == 3 &&
              positions.coverExtraHeight == 3 && positions.coverOffsetY == 0 && positions.capsuleLayouts["hang"] == nil &&
              positions.capsuleLayouts["compact"]?.x == -4, "reset only the requested position")
        // Returning the slider to its starting position leaves an explicit zero entry in older plists.
        let hangX = resetStore.adjustment(for: .hang, field: \.x)
        hangX.wrappedValue = 14
        hangX.wrappedValue = 0
        let zeroStore = Store(preferencesPath: resetURL.path)
        check(zeroStore.s.capsuleLayouts["hang"] == CapsuleAdjustment(), "fixture reopens with an explicit zero layout")
        let beforeZero = try FileManager.default.attributesOfItem(atPath: resetURL.path)[.systemFileNumber] as? NSNumber
        check(zeroStore.restore(.capsule(.hang)) == .alreadyDefault, "zero layout reports already at defaults")
        let afterZero = try FileManager.default.attributesOfItem(atPath: resetURL.path)[.systemFileNumber] as? NSNumber
        check(beforeZero != nil && beforeZero == afterZero, "zero layout reset does not rewrite the plist")
        print("Reset feedback: default, durable restore, failed save, retry and scoped position resets passed")
        try (["fixtureKey": "preserved", "glassThickness": 7] as NSDictionary).write(to: url)
        let store = Store(preferencesPath: url.path)
        func saved() -> NSDictionary? { NSDictionary(contentsOf: url) }
        func inode() throws -> NSNumber? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber
        }
        let position = store.adjustment(for: .notification, field: \.x)
        let beforeEntry = try inode()
        for _ in 0..<120 { position.wrappedValue = position.wrappedValue }
        let afterEntry = try inode()
        check(beforeEntry == afterEntry && store.s.capsuleLayouts["notification"] == nil,
              "opening the editor does not save or materialize a zero adjustment")
        position.wrappedValue = -13
        check(position.wrappedValue == -13 && Settings(dict: saved() as? [String: Any] ?? [:]).capsuleLayouts["notification"]?.x == -13,
              "notification position persists on an actual change")
        print("Notification editor: 120 unchanged slider updates caused no plist write; real adjustment saved")
        let viewport = CGSize(width: 320, height: 140)
        let cutout = CGRect(x: 106, y: 12, width: 108, height: 31)
        var sample = Settings(dict: [:])
        sample.capsuleLayouts["notification"] = CapsuleAdjustment(["left": -80, "right": -80, "top": -80, "bottom": -80])
        let minimum = sample.notificationSampleFrame(viewport: viewport, cutout: cutout)
        check(minimum.size == CGSize(width: 200, height: 44), "minimum inline notification below the island matches HUD")
        sample.placement = 1
        for x in [-120, 0, 120] {
            for y in [-120, 0, 120] {
                sample.capsuleLayouts["notification"] = CapsuleAdjustment(["x": x, "y": y, "top": -80, "bottom": -80])
                let frame = sample.notificationSampleFrame(viewport: viewport, cutout: cutout)
                check(frame.contains(cutout.insetBy(dx: -32, dy: 0)) && frame.maxY >= cutout.maxY + 51
                      && CGRect(origin: .zero, size: viewport).contains(frame), "inline cover at travel limits")
            }
        }
        var list = NotificationAppList()
        check(list.showsProgress, "first enumeration shows progress")
        let apps = ["A", "C"].map { AppInfo(id: $0, name: $0, icon: nil) }
        list.finish(apps)
        list.phase = .loading
        check(!list.showsProgress && list.apps.map(\.id) == ["A", "C"], "refresh keeps the existing rows and count")
        list.finish([])
        check(list.phase == .failed && list.apps.count == 2, "empty refresh preserves the last list for retry")
        list.finish([apps[1]])
        check(list.phase == .ready && list.apps.map(\.id) == ["C"], "retry replaces the snapshot on success")
        store.s.notifApps = ["A", "B"]
        let installed: Set<String> = ["A", "C"]
        store.setNotifications(true, for: installed)
        check(store.s.notifApps == ["A", "B", "C"], "enable all retains temporarily absent applications")
        store.setNotifications(false, for: installed)
        check(saved()?["notifApps"] as? [String] == ["B"], "disable all updates only enumerated applications on disk")
        let afterBatch = try inode()
        store.setNotifications(false, for: installed)
        store.setNotifications(true, for: [])
        let afterRepeat = try inode()
        check(afterBatch == afterRepeat, "unchanged or empty selections do not write")
        print("Notification cover and batch selection: travel limits, absent applications and repeated actions passed")
        let initial = try inode()
        store.setSliderEditing(true)
        for i in 1...120 { store.s.glassOptics.thickness = CGFloat(i % 24) }
        let afterDrag = try inode()
        check(initial != nil && initial == afterDrag && saved()?["glassThickness"] as? Double == 7, "120 slider updates defer disk I/O")
        let deadline = Date().addingTimeInterval(2)
        while saved()?["glassThickness"] as? Double != 0 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(saved()?["glassThickness"] as? Double == 0, "the live preview receives the current value during a drag")
        var external = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any] ?? [:]
        external["defaultMusicView"] = 2
        try (external as NSDictionary).write(to: url)
        store.s.glassOptics.thickness = 17
        store.setSliderEditing(false)
        check(saved()?["glassThickness"] as? Double == 17, "release flushes the latest snapshot before returning")
        store.s.glassOptics.thickness = 12
        RunLoop.main.run(until: Date().addingTimeInterval(0.07))
        check(saved()?["glassThickness"] as? Double == 12 && saved()?["fixtureKey"] as? String == "preserved" &&
              saved()?["defaultMusicView"] as? Int == 2, "old work cannot overwrite a later edit or unrelated HUD preference")
        print("Slider persistence: 120 changes, intermediate save and final flush passed")
        store.s.lyricColorMode = 2
        store.s.lyricColor = "#112233"
        let lyric = store.colorSelection(for: \.lyricColor)
        check(lyric.wrappedValue.hexString == "#112233", "picker starts with the persisted color")
        let beforeColor = try inode()
        for byte in 0..<120 {
            lyric.wrappedValue = Color(hex: String(format: "#%02X3355", byte))
        }
        let afterColor = try inode()
        check(store.s.lyricColor == "#773355", "each selection updates the live preview")
        check(beforeColor == afterColor && saved()?["lyricColor"] as? String == "#112233",
              "120 selections do not synchronously rewrite the plist")
        let colorDeadline = Date().addingTimeInterval(2)
        while saved()?["lyricColor"] as? String != "#773355" && Date() < colorDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.005))
        }
        check(saved()?["lyricColor"] as? String == "#773355", "color persists while picker stays open")

        let fields: [(WritableKeyPath<Settings, String>, String)] = [
            (\.lyricColor, "#334455"), (\.titleColor, "#EEEEEE"), (\.ringColor, "#808080"),
            (\.notifTitleColor, "#294F80"), (\.notifMessageColor, "#000000"), (\.accent, "#CC2460"),
            (\.lyricBaseColor, "#F6AD67"), (\.artistColor, "#3899AB")
        ]
        store.s.lyricBaseColorMode = 2
        store.s.artistColorMode = 2
        store.s.lyricFontStyle = 3
        store.s.showPastLyrics = false
        for (field, hex) in fields {
            store.colorSelection(for: field).wrappedValue = Color(hex: hex)
        }
        store.flushPendingEdits()
        let reopened = Store(preferencesPath: url.path)
        for (field, hex) in fields {
            check(reopened.colorSelection(for: field).wrappedValue.hexString == hex, "picker reopens at " + hex)
        }
        check(reopened.s.lyricColorMode == 2 && !store.saveFailed, "custom source survives reopening")
        check(reopened.s.lyricBaseColorMode == 2 && reopened.s.lyricFontStyle == 3, "unsung color and lyric face survive reopening")
        let legacyLyrics = Settings(dict: ["lyricColorMode": 2, "lyricColor": "#123456"])
        check(legacyLyrics.showPastLyrics && !reopened.s.showPastLyrics, "old preferences get the centered player layout and hiding past lyrics survives reopening")
        check(reopened.s.artistColorMode == 2 && legacyLyrics.artistColorMode == 0 &&
              Settings(dict: ["artistColorMode": 9]).artistColorMode == 0, "artist ink persists and old or invalid modes use the accent")
        check(legacyLyrics.lyricBaseColorMode == 3 && legacyLyrics.lyricFontStyle == 0 && legacyLyrics.lyricColor == "#123456",
              "older preferences keep their sung color and theme defaults")
        let invalidLyrics = Settings(dict: ["lyricBaseColorMode": -1, "lyricFontStyle": 88])
        check(invalidLyrics.lyricBaseColorMode == 3 && invalidLyrics.lyricFontStyle == 0, "invalid picker values use the defaults")
        lyric.wrappedValue = .white
        store.s.notif = false
        check(saved()?["lyricColor"] as? String == "#FFFFFF" && saved()?["notif"] as? Bool == false,
              "an ordinary toggle commits its value and the pending color")
        print("System color binding: 120 selections coalesced, seven colors and lyric font reopened")
        let old = Settings(dict: ["landscapeFlyStyle": 4])
        check(!old.liquidGlass && old.landscapeFlyOpacity == 100, "classic defaults for missing keys")
        check(old.landscapeFlyStyle == 4, "preserve an existing random selection")
        check(old.backlightRadius == 32, "default to a wider backlight for an old plist")
        check(old.glassTintPercent == 3 && old.glassOptics.edgeWidth == 6, "supply default optics for existing themes")
        check(old.landscapeGlassTintPercent == 55 && Settings(dict: ["glassTintPercent": 28.0]).landscapeGlassTintPercent == 28,
              "darken default banners and preserve an older customized tint")
        check(Settings(dict: ["glassTintPercent": 95.0, "glassRefractionWidth": 1.0]).glassTintPercent == 60 &&
              Settings(dict: ["glassRefractionWidth": 1.0]).glassOptics.edgeWidth == 2 &&
              Settings(dict: ["glassRefractionWidth": Double.nan]).glassOptics.edgeWidth == 6, "validate optics limits and nonfinite values")
        check(Settings(dict: ["backlightRadius": Double.nan]).backlightRadius == 32 &&
              Settings(dict: ["backlightRadius": 75.0]).backlightRadius == 48 &&
              Settings(dict: ["backlightRadius": 4.0]).backlightRadius == 16, "clamp malformed and out-of-range radii")
        check(!old.wechatWorkLinkedAvatar && !old.wechatLinkedAvatar && old.douyinAvatarHost.isEmpty, "existing settings grant no avatar network access")
        var legacyWidth = IKDefaultGlassOptics()
        legacyWidth.edgeWidth = 13
        check(IKEqualGlassOptics(Settings(dict: ["glassRefractionWidth": 13.0]).glassOptics, legacyWidth),
              "a width-only legacy preference preserves the other four defaults")
        let keys = ["glassThickness", "glassRefractiveIndex", "glassStrength", "glassRefractionWidth", "glassDispersion"]
        for (input, expected) in [(Double.nan, IKDefaultGlassOptics()), (-100.0, IKMinimumGlassOptics()), (100.0, IKMaximumGlassOptics())] {
            let values = Dictionary(uniqueKeysWithValues: keys.map { ($0, input) })
            check(IKEqualGlassOptics(Settings(dict: values).glassOptics, expected), "validate all persisted optical fields")
        }
        let optics = Settings(dict: ["glassThickness": 15.0, "glassStrength": 1.4, "glassRefractiveIndex": 1.52,
                                      "glassDispersion": 0.75, "glassRefractionWidth": 12.0])
        let savedOptics = Settings(dict: optics.dict).glassOptics
        check(savedOptics.thickness == 15 && savedOptics.strength == 1.4 && savedOptics.refractiveIndex == 1.52 &&
              savedOptics.dispersion == 0.75 && savedOptics.edgeWidth == 12, "round-trip all five optics independently")
        var edited = old
        edited.wechatLinkedAvatar = true
        edited.wechatWorkLinkedAvatar = true
        edited.douyinAvatarHost = "images.example.test"
        edited.liquidGlass = true
        edited.glassTintPercent = 38
        edited.landscapeGlassTintPercent = 8
        edited.glassOptics.edgeWidth = 9.5
        edited.backlightRadius = 45
        edited.capsuleLayouts["hang"] = CapsuleAdjustment(["x": 14.0, "height": 12.0])
        check(old.capsuleLayouts.isEmpty && CapsuleAdjustment(["x": Double.nan, "height": 200]).x == 0 &&
              CapsuleAdjustment(["width": -200]).left == -80, "validate per-style layout bounds and legacy defaults")
        check(Settings(dict: ["glassRefractionWidth": 21.0]).glassOptics.edgeWidth == 20, "allow wider refraction")
        check(!Settings(dict: ["netLyrics": true]).netLyrics && Settings(dict: ["networkFallbackWhenMissing": true]).netLyrics,
              "only the new optional fallback enables network matching after upgrading")
        var fallback = Settings(dict: ["networkFallbackWhenMissing": true])
        check(!fallback.netUpcomingLyrics, "existing network consent keeps current-line-only sessions local")
        fallback.netUpcomingLyrics = true
        check(Settings(dict: fallback.dict).netUpcomingLyrics, "the separate future-line query choice survives reopening")
        for style in CapsuleStyle.allCases {
            let v = CapsuleAdjustment(["width": 7, "height": -9])
            check(v.left == 3.5 && v.right == 3.5 && v.top == 0 && v.bottom == -9, "migrate signed legacy sizes")
            let edges = CapsuleAdjustment(["left": -12, "right": 200, "top": true, "bottom": Double.nan, "x": 5, "y": -7])
            var settings = old
            settings.capsuleLayouts[style.rawValue] = edges
            let restored = Settings(dict: settings.dict).capsuleLayouts
            check(restored.count == 1 && restored[style.rawValue]?.dict == ["left": -12, "right": 80, "top": 0, "bottom": 0, "x": 5, "y": -7],
                  "round-trip independent sanitized edges")
        }
        edited.landscapeFlyStyle = 5
        for opacity in [0.0, 45.0, 100.0] {
            edited.landscapeFlyOpacity = opacity
            let data = try PropertyListSerialization.data(fromPropertyList: edited.dict, format: .binary, options: 0)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            let saved = Settings(dict: plist as? [String: Any] ?? [:])
            check(saved.capsuleLayouts["hang"]?.x == 14 && saved.capsuleLayouts["hang"]?.bottom == 12 &&
                  saved.capsuleLayouts["compact"] == nil, "persist an independent hang adjustment")
            check(saved.wechatWorkLinkedAvatar && saved.wechatLinkedAvatar && saved.douyinAvatarHost == "images.example.test", "persist explicit image origins")
            check(saved.backlightRadius == 45, "round-trip the backlight radius")
            check(saved.glassTintPercent == 38 && saved.glassOptics.edgeWidth == 9.5 && saved.landscapeGlassTintPercent == 8,
                  "round-trip island and banner optics independently")
            check(saved.liquidGlass && saved.landscapeFlyStyle == 5 && saved.landscapeFlyOpacity == opacity,
                  "round-trip theme, concrete style and opacity through a binary plist")
        }
        check(Settings(dict: ["landscapeFlyOpacity": -20.0]).landscapeFlyOpacity == 0, "clamp negative opacity")
        check(Settings(dict: ["landscapeFlyOpacity": 120.0]).landscapeFlyOpacity == 100, "clamp excessive opacity")
        check(Settings(dict: ["landscapeFlyOpacity": Double.nan]).landscapeFlyOpacity == 100, "replace a nonfinite opacity")
        check(Settings(dict: ["glassTintPercent": 9.0]).glassTintPercent == 9, "preserve the device tint after upgrading")
        let invalid = Settings(dict: ["landscapeFlyStyle": 20, "liquidGlass": ["bad"], "landscapeFlyOpacity": "bad"])
        check(invalid.landscapeFlyStyle == 1 && !invalid.liquidGlass && invalid.landscapeFlyOpacity == 100,
              "recover from malformed or unknown values")
        print("Appearance settings: \(checks) checks passed")
    }
}
