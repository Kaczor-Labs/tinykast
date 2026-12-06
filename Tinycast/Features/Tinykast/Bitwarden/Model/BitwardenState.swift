import Foundation

/// The vault as a pure step; a lock is `.wipe` at once, then `.lockCLI` once the child is gone.
struct BitwardenState: Sendable, Equatable {
    typealias Instant = ContinuousClock.Instant

    enum Phase: Sendable, Equatable {
        /// The crash-recovery `bw lock` and the login probe are running.
        case starting
        case unconfigured(BitwardenErrorCode)
        case locked
        case unlocking
        /// Unlocked: `sync`, then `list items`, are building the index.
        case loading
        case unlocked
    }

    enum Event: Sendable, Equatable {
        case setupFailed(BitwardenErrorCode)
        case start
        /// Nil when `bw` answered and the user is logged in.
        case probed(generation: Int, BitwardenErrorCode?)
        case unlockRequested
        /// The password failed `BitwardenPassword.line`; nothing was spawned.
        case passwordRejected
        case unlocked(generation: Int)
        case unlockFailed(generation: Int, BitwardenErrorCode)
        case syncRequested
        case synced(generation: Int, ok: Bool)
        case listed(generation: Int)
        case listFailed(generation: Int, BitwardenErrorCode)
        case activity
        case tick
        case lock(BitwardenLockReason)
        case lockFinished(generation: Int, ok: Bool)
        /// The Mac woke: limits are checked again and an unconfirmed `bw lock` runs before anything else.
        case woke
    }

    enum Effect: Sendable, Equatable {
        /// Phase 1, run before anything awaits: drop the session key, index and picker.
        case wipe
        /// Phase 2: end the running child, then `bw lock`.
        case lockCLI(generation: Int)
        case probe(generation: Int)
        case unlockCLI(generation: Int)
        case syncCLI(generation: Int)
        case listCLI(generation: Int)
        case publish
        case schedule(Instant)
    }

    private(set) var phase: Phase = .starting
    /// Bumped by every lock; a result started under an older one is dropped unread.
    private(set) var generation = 0
    private(set) var lastError: BitwardenErrorCode?
    /// The index came from the local copy because `bw sync` failed.
    private(set) var offline = false
    /// A `bw lock` has not confirmed since the last wipe; the next unlock runs one first.
    private(set) var lockPending = false
    private(set) var unlockedAt: Instant?
    private(set) var lastActivity: Instant?
    let policy: BitwardenLockPolicy

    /// Failures that prove `bw unlock` never opened the vault on disk.
    static let unlockLeftLocked: Set<BitwardenErrorCode> = [.wrongPassword, .notLoggedIn, .invalidPassword]

    init(policy: BitwardenLockPolicy = BitwardenLockPolicy()) {
        self.policy = policy
    }

    var status: BitwardenStatus.State {
        switch phase {
        case .unconfigured: .unconfigured
        case .loading, .unlocked: .unlocked
        case .starting, .locked, .unlocking: .locked
        }
    }

    var hasSession: Bool { phase == .loading || phase == .unlocked }

    mutating func handle(_ event: Event, now: Instant) -> [Effect] {
        switch event {
        case .setupFailed(let code):
            phase = .unconfigured(code)
            lastError = code
            return [.publish]
        case .start:
            guard phase == .starting else { return [] }
            return lock(.moduleStart)
        case .probed(let stamp, let code):
            guard stamp == generation, phase == .starting else { return [] }
            phase = code.map(Phase.unconfigured) ?? .locked
            lastError = code
            return [.publish]
        case .unlockRequested:
            guard phase == .locked || phase == .unconfigured(.notLoggedIn) else { return [] }
            phase = .unlocking
            lastError = nil
            return (lockPending ? [.lockCLI(generation: generation)] : []) + [.unlockCLI(generation: generation)]
        case .passwordRejected:
            guard phase == .locked || phase == .unconfigured(.notLoggedIn) else { return [] }
            lastError = .invalidPassword
            return [.publish]
        case .unlocked(let stamp):
            guard stamp == generation, phase == .unlocking else { return [] }
            phase = .loading
            unlockedAt = now
            lastActivity = now
            return [.publish, .syncCLI(generation: generation), .schedule(deadline(now))]
        case .unlockFailed(let stamp, let code):
            guard stamp == generation, phase == .unlocking else { return [] }
            phase = code == .notLoggedIn ? .unconfigured(.notLoggedIn) : .locked
            lastError = code
            guard !Self.unlockLeftLocked.contains(code) else { return [.publish] }
            // A timeout or an unreadable key may follow a `bw` that already unlocked its data file.
            lockPending = true
            return [.publish, .lockCLI(generation: generation)]
        case .syncRequested:
            guard phase == .unlocked else { return [] }
            if let reason = expired(now) { return handle(.lock(reason), now: now) }
            phase = .loading
            lastActivity = now
            return [.syncCLI(generation: generation)]
        case .synced(let stamp, let ok):
            guard stamp == generation, phase == .loading else { return [] }
            if let reason = expired(now) { return handle(.lock(reason), now: now) }
            offline = !ok
            return [.listCLI(generation: generation)]
        case .listed(let stamp):
            guard stamp == generation, phase == .loading else { return [] }
            if let reason = expired(now) { return handle(.lock(reason), now: now) }
            phase = .unlocked
            return [.publish]
        case .listFailed(let stamp, let code):
            guard stamp == generation, hasSession else { return [] }
            let effects = lock(.explicit)
            lastError = code
            return effects
        case .activity:
            guard hasSession else { return [] }
            if let reason = expired(now) { return handle(.lock(reason), now: now) }
            lastActivity = now
            return []
        case .tick:
            guard hasSession else { return [] }
            if let reason = expired(now) { return handle(.lock(reason), now: now) }
            return [.schedule(deadline(now))]
        case .lock(let reason):
            return lock(reason)
        case .lockFinished(let stamp, let ok):
            guard stamp == generation else { return [] }
            lockPending = !ok
            return []
        case .woke:
            if let reason = expired(now) { return lock(reason) }
            guard lockPending, phase == .locked else { return [] }
            return [.lockCLI(generation: generation)]
        }
    }

    /// A lock while starting drops the probe, so it probes again unless the module is stopping.
    private mutating func lock(_ reason: BitwardenLockReason) -> [Effect] {
        generation += 1
        unlockedAt = nil
        lastActivity = nil
        offline = false
        lockPending = true
        switch phase {
        case .starting, .unconfigured: break
        case .locked, .unlocking, .loading, .unlocked: phase = .locked
        }
        let effects: [Effect] = [.wipe, .lockCLI(generation: generation), .publish]
        guard phase == .starting, reason != .quit, reason != .switchOff else { return effects }
        return effects + [.probe(generation: generation)]
    }

    private func expired(_ now: Instant) -> BitwardenLockReason? {
        guard let unlockedAt, let lastActivity else { return nil }
        return policy.reason(unlockedAt: unlockedAt, lastActivity: lastActivity, now: now)
    }

    private func deadline(_ now: Instant) -> Instant {
        guard let unlockedAt, let lastActivity else { return now }
        return policy.deadline(unlockedAt: unlockedAt, lastActivity: lastActivity)
    }
}
