import Foundation

/// F3 shows the desktop; a second press brings the windows back.
enum ShowDesktopAddon: TinykastAddon {
    static let switchID = "showDesktop"
    static let section = TinykastSection.keyboard
    nonisolated static let searchKeywords = ["show desktop", "f3"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Show Desktop with F3", table: "Tinykast"),
            subtitle: String(localized: "Press again to restore windows.", table: "Tinykast"),
            needsAccessibility: true)
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        ShowDesktopModule(context: context, system: .live)
    }
}
