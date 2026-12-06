import Foundation

/// The unsaved text of one window, kept so a quit, a logout or a crash never loses it.
struct EditorDraft: Sendable, Equatable, Codable {
    var path: String
    var kind: EditorDocumentKind
    /// The disk state the text was edited from; nil when the file never existed.
    var baselineDigest: String?
    var text: String
    var savedAt: Date
}

/// Recovery drafts under Application Support, which the system does not purge as it does caches.
struct EditorRecoveryStore: Sendable {
    let directory: URL

    /// Readable by the user alone, and whole or absent: written beside itself, then renamed.
    @discardableResult
    nonisolated func write(_ draft: EditorDraft) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(draft) else { return false }
        let manager = FileManager.default
        try? manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = url(forPath: draft.path)
        let temporary = directory.appending(path: ".\(target.lastPathComponent).\(UUID().uuidString)")
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { return false }
        guard rename(temporary.path, target.path) == 0 else {
            try? manager.removeItem(at: temporary)
            return false
        }
        return true
    }

    nonisolated func delete(path: String) {
        try? FileManager.default.removeItem(at: url(forPath: path))
    }

    /// Oldest first, so restored windows stack in the order they were left.
    nonisolated func drafts() -> [EditorDraft] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? decoder.decode(EditorDraft.self, from: Data(contentsOf: $0)) }
            .sorted { $0.savedAt < $1.savedAt }
    }

    private nonisolated func url(forPath path: String) -> URL {
        directory.appending(path: EditorBaseline.digest(of: Data(path.utf8)).prefix(32) + ".json")
    }
}
