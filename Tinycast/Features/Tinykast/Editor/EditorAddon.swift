import SwiftUI

/// A window editor for Markdown and plain text files, and for the notes kept in one folder.
enum EditorAddon: TinykastAddon {
    static let switchID = "editor"
    static let notesSwitchID = "editor.notes"
    static let section = TinykastSection.editor
    nonisolated static let searchKeywords = ["editor", "text file", "notes folder"]

    static let switches = [
        TinykastSwitch(
            id: switchID,
            title: String(localized: "Markdown and text editor", table: "Tinykast"),
            subtitle: String(
                localized: "Opens .md and .txt files in their own windows and saves them in place.",
                table: "Tinykast")),
        TinykastSwitch(
            id: notesSwitchID,
            title: String(localized: "Notes folder", table: "Tinykast"),
            subtitle: String(
                localized: "Adds New Note, and saves the notes in one folder as you type.", table: "Tinykast"),
            dependencies: [switchID])
    ]

    static let commands = [
        command(
            "editor-new-note", String(localized: "New Note", table: "Tinykast"), "square.and.pencil", notesSwitchID
        ) { $0.newNote() },
        command("editor-open-file", String(localized: "Open File…", table: "Tinykast"), "doc", switchID) {
            $0.openFile()
        },
        command(
            "editor-open-notes-folder", String(localized: "Open Notes Folder", table: "Tinykast"), "folder",
            notesSwitchID
        ) { $0.revealNotesFolder() },
        command("editor-recent-files", String(localized: "Recent Files", table: "Tinykast"), "clock", switchID) {
            $0.showSwitcher(recentOnly: true)
        }
    ]

    static let settings = [
        TinykastSettingsRow(switchID: switchID) { _ in AnyView(EditorDefaultAppRow()) },
        TinykastSettingsRow(switchID: notesSwitchID) { AnyView(EditorSettingsView(context: $0)) }
    ]

    /// Every file the app is asked to open that no earlier add-on claimed.
    static func claim(_ url: URL) -> String? { url.isFileURL ? switchID : nil }

    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? {
        EditorModule(context: context)
    }

    private static func command(
        _ slug: String, _ name: String, _ symbol: String, _ switchID: String,
        run: @escaping @MainActor @Sendable (EditorModule) -> Void
    ) -> TinykastCommand {
        TinykastCommand(
            slug: slug, name: name, symbol: symbol, switchID: switchID, keywords: ["markdown", "text", "notes", "md"]
        ) { context in
            guard let module = context.module(EditorModule.self) else { return }
            run(module)
        }
    }
}
