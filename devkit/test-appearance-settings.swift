import Foundation

@main
struct AppearanceSettingsTest {
    static func main() throws {
        var checks = 0
        func check(_ passed: Bool, _ name: String) {
            if !passed { fputs("FAIL \(name)\n", stderr); exit(1) }
            checks += 1
        }
        let old = Settings(dict: ["landscapeFlyStyle": 4])
        check(!old.liquidGlass && old.landscapeFlyOpacity == 100, "classic defaults for missing keys")
        check(old.landscapeFlyStyle == 4, "preserve an existing random selection")
        var edited = old
        edited.liquidGlass = true
        edited.landscapeFlyStyle = 5
        for opacity in [0.0, 45.0, 100.0] {
            edited.landscapeFlyOpacity = opacity
            let data = try PropertyListSerialization.data(fromPropertyList: edited.dict, format: .binary, options: 0)
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            let saved = Settings(dict: plist as? [String: Any] ?? [:])
            check(saved.liquidGlass && saved.landscapeFlyStyle == 5 && saved.landscapeFlyOpacity == opacity,
                  "round-trip theme, concrete style and opacity through a binary plist")
        }
        check(Settings(dict: ["landscapeFlyOpacity": -20.0]).landscapeFlyOpacity == 0, "clamp negative opacity")
        check(Settings(dict: ["landscapeFlyOpacity": 120.0]).landscapeFlyOpacity == 100, "clamp excessive opacity")
        check(Settings(dict: ["landscapeFlyOpacity": Double.nan]).landscapeFlyOpacity == 100, "replace a nonfinite opacity")
        let invalid = Settings(dict: ["landscapeFlyStyle": 20, "liquidGlass": ["bad"], "landscapeFlyOpacity": "bad"])
        check(invalid.landscapeFlyStyle == 1 && !invalid.liquidGlass && invalid.landscapeFlyOpacity == 100,
              "recover from malformed or unknown values")
        print("Appearance settings: \(checks) checks passed")
    }
}
