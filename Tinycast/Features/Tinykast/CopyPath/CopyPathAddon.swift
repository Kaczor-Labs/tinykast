import Foundation

/// Copies the Finder selection, or the front folder, as paths, shell-quoted paths or file links.
enum CopyPathAddon: TinykastAddon {
    static let switchID = "copyPath"
    static let section = TinykastSection.finder
    nonisolated static let searchKeywords = ["copy path"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Copy Path", table: "Tinykast"),
            subtitle: String(
                localized: "Copy the Finder selection as paths, quoted paths or file links.", table: "Tinykast"))
    ]

    static let commands = [
        command("copy-path", String(localized: "Copy Path", table: "Tinykast"), "doc.on.clipboard", .posix),
        command("copy-quoted-path", String(localized: "Copy Quoted Path", table: "Tinykast"), "quote.opening", .quoted),
        command("copy-file-link", String(localized: "Copy File Link", table: "Tinykast"), "link", .link),
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        CopyPathModule(context: context, system: .live)
    }

    private static func command(
        _ slug: String, _ name: String, _ symbol: String, _ format: CopyPathFormat
    ) -> TinykastCommand {
        TinykastCommand(
            slug: slug, name: name, symbol: symbol, switchID: switchID,
            keywords: ["finder", "file", "folder", "path", "terminal"]
        ) { $0.module(CopyPathModule.self)?.run(format) }
    }
}
