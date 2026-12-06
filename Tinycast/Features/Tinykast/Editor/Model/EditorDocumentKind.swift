import Foundation

/// What a window edits, which decides how it saves and what closing it asks.
enum EditorDocumentKind: String, Sendable, Codable, Equatable {
    case note
    case external

    static let autosaveDelayMs = 300
    static let draftDelayMs = 2000

    /// A note saves itself; an external file changes only on an explicit Save.
    var autosaves: Bool { self == .note }
    var promptsBeforeClosingDirty: Bool { self == .external }
    var showsDirtyDot: Bool { self == .external }
    /// A note something else deleted is never written back.
    var canRecreate: Bool { self == .external }

    /// A note is a Markdown file directly inside the notes folder; both paths are resolved.
    static func kind(ofPath path: String, notesFolder: String) -> EditorDocumentKind {
        let file = path as NSString
        let isInside = file.deletingLastPathComponent == notesFolder
        return isInside && file.pathExtension.lowercased() == EditorNoteNaming.pathExtension ? .note : .external
    }
}
