import Foundation

/// What a settled change on disk does to a window, given whether its buffer has unsaved edits.
enum EditorConflictPolicy {
    enum DiskEvent: Sendable, Equatable {
        /// The bytes hash to the baseline, which is also how the editor's own saves look.
        case unchanged
        case changed
        case gone
        case moved(to: String, sameVolume: Bool)
    }

    enum Banner: Sendable, Equatable {
        case changed
        case deleted
    }

    enum Action: Sendable, Equatable {
        case ignore
        case reload
        case banner(Banner)
        case follow(String)
    }

    /// The user's Trash or an external volume's: a file moved into either was deleted, not renamed.
    static func isInTrash(_ path: String) -> Bool {
        path.contains("/.Trash/") || path.contains("/.Trashes/")
    }

    static func action(isDirty: Bool, event: DiskEvent) -> Action {
        switch event {
        case .unchanged: .ignore
        case .changed: isDirty ? .banner(.changed) : .reload
        case .gone: .banner(.deleted)
        case .moved(let path, let sameVolume): sameVolume ? .follow(path) : .banner(.deleted)
        }
    }

    /// Nothing is written over a file that changed or vanished until the user picks a side.
    static func pausesAutosave(_ banner: Banner?) -> Bool { banner != nil }
}
