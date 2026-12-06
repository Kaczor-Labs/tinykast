import Foundation
import Observation

/// The on/off state of every declared switch, in a preferences domain of the add-ons' own.
@MainActor
@Observable
final class TinykastSwitchStore {
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let switches: [String: TinykastSwitch]
    /// Runs on the same turn as a change, so modules and the launcher never lag a toggle.
    @ObservationIgnored var onChange: (() -> Void)?
    private(set) var stored: [String: Bool] = [:]

    nonisolated static func suiteName(bundleID: String) -> String { bundleID + ".tinykast" }

    init(defaults: UserDefaults, switches: [TinykastSwitch]) {
        self.defaults = defaults
        self.switches = Dictionary(switches.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        stored = readStored()
    }

    func reload() {
        let updated = readStored()
        guard updated != stored else { return }
        stored = updated
        onChange?()
    }

    func isOn(_ id: String) -> Bool {
        guard let declared = switches[id] else { return false }
        return stored[id] ?? declared.defaultEnabled
    }

    /// On, with every dependency enabled too.
    func isEnabled(_ id: String) -> Bool { isEnabled(id, visiting: []) }

    func set(_ id: String, on: Bool) {
        guard switches[id] != nil, isOn(id) != on else { return }
        defaults.set(on, forKey: id)
        stored[id] = on
        onChange?()
    }

    private func readStored() -> [String: Bool] {
        switches.keys.reduce(into: [:]) { values, id in
            if let value = defaults.object(forKey: id) as? Bool { values[id] = value }
        }
    }

    private func isEnabled(_ id: String, visiting: Set<String>) -> Bool {
        guard !visiting.contains(id), let declared = switches[id], isOn(id) else { return false }
        let path = visiting.union([id])
        return declared.dependencies.allSatisfy { isEnabled($0, visiting: path) }
    }
}
