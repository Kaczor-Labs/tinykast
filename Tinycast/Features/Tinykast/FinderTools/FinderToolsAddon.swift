import Foundation

/// Finder's ⌘X then ⌘V moves files, and ⌘V with a copied image saves it there as a PNG file.
enum FinderToolsAddon: TinykastAddon {
    static let cutPasteSwitchID = "finderCutPaste"
    static let pasteImageSwitchID = "finderPasteImage"
    static let section = TinykastSection.finder
    nonisolated static let searchKeywords = ["finder", "cut", "move files", "paste image"]

    static let switches = [
        TinykastSwitch(
            id: cutPasteSwitchID,
            title: String(localized: "Cut and paste in Finder", table: "Tinykast"),
            subtitle: String(localized: "⌘X then ⌘V moves files instead of copying them.", table: "Tinykast"),
            needsAccessibility: true),
        TinykastSwitch(
            id: pasteImageSwitchID,
            title: String(localized: "Paste images as files in Finder", table: "Tinykast"),
            subtitle: String(
                localized: "⌘V in a Finder window saves a copied image there as a PNG file.", table: "Tinykast"),
            needsAccessibility: true),
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        FinderToolsModule(context: context, system: .live, images: .live)
    }
}
