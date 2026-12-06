import AppKit
import SwiftUI

/// Where notes are kept; the folder is only ever created by the first character of a note.
struct EditorSettingsView: View {
    let context: TinykastContext

    var body: some View {
        let folder = EditorNotesFolder(
            configured: context.values.string(EditorNotesFolder.valueKey), home: NSHomeDirectory())
        LabeledContent {
            Button {
                choose(startingAt: folder.path)
            } label: {
                Text("Choose…", tableName: "Tinykast")
            }
            if context.values.string(EditorNotesFolder.valueKey) != nil {
                Button {
                    context.values.set(nil, for: EditorNotesFolder.valueKey)
                } label: {
                    Text("Reset", tableName: "Tinykast")
                }
            }
        } label: {
            Text("Notes folder", tableName: "Tinykast")
            Text((folder.path as NSString).abbreviatingWithTildeInPath)
        }
    }

    private func choose(startingAt path: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: path)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        context.values.set(url.path, for: EditorNotesFolder.valueKey)
    }
}
