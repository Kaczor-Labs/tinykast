import Foundation

/// What a Finder preview shows of a file, decided from its size and name before a byte is read.
enum QuickLookPreviewPolicy {
    enum Plan: Equatable, Sendable {
        case rendered
        case plain
        /// Only the first `bytes` are read, so a large file never fills the preview's memory.
        case prefix(bytes: Int)
        case tooLarge

        /// The most a preview may read under this plan.
        var readLimit: Int {
            switch self {
            case .rendered, .plain: EditorSizePolicy.renderedLimit
            case .prefix(let bytes): bytes
            case .tooLarge: 0
            }
        }
    }

    enum Notice: Equatable, Sendable {
        case tooLarge
        case notText
        case unreadable
    }

    enum Content: Equatable, Sendable {
        case rendered(String)
        case plain(String, isPrefix: Bool)
        case notice(Notice)
    }

    /// The editor's own tiers: Markdown renders up to 2 MB, and nothing over 20 MB is opened.
    static func plan(bytes: Int, pathExtension: String) -> Plan {
        switch EditorSizePolicy.tier(bytes: bytes) {
        case .refused: .tooLarge
        case .plainOnly: .prefix(bytes: EditorSizePolicy.renderedLimit)
        case .full: EditorViewMode.isMarkdown(pathExtension: pathExtension) ? .rendered : .plain
        }
    }

    /// `data` is what the plan let the reader take; a prefix ends at its last whole line.
    static func content(of data: Data, plan: Plan) -> Content {
        var data = data.prefix(plan.readLimit)
        var isPrefix = false
        if case .prefix = plan {
            isPrefix = true
            if let newline = data.lastIndex(of: 0x0A) { data = data.prefix(through: newline) }
        }
        guard plan != .tooLarge else { return .notice(.tooLarge) }
        guard let bytes = try? EditorFileBytes.decode(Data(data)) else { return .notice(.notText) }
        return plan == .rendered ? .rendered(bytes.text) : .plain(bytes.text, isPrefix: isPrefix)
    }
}
