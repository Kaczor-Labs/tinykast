import OSLog
import SwiftUI

/// One direction's ranked list: its order, what is connected and which device is in use.
struct AudioPriorityRows: View {
    private static let logger = Logger(subsystem: TinykastIdentity.bundleID, category: "Audio")
    let context: TinykastContext
    let direction: AudioPriorityDevice.Direction
    /// Nil until the first read, so no device shows as disconnected before anything is known.
    @State private var inventory: AudioPrioritySnapshot?
    /// Set on every stored change, the app's own included; until the first, the store is read directly.
    @State private var stored: [String]?
    @State private var observer: UUID?

    var body: some View {
        let list = stored ?? store.list(for: direction)
        let connected = Dictionary(
            (inventory?.devices(direction) ?? []).map { ($0.uid, $0.name) }, uniquingKeysWith: { first, _ in first })
        let names = store.names
        Text(
            "The highest connected device is used. A new device joins the list two seconds after it connects.",
            tableName: "Tinykast"
        )
        .font(.caption)
        .foregroundStyle(.secondary)
        .task { await watch() }
        .onAppear {
            guard observer == nil else { return }
            observer = context.values.observe { stored = store.list(for: direction) }
        }
        .onDisappear {
            if let observer { context.values.removeObserver(observer) }
            observer = nil
        }
        ForEach(list, id: \.self) { uid in
            AudioPriorityRow(
                name: connected[uid] ?? names[uid] ?? uid, isConnected: inventory == nil || connected[uid] != nil,
                isCurrent: inventory?.current[direction] == uid, canMoveUp: uid != list.first,
                canMoveDown: uid != list.last, move: { move(uid, by: $0) }, remove: { remove(uid) })
        }
    }

    private var store: AudioPriorityStore { AudioPriorityStore(values: context.values) }

    /// Listens to the audio system only while the pane shows the list; leaving it ends the listener.
    private func watch() async {
        let transport = AudioPriorityTransport.live
        do {
            for try await _ in transport.changes() {
                guard let snapshot = try? await transport.snapshot() else { continue }
                inventory = snapshot
            }
        } catch is CancellationError {
        } catch {
            Self.logger.error("Audio device changes stopped: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func move(_ uid: String, by offset: Int) {
        var list = store.list(for: direction)
        guard let index = list.firstIndex(of: uid), list.indices.contains(index + offset) else { return }
        list.swapAt(index, index + offset)
        store.save(list, for: direction)
    }

    private func remove(_ uid: String) {
        store.save(store.list(for: direction).filter { $0 != uid }, for: direction)
    }
}

private struct AudioPriorityRow: View {
    let name: String
    let isConnected: Bool
    let isCurrent: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    let remove: () -> Void

    var body: some View {
        SettingsRow(title: name, subtitle: status, labelOpacity: isConnected ? 1 : 0.45) {
            if !isConnected {
                Button(String(localized: "Remove", table: "Tinykast"), action: remove)
            }
            Button(String(localized: "Move up", table: "Tinykast"), systemImage: "chevron.up") { move(-1) }
                .disabled(!canMoveUp)
            Button(String(localized: "Move down", table: "Tinykast"), systemImage: "chevron.down") { move(1) }
                .disabled(!canMoveDown)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Move up", tableName: "Tinykast")) { if canMoveUp { move(-1) } }
        .accessibilityAction(named: Text("Move down", tableName: "Tinykast")) { if canMoveDown { move(1) } }
        .accessibilityActions {
            if !isConnected { Button(String(localized: "Remove", table: "Tinykast"), action: remove) }
        }
    }

    private var status: String? {
        if isCurrent { return String(localized: "Current", table: "Tinykast") }
        return isConnected ? nil : String(localized: "Disconnected", table: "Tinykast")
    }
}
