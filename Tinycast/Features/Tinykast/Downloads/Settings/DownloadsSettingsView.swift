import SwiftUI

/// Where finished files go; shown under the Downloads switch.
struct DownloadsFolderSettingsView: View {
    let context: TinykastContext
    @State private var folder: String?

    init(context: TinykastContext) {
        self.context = context
        _folder = State(initialValue: context.values.string(DownloadsFolders.downloadsKey))
    }

    var body: some View {
        LabeledContent {
            HStack {
                if folder != nil {
                    Button {
                        set(nil)
                    } label: {
                        Text("Reset", tableName: "Tinykast")
                    }
                }
                Button {
                    let start = folder.map { URL(filePath: $0, directoryHint: .isDirectory) }
                        ?? FileManager.default.homeDirectoryForCurrentUser
                    let message = String(localized: "Choose where downloads are saved.", table: "Tinykast")
                    if let chosen = FolderPicker.choose(message: message, startingAt: start) {
                        set(chosen.path(percentEncoded: false))
                    }
                } label: {
                    Text("Choose…", tableName: "Tinykast")
                }
            }
        } label: {
            Text("Download folder", tableName: "Tinykast")
            if let folder {
                Text(folder)
            } else {
                Text("Your Downloads folder. Distill saves into a Distill folder inside it.", tableName: "Tinykast")
            }
        }
    }

    private func set(_ path: String?) {
        folder = path
        context.values.set(path, for: DownloadsFolders.downloadsKey)
    }
}

/// Distill's Markdown folder and the option that turns files dropped there into notes.
struct DistillSettingsView: View {
    let context: TinykastContext
    @State private var folder: String?
    @State private var convertDrops: Bool

    init(context: TinykastContext) {
        self.context = context
        _folder = State(initialValue: context.values.string(DistillNotes.folderKey))
        _convertDrops = State(initialValue: context.values.bool(DistillNotes.convertKey))
    }

    var body: some View {
        LabeledContent {
            HStack {
                if folder != nil {
                    Button {
                        setFolder(nil)
                    } label: {
                        Text("Clear", tableName: "Tinykast")
                    }
                }
                Button {
                    let start = folder.map { URL(filePath: $0, directoryHint: .isDirectory) }
                        ?? FileManager.default.homeDirectoryForCurrentUser
                    let message = String(localized: "Choose the folder for Distill's Markdown notes.", table: "Tinykast")
                    if let chosen = FolderPicker.choose(message: message, startingAt: start) {
                        setFolder(chosen.path(percentEncoded: false))
                    }
                } label: {
                    Text("Choose…", tableName: "Tinykast")
                }
            }
        } label: {
            Text("Markdown folder", tableName: "Tinykast")
            if let folder {
                Text(folder)
            } else {
                Text("Choose a folder to also save everything Distill makes there as a Markdown note.",
                     tableName: "Tinykast")
            }
        }
        if folder != nil {
            Toggle(isOn: Binding(get: { convertDrops }, set: setConvert)) {
                Text("Turn files in the Markdown folder into notes", tableName: "Tinykast")
                // swiftlint:disable:next line_length
                Text("A PDF, web page, audio or video file you add to the Markdown folder is saved as a Markdown note, and the original moves to the Trash. Files already there stay as they are.", tableName: "Tinykast")
            }
        }
    }

    private func setFolder(_ path: String?) {
        folder = path
        context.values.set(path, for: DistillNotes.folderKey)
        if path == nil { setConvert(false) }
    }

    private func setConvert(_ isOn: Bool) {
        convertDrops = isOn
        context.values.set(isOn, for: DistillNotes.convertKey)
    }
}
