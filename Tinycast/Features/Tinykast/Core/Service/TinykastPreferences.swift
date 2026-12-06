import Foundation
import Observation

/// What an add-on stores beyond its switches, in the add-ons' own domain; the host mirrors it to Settings.
@MainActor
@Observable
final class TinykastPreferences {
    @ObservationIgnored private let defaults: UserDefaults
    /// Bumped by every write and by the other process's, so a reader re-reads.
    private(set) var revision = 0

    init(defaults: UserDefaults) { self.defaults = defaults }

    func value(_ key: String) -> Any? {
        _ = revision
        return defaults.object(forKey: key)
    }

    func set(_ value: Any?, for key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
        revision += 1
    }

    func reload() { revision += 1 }
}
