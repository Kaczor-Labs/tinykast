import Foundation

/// ⌘M hides the front app instead of minimizing its window.
enum HideCommandMAddon: TinykastAddon {
    static let switchID = "hideCommandM"
    static let section = TinykastSection.keyboard
    nonisolated static let searchKeywords = ["hide"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Hide with ⌘M", table: "Tinykast"),
            subtitle: String(localized: "Hide the front app instead of minimizing its window.", table: "Tinykast"),
            needsAccessibility: true)
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        HideCommandMModule(context: context, system: .live)
    }
}
