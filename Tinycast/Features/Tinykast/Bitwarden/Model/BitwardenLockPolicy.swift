import Foundation

/// Why the vault locks; every reason is hard: the session key and the index go at once.
enum BitwardenLockReason: Sendable, Equatable, CaseIterable {
    case explicit, idle, maxAge, quit, switchOff, moduleStart
    /// The Mac or its screens go to sleep.
    case sleep
    /// The screen locks or the screen saver starts.
    case screenLock
    /// Fast user switching moved to another session.
    case sessionResigned
}

/// When an open vault locks on its own, measured on the monotonic clock.
struct BitwardenLockPolicy: Sendable, Equatable {
    var idle: Duration = .seconds(5 * 60)
    var maxAge: Duration = .seconds(8 * 60 * 60)

    func reason(
        unlockedAt: ContinuousClock.Instant, lastActivity: ContinuousClock.Instant, now: ContinuousClock.Instant
    ) -> BitwardenLockReason? {
        if now - unlockedAt >= maxAge { return .maxAge }
        if now - lastActivity >= idle { return .idle }
        return nil
    }

    /// The earliest instant either bound can pass, for the module's one timer.
    func deadline(
        unlockedAt: ContinuousClock.Instant, lastActivity: ContinuousClock.Instant
    ) -> ContinuousClock.Instant {
        min(unlockedAt + maxAge, lastActivity + idle)
    }
}
