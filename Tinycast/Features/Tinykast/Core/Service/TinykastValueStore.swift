import Foundation
import Observation

/// What an add-on keeps beside its switches, in the same domain, so both processes read one copy.
@MainActor
@Observable
final class TinykastValueStore {
    /// Several writes that land as one change: one revision, one round of listeners.
    struct Batch {
        fileprivate let defaults: UserDefaults
        fileprivate(set) var changed = false

        mutating func set(_ value: String?, for key: String) {
            guard value != defaults.string(forKey: key) else { return }
            defaults.set(value, forKey: key)
            changed = true
        }

        mutating func set(_ value: Bool, for key: String) {
            guard value != defaults.bool(forKey: key) else { return }
            defaults.set(value, forKey: key)
            changed = true
        }

        mutating func set(_ value: Data?, for key: String) {
            guard value != defaults.data(forKey: key) else { return }
            defaults.set(value, forKey: key)
            changed = true
        }

        mutating func set(_ value: [String: String]?, for key: String) {
            guard value != defaults.dictionary(forKey: key) as? [String: String] else { return }
            defaults.set(value, forKey: key)
            changed = true
        }
    }

    /// Writes from a queue of the caller's own; the store's listeners hear of them on the main actor.
    struct Writer: @unchecked Sendable {
        fileprivate let defaults: UserDefaults
        fileprivate let changed: @Sendable () -> Void

        func update(_ body: (inout Batch) -> Void) {
            var batch = Batch(defaults: defaults)
            body(&batch)
            if batch.changed { changed() }
        }
    }

    private struct Signal {
        let name: String
        var seen: String?
        let handler: @MainActor () -> Void
    }

    @ObservationIgnored nonisolated(unsafe) private let defaults: UserDefaults
    /// Bumped by every change, this process's or the peer's; each read below tracks it.
    private(set) var revision = 0
    @ObservationIgnored private var listeners: [UUID: @MainActor () -> Void] = [:]
    @ObservationIgnored private var signals: [UUID: Signal] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func string(_ key: String) -> String? {
        _ = revision
        return defaults.string(forKey: key)
    }

    func bool(_ key: String) -> Bool {
        _ = revision
        return defaults.bool(forKey: key)
    }

    func data(_ key: String) -> Data? {
        _ = revision
        return defaults.data(forKey: key)
    }

    func strings(_ key: String) -> [String: String]? {
        _ = revision
        return defaults.dictionary(forKey: key) as? [String: String]
    }

    func set(_ value: String?, for key: String) { update { $0.set(value, for: key) } }

    func set(_ value: Bool, for key: String) { update { $0.set(value, for: key) } }

    func update(_ body: (inout Batch) -> Void) {
        var batch = Batch(defaults: defaults)
        body(&batch)
        guard batch.changed else { return }
        changed()
    }

    /// The domain itself, for an upstream API that keeps its own crash journal in a `UserDefaults`.
    nonisolated var journal: UserDefaults { defaults }

    nonisolated func writer() -> Writer {
        Writer(defaults: defaults) { [weak self] in
            Task { @MainActor [weak self] in self?.changed() }
        }
    }

    /// The peer wrote; what it wrote is already in `defaults`.
    func reload() { changed() }

    /// Runs after any change, this process's or the peer's, until the token is removed.
    func observe(_ listener: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        listeners[token] = listener
        return token
    }

    /// Nudges every `onSignal(name)` handler, in this process and the peer's, once.
    func signal(_ name: String) { set(UUID().uuidString, for: name) }

    /// Runs once per `signal(name)` sent after this call, by either process, until the token is removed.
    func onSignal(_ name: String, _ handler: @escaping @MainActor () -> Void) -> UUID {
        let token = UUID()
        signals[token] = Signal(name: name, seen: defaults.string(forKey: name), handler: handler)
        return token
    }

    func removeObserver(_ token: UUID) {
        listeners[token] = nil
        signals[token] = nil
    }

    private func changed() {
        revision += 1
        for listener in listeners.values { listener() }
        for (token, signal) in signals {
            let now = defaults.string(forKey: signal.name)
            guard now != signal.seen, signals[token] != nil else { continue }
            signals[token]?.seen = now
            signal.handler()
        }
    }
}
