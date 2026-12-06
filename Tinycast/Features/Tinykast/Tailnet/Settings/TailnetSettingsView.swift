import SwiftUI

/// Whether Tailscale can send, asked once when the row appears: Settings runs no module to ask.
struct TailnetSettingsView: View {
    let system: TailnetSystem
    @State private var readiness: TailnetReadiness?

    var body: some View {
        LabeledContent {
            if readiness == nil { ProgressView().controlSize(.small) }
        } label: {
            Text("Tailscale", tableName: "Tinykast")
            Text(readiness?.text ?? String(localized: "Checking…", table: "Tinykast"))
        }
        // Tied to the row's life, so leaving the pane ends the one status call it made.
        .task { readiness = await TailnetReadiness(system.peers()) }
    }
}

/// What the Settings row says about sending: ready with a device count, or the reason it is not.
enum TailnetReadiness: Equatable, Sendable {
    case ready(devices: Int)
    case unavailable(TailnetFailure)

    init(_ answer: Result<(cli: URL, list: TailnetPeerList), TailnetFailure>) {
        switch answer {
        case .success(let found): self = .ready(devices: found.list.peers.count)
        case .failure(let failure): self = .unavailable(failure)
        }
    }

    var text: String {
        switch self {
        case .ready(let devices): String(localized: "Ready. Devices that can receive files: \(devices)", table: "Tinykast")
        case .unavailable(let failure): failure.text
        }
    }
}
