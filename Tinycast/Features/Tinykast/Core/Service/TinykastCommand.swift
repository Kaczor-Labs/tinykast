import Foundation

/// A launcher command; its entry id also keys its shortcut and its link, `command/tk-<slug>`.
struct TinykastCommand: Identifiable, Sendable {
    static let idPrefix = "command:tk-"

    let slug: String
    let name: String
    let symbol: String
    let switchID: String
    var keywords: [String] = []
    let run: @MainActor @Sendable (TinykastContext) -> Void

    var id: String { Self.idPrefix + slug }

    static func owns(entryID: String) -> Bool { entryID.hasPrefix(idPrefix) }
}
