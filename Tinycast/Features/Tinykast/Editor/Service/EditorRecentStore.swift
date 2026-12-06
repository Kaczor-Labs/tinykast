import Foundation

/// Reads and writes `recent.json`, the one file opening a document is allowed to change.
struct EditorRecentStore: Sendable {
    let url: URL

    nonisolated func load() -> EditorRecentList {
        (try? Data(contentsOf: url)).map(EditorRecentList.decode) ?? EditorRecentList()
    }

    nonisolated func update(_ change: (inout EditorRecentList) -> Void) {
        var list = load()
        let before = list
        change(&list)
        guard list != before, let data = try? list.encoded() else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
