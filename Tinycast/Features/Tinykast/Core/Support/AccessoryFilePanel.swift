import AppKit
import UniformTypeIdentifiers

/// The Open panel for an app with no Dock icon: it comes forward first, or it opens behind the front app.
@MainActor
enum AccessoryFilePanel {
    /// The picked items; empty when cancelled, or when another modal window is up.
    static func choose(
        files: Bool = true, folders: Bool = false, multiple: Bool = false, types: [UTType] = [],
        prompt: String? = nil, directory: URL? = nil
    ) -> [URL] {
        guard NSApp.modalWindow == nil else { return [] }
        let panel = NSOpenPanel()
        panel.canChooseFiles = files
        panel.canChooseDirectories = folders
        panel.allowsMultipleSelection = multiple
        if !types.isEmpty { panel.allowedContentTypes = types }
        if let prompt { panel.prompt = prompt }
        panel.directoryURL = directory
        NSApp.activate()
        return panel.runModal() == .OK ? panel.urls : []
    }
}
