import AppKit
import UniformTypeIdentifiers

/// Whether Finder opens Markdown and text files with this app, and the request to make it so.
@MainActor
enum EditorDefaultApp {
    static var types: [UTType] { [UTType("net.daringfireball.markdown"), .plainText].compactMap { $0 } }

    static func isDefault(app: URL = Bundle.main.bundleURL) -> Bool {
        types.allSatisfy {
            NSWorkspace.shared.urlForApplication(toOpen: $0)?.standardizedFileURL == app.standardizedFileURL
        }
    }

    /// macOS may ask the user to confirm, and a refusal leaves the old default in place.
    static func claim(app: URL = Bundle.main.bundleURL) async {
        for type in types { try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type) }
    }
}
