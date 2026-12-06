import SwiftUI

/// A window editor for Markdown and plain text files, and for the notes kept in one folder.
enum EditorAddon: TinykastAddon {
    static let switchID = "editor"
    static let title = String(localized: "Editor", table: "Tinykast")

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Markdown and text editor", table: "Tinykast"),
            subtitle: String(
                localized: "Opens .md and .txt files in their own windows, and keeps notes in a folder.",
                table: "Tinykast"))
    ]

    static let commands = [
        command("editor-new-note", String(localized: "New Note", table: "Tinykast"), "square.and.pencil") {
            $0.newNote()
        },
        command("editor-open-file", String(localized: "Open File…", table: "Tinykast"), "doc") { $0.openFile() },
        command("editor-open-notes-folder", String(localized: "Open Notes Folder", table: "Tinykast"), "folder") {
            $0.revealNotesFolder()
        },
        command("editor-recent-files", String(localized: "Recent Files", table: "Tinykast"), "clock") {
            $0.showSwitcher(recentOnly: true)
        }
    ]

    static let settings = [
        TinykastSettingsRow(switchID: switchID) { AnyView(EditorSettingsView(context: $0)) }
    ]

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        EditorModule(context: context)
    }

    private static func command(
        _ slug: String, _ name: String, _ symbol: String, run: @escaping @MainActor @Sendable (EditorModule) -> Void
    ) -> TinykastCommand {
        TinykastCommand(
            slug: slug, name: name, symbol: symbol, switchID: switchID, keywords: ["markdown", "text", "notes", "md"]
        ) { context in
            guard let module = context.module(EditorModule.self) else { return }
            run(module)
        }
    }
}
