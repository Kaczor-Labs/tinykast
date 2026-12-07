import Foundation

/// Pastes the clipboard's text without formatting; the clipboard keeps its original contents.
enum PastePlainTextAddon: TinykastAddon {
    static let switchID = "pastePlainText"
    static let section = TinykastSection.clipboard
    nonisolated static let searchKeywords = ["plain text"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Paste Plain Text", table: "Tinykast"),
            subtitle: String(
                localized: "Paste the clipboard's text without formatting; the clipboard stays as it was.",
                table: "Tinykast"),
            needsAccessibility: true)
    ]

    static let pasteCommand = TinykastCommand(
        slug: "paste-plain-text", name: String(localized: "Paste Plain Text", table: "Tinykast"),
        symbol: "doc.plaintext", switchID: switchID, keywords: ["unformatted", "clipboard", "rich text"]
    ) { $0.module(PastePlainTextModule.self)?.paste() }

    static let commands = [pasteCommand]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        PastePlainTextModule(context: context, system: .live)
    }
}
