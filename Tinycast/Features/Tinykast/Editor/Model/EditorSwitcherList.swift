import Foundation

/// What the quick switcher lists: open windows, then notes, then recent files, each path once.
struct EditorSwitcherItem: Sendable, Equatable, Identifiable {
    enum Source: Sendable, Equatable { case window, note, recent }

    let path: String
    let source: Source

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

enum EditorSwitcherList {
    static func items(open: [String], notes: [String], recent: [String]) -> [EditorSwitcherItem] {
        var seen = Set<String>()
        let groups: [([String], EditorSwitcherItem.Source)] = [(open, .window), (notes, .note), (recent, .recent)]
        return groups.flatMap { paths, source in
            paths.filter { seen.insert($0).inserted }.map { EditorSwitcherItem(path: $0, source: source) }
        }
    }

    /// Keeps items whose name holds the query's letters in order; a name that starts with it leads.
    static func filter(_ items: [EditorSwitcherItem], query: String) -> [EditorSwitcherItem] {
        let needle = query.lowercased().filter { !$0.isWhitespace }
        guard !needle.isEmpty else { return items }
        let matches = items.filter { isSubsequence(needle, of: $0.name.lowercased()) }
        return matches.filter { $0.name.lowercased().hasPrefix(needle) }
            + matches.filter { !$0.name.lowercased().hasPrefix(needle) }
    }

    private static func isSubsequence(_ needle: String, of haystack: String) -> Bool {
        var remaining = needle[...]
        for character in haystack where character == remaining.first { remaining = remaining.dropFirst() }
        return remaining.isEmpty
    }
}
