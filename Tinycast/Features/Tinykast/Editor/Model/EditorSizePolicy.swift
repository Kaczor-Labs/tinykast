import Foundation

/// The size caps, measured on bytes on disk, and what each tier is allowed to do.
enum EditorSizePolicy {
    enum Tier: Sendable, Equatable {
        /// Both views, in one TextKit 2 view.
        case full
        /// Plain only, in a TextKit 1 view.
        case plainOnly
        case refused
    }

    static let renderedLimit = 2 * 1024 * 1024
    static let openLimit = 20 * 1024 * 1024
    static let binarySniffLength = 8 * 1024
    private static let slowRecountSize = 512 * 1024

    static func tier(bytes: Int) -> Tier {
        if bytes > openLimit { return .refused }
        return bytes > renderedLimit ? .plainOnly : .full
    }

    /// How long typing has to stop before the words and characters are counted again.
    static func recountDelayMs(bytes: Int) -> Int { bytes > slowRecountSize ? 2000 : 250 }
}
