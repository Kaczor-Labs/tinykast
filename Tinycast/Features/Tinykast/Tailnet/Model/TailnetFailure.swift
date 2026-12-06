import Foundation

/// Every reason a send does not happen or does not finish, each with the one line the user reads.
enum TailnetFailure: Error, Equatable, Sendable {
    case toolMissing
    case notRunning
    case noAnswer
    case noDevices
    case nothingToSend
    case foldersUnsupported
    case busy
    case deviceUnavailable(String)
    case stalled(String)
    case sendFailed(String)

    var text: String {
        switch self {
        case .toolMissing: DownloadTool.tailscale.missingDetail
        case .notRunning: String(localized: "Tailscale is not running.", table: "Tinykast")
        case .noAnswer: String(localized: "Tailscale did not answer.", table: "Tinykast")
        case .noDevices: String(localized: "None of your devices can receive files right now.", table: "Tinykast")
        case .nothingToSend: String(localized: "No files to send.", table: "Tinykast")
        case .foldersUnsupported: String(localized: "Folders cannot be sent yet. Select files.", table: "Tinykast")
        case .busy: String(localized: "A transfer is already running.", table: "Tinykast")
        case .deviceUnavailable(let device): String(localized: "\(device) can no longer receive files.", table: "Tinykast")
        case .stalled(let device): String(localized: "\(device) stopped responding.", table: "Tinykast")
        case .sendFailed(let device): String(localized: "Could not send to \(device).", table: "Tinykast")
        }
    }

    /// Why a child could not run: with no tool at its path, nothing was even tried.
    static func childFailed(_ error: any Error, device: String) -> TailnetFailure {
        (error as? POSIXError)?.code == .ENOENT ? .toolMissing : .sendFailed(device)
    }

    /// Why an empty plan is empty: only folders were selected, or nothing sendable at all.
    static func emptyPlan(_ plan: TailnetSendPlan) -> TailnetFailure {
        !plan.skipped.isEmpty && plan.skipped.allSatisfy { $0 == .folder } ? .foldersUnsupported : .nothingToSend
    }
}

extension DownloadTool {
    static let tailscale = DownloadTool(name: "tailscale", installCommand: "brew install tailscale")
}
