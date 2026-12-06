import Foundation

/// Search over the in-memory index: every query word must hit the name, the username or a host.
struct BitwardenMatcher: Sendable {
    private struct Entry: Sendable {
        let item: BitwardenItemSummary
        let name: String
        let username: String
        let hosts: [String]
    }

    private let entries: [Entry]

    var count: Int { entries.count }

    init(items: [BitwardenItemSummary]) {
        entries = items.map {
            Entry(item: $0, name: Self.fold($0.name), username: Self.fold($0.username ?? ""), hosts: $0.uriHosts)
        }
    }

    func item(_ id: String) -> BitwardenItemSummary? { entries.first { $0.item.id == id }?.item }

    /// Best first: name prefix, host prefix, any other hit; favorites, then name, break ties.
    func search(_ query: String, limit: Int = 200) -> [BitwardenItemSummary] {
        let words = Self.fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        var scored: [(score: Int, entry: Entry)] = []
        for entry in entries {
            var total = 0
            for word in words {
                let score = Self.score(word, entry)
                guard score > 0 else {
                    total = 0
                    break
                }
                total += score
            }
            if words.isEmpty || total > 0 { scored.append((total, entry)) }
        }
        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            if $0.entry.item.favorite != $1.entry.item.favorite { return $0.entry.item.favorite }
            if $0.entry.name != $1.entry.name { return $0.entry.name < $1.entry.name }
            return $0.entry.item.id < $1.entry.item.id
        }
        return scored.prefix(max(0, limit)).map(\.entry.item)
    }

    private static func score(_ word: String, _ entry: Entry) -> Int {
        if entry.name.hasPrefix(word) { return 8 }
        if entry.hosts.contains(where: { $0.hasPrefix(word) }) { return 6 }
        if entry.name.contains(word) { return 4 }
        if entry.username.hasPrefix(word) { return 3 }
        if entry.hosts.contains(where: { $0.contains(word) }) || entry.username.contains(word) { return 2 }
        return 0
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }
}
