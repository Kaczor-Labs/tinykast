import Foundation

/// Doubles from `base` on each try, never past `cap`, until `reset`.
nonisolated struct ExponentialBackoff: Sendable, Equatable {
    let base: Duration
    let cap: Duration
    private(set) var attempts = 0

    init(base: Duration, cap: Duration) {
        self.base = base
        self.cap = cap
    }

    mutating func next() -> Duration {
        let delay = min(base * (1 << min(attempts, 16)), cap)
        attempts += 1
        return delay
    }

    mutating func reset() { attempts = 0 }
}
