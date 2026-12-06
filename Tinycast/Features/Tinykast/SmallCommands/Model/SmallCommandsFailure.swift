import Foundation

nonisolated enum SmallCommandsFailure: LocalizedError, Equatable, Sendable {
    case copyFailed
    case finderNeedsAutomation
    case appTimedOut
    case airDropCancelled
    case nothingSelected
    case airDropUnavailable

    var errorDescription: String? {
        switch self {
        case .copyFailed: String(localized: "Could not copy to the clipboard.", table: "Tinykast")
        case .finderNeedsAutomation: String(localized: "Allow Automation access for Finder.", table: "Tinykast")
        case .appTimedOut: String(localized: "Finder did not answer.", table: "Tinykast")
        case .airDropCancelled: String(localized: "AirDrop was cancelled.", table: "Tinykast")
        case .nothingSelected: String(localized: "Select files in Finder first.", table: "Tinykast")
        case .airDropUnavailable: String(localized: "AirDrop is unavailable.", table: "Tinykast")
        }
    }

    /// A refused or silent Finder stops the command with its own message; anything else is unavailable.
    static func finder(_ error: any Error) -> any Error {
        switch error as? TinykastFinderStatus.Failure {
        case .refused: finderNeedsAutomation
        case .timedOut: appTimedOut
        case .unavailable: airDropUnavailable
        case nil: error
        }
    }
}
