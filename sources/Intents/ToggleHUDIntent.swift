//
//  ToggleHUDIntent.swift
//  TrollSpeed
//
//  Created by Lessica on 2024/1/27.
//

#if canImport(AppIntents)
import AppIntents

@available(iOS 16, *)
struct ToggleHUDIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle 灵动岛"

    static let description = IntentDescription(
        "Show or hide the 灵动岛 overlay.",
        categoryName: "Utility",
        searchKeywords: [
            "toggle",
            "exit",
            "hud",
        ]
    )

    func perform() async throws -> some IntentResult {
        let starting = !IsHUDEnabled()
        if starting && IKUpdateAccess.cachedRequirement { return .result(value: false) }
        SetHUDEnabled(starting)
        return .result(value: true)
    }
}
#endif
