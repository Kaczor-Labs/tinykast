import Foundation

/// `recent.json`, version 1: the files the editor opened, newest first, shared with the launcher.
struct EditorRecentList: Sendable, Equatable, Codable {
    struct Item: Sendable, Equatable, Codable {
        var path: String
        var kind: EditorDocumentKind
        var openedAt: Date
    }

    static let currentVersion = 1
    static let cap = 50

    var version = EditorRecentList.currentVersion
    var items: [Item] = []

    /// One entry per resolved path; a file that is missing stays until an open finds it gone.
    mutating func record(path: String, kind: EditorDocumentKind, openedAt: Date) {
        items.removeAll { $0.path == path }
        items.insert(Item(path: path, kind: kind, openedAt: openedAt), at: 0)
        if items.count > Self.cap { items.removeLast(items.count - Self.cap) }
    }

    mutating func remove(path: String) {
        items.removeAll { $0.path == path }
    }

    /// A file from a newer schema, or one that is not this schema at all, reads as empty.
    static func decode(_ data: Data) -> EditorRecentList {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode(EditorRecentList.self, from: data),
            list.version == currentVersion
        else { return EditorRecentList() }
        return list
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}
