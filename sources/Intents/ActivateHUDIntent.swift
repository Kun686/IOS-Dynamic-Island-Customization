//
//  ActivateHUDIntent.swift
//  TrollSpeed
//
//  Created by Lessica on 2024/1/27.
//

#if canImport(AppIntents)
import AppIntents

@available(iOS 16, *)
struct ActivateHUDIntent: AppIntent {
    static let title: LocalizedStringResource = "Start 灵动岛"

    static let description = IntentDescription(
        "Show the 灵动岛 overlay.",
        categoryName: "Utility",
        searchKeywords: [
            "activate",
            "open",
            "hud",
        ]
    )

    func perform() async throws -> some IntentResult {
        if !IsHUDEnabled() && !IKUpdateAccess.cachedRequirement {
            SetHUDEnabled(true)
            return .result(value: true)
        }
        return .result(value: false)
    }
}
#endif
