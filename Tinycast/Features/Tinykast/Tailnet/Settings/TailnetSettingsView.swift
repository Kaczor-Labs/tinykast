import SwiftUI

/// The default device and Tailscale's state, asked once as the rows appear: Settings runs no module.
struct TailnetSettingsView: View {
    let system: TailnetSystem
    let values: TinykastValueStore
    @State private var readiness: TailnetReadiness?
    @State private var devices: [TailnetPeer] = []

    var body: some View {
        let saved = values.revision >= 0 ? values.string(TailnetAddon.defaultDeviceKey) ?? "" : ""
        Picker(selection: Binding(get: { saved }, set: save)) {
            ForEach(TailnetDefaultDevice.options(saved: saved, devices: devices, checking: readiness == nil)) { option in
                Text(option.title).tag(option.id)
            }
        } label: {
            Text("Default device", tableName: "Tinykast")
            Text("Files go straight to this device while it can receive them.", tableName: "Tinykast")
        }
        LabeledContent {
            if readiness == nil { ProgressView().controlSize(.small) }
        } label: {
            Text("Tailscale", tableName: "Tinykast")
            Text(readiness?.text ?? String(localized: "Checking…", table: "Tinykast"))
        }
        // Tied to the row's life, so leaving the pane ends the one status call it made.
        .task {
            let answer = await system.peers()
            devices = (try? answer.get().list.peers) ?? []
            readiness = TailnetReadiness(answer)
        }
    }

    private func save(_ id: String) {
        values.set(id.isEmpty ? nil : id, for: TailnetAddon.defaultDeviceKey)
    }
}

/// The Default device menu: asking, each device that can receive now, and a saved one that cannot.
enum TailnetDefaultDevice {
    struct Option: Identifiable, Equatable, Sendable {
        /// A device's stable id; empty for asking every time.
        let id: String
        let title: String
    }

    static func options(saved: String, devices: [TailnetPeer], checking: Bool) -> [Option] {
        var options = [Option(id: "", title: String(localized: "Ask every time", table: "Tinykast"))]
        options += devices.map { Option(id: $0.id, title: $0.name) }
        guard !saved.isEmpty, !devices.contains(where: { $0.id == saved }) else { return options }
        let title = checking
            ? String(localized: "Checking…", table: "Tinykast")
            : String(localized: "Saved device, not available now", table: "Tinykast")
        return options + [Option(id: saved, title: title)]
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
