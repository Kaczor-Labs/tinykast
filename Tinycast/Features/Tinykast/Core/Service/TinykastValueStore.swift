import Foundation
import Observation

/// What an add-on keeps beside its switches, in the same domain, so both processes read one copy.
@MainActor
@Observable
final class TinykastValueStore {
    @ObservationIgnored let defaults: UserDefaults
    /// Bumped by a write here; a peer's write arrives through `reload`.
    private(set) var revision = 0
    @ObservationIgnored private var listeners: [UUID: @MainActor () -> Void] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func string(_ key: String) -> String? { defaults.string(forKey: key) }

    func set(_ value: String?, for key: String) {
        guard value != string(key) else { return }
        defaults.set(value, forKey: key)
        revision += 1
        notify()
    }

    func bool(_ key: String) -> Bool { defaults.bool(forKey: key) }

    func set(_ value: Bool, for key: String) {
        guard value != bool(key) else { return }
        defaults.set(value, forKey: key)
        revision += 1
        notify()
    }

    func reload() { notify() }

    /// Runs after any change, this process's or the peer's, until the token is removed.
    func observe(_ listener: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        listeners[token] = listener
        return token
    }

    func removeObserver(_ token: UUID) { listeners[token] = nil }

    private func notify() {
        for listener in listeners.values { listener() }
    }
}
