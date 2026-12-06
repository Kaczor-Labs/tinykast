import Foundation

/// How a window shows its text; the choice lives with the window and is never stored per file.
enum EditorViewMode: String, Sendable, Equatable {
    case rendered
    case plain

    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn"]

    var toggled: EditorViewMode { self == .rendered ? .plain : .rendered }

    static func isMarkdown(pathExtension: String) -> Bool {
        markdownExtensions.contains(pathExtension.lowercased())
    }

    static func initial(pathExtension: String, tier: EditorSizePolicy.Tier) -> EditorViewMode {
        tier == .full && isMarkdown(pathExtension: pathExtension) ? .rendered : .plain
    }
}
