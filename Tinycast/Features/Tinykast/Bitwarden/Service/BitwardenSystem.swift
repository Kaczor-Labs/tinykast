import Foundation

/// What a started module holds for its life: the `bw` seam, its data folder and the owner lock.
struct BitwardenSetup: Sendable {
    let backend: any BitwardenBackend
    let appData: URL
    /// Gives the data folder up; called once the last `bw lock` has ended.
    let release: @Sendable () -> Void
}

/// The system side of Bitwarden, injected so a suite can fake `bw`, the folders, the board and the clock.
struct BitwardenSystem: Sendable {
    var prepare: @MainActor @Sendable () -> Result<BitwardenSetup, BitwardenErrorCode>
    var now: @Sendable () -> ContinuousClock.Instant
    /// Returns at `deadline`; throws when its task is cancelled.
    var sleep: @Sendable (_ deadline: ContinuousClock.Instant) async throws -> Void
    var pasteboard: @MainActor @Sendable () -> any SecretPasteboardTarget
    var notificationCenters: @MainActor @Sendable () -> BitwardenLockMonitor.Centers
}

extension BitwardenErrorCode: Error {}
