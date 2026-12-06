import Foundation

/// The folder notes live in: `~/Notes` unless the user picked another.
struct EditorNotesFolder: Sendable, Equatable {
    static let valueKey = "editor.notesFolder"

    let path: String

    init(configured: String?, home: String) {
        let chosen = configured.flatMap { $0.isEmpty ? nil : $0 }
        path = chosen ?? (home as NSString).appendingPathComponent("Notes")
    }

    /// What a file inside reports as its parent once links are resolved.
    var resolvedPath: String { EditorFileIO.resolve(path) ?? path }

    /// The name the next note gets, shown in its window before any file exists.
    func nextName() -> String { EditorNoteNaming.name(EditorNoteNaming.lowestFree(among: names())) }

    /// Makes the folder and an empty note; `O_EXCL` skips a name something else took meanwhile.
    func createNote() -> String? {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        var number = EditorNoteNaming.lowestFree(among: names())
        while true {
            let file = (resolvedPath as NSString).appendingPathComponent(EditorNoteNaming.name(number))
            let descriptor = open(file, O_WRONLY | O_CREAT | O_EXCL, 0o644)
            if descriptor >= 0 {
                close(descriptor)
                return file
            }
            guard errno == EEXIST else { return nil }
            number += 1
        }
    }

    /// The notes directly inside, newest first.
    func notes() -> [String] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files =
            (try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: resolvedPath), includingPropertiesForKeys: keys,
                options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension.lowercased() == EditorNoteNaming.pathExtension }
            .map { ($0.path, (try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    private func names() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    }
}
