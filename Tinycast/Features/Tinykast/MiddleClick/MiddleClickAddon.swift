import Foundation

/// Three-finger taps and presses on a trackpad become middle clicks.
enum MiddleClickAddon: TinykastAddon {
    static let switchID = "middleClick"
    static let title = String(localized: "Trackpad", table: "Tinykast")

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Trackpad middle click", table: "Tinykast"),
            subtitle: String(
                localized: "Three-finger taps and presses middle-click; paused during Three Finger Drag.",
                table: "Tinykast"),
            needsAccessibility: true)
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        MiddleClickModule(context: context)
    }
}
