import Foundation

/// What one Apple event's status means to a command that reads Finder.
nonisolated enum TinykastFinderStatus {
    enum Failure: Error, Equatable, Sendable {
        /// macOS refused the event: Automation denied (-1743) or not yet answered (-1744).
        case refused
        case timedOut
        case unavailable
    }

    static let nothingThere = [-1728, -1719, -1708]
    static let refused = [-1743, -1744]
    static let timedOut = -1712
    static let coercionFailed = -1700

    /// True for an answer, false for nothing there; a refusal, a timeout and the rest stop the command.
    static func check(_ status: Int) throws -> Bool {
        if status == 0 { return true }
        if nothingThere.contains(status) { return false }
        if refused.contains(status) { throw Failure.refused }
        throw status == timedOut ? Failure.timedOut : Failure.unavailable
    }
}
