import Foundation

/// What the receiver is doing, mirrored from the app to Settings; no field of it fits a file name.
struct TailnetReceiveStatus: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case waiting, inert, notRunning, unavailable, paused
    }

    enum Reason: String, Codable, Sendable {
        case permission, noSpace, failing, folder
    }

    var state: State
    var reason: Reason?
    /// The CLI waits because the daemon does not know the inbox endpoint.
    var compatibility = false
    var unconfirmed = 0
    var otherReader = false
    /// The receive folder's volume kept no quarantine mark on a file.
    var unmarked = false

    /// No process and no timer; only a new probe leaves this state.
    var isStopped: Bool { state != .waiting }

    var stored: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    var text: String {
        switch (state, reason) {
        case (.waiting, _) where compatibility:
            String(localized: "Waiting for files (compatibility mode)", table: "Tinykast")
        case (.waiting, _): String(localized: "Waiting for files", table: "Tinykast")
        case (.inert, _):
            String(localized: "Tailscale's app already saves received files to Downloads.", table: "Tinykast")
        case (.notRunning, _): TailnetFailure.notRunning.text
        case (.unavailable, _): TailnetFailure.toolMissing.text
        case (.paused, .permission):
            String(
                // swiftlint:disable:next line_length
                localized: "Paused: this account may not collect files. Run “sudo tailscale set --operator=$USER” in Terminal, or use an administrator account.",
                table: "Tinykast")
        case (.paused, .noSpace): String(localized: "Paused: not enough free disk space.", table: "Tinykast")
        case (.paused, .folder): String(localized: "Paused: the receive folder cannot be used.", table: "Tinykast")
        case (.paused, _): String(localized: "Paused: Tailscale keeps failing.", table: "Tinykast")
        }
    }
}

extension TailnetReceiveStatus {
    init?(stored: String) {
        guard let status = try? JSONDecoder().decode(Self.self, from: Data(stored.utf8)) else { return nil }
        self = status
    }
}
