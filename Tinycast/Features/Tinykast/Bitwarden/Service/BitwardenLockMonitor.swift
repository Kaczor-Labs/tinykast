import AppKit

/// What the system says that locks the vault, or wakes it so an unconfirmed lock runs again.
enum BitwardenSystemSignal: Sendable, Equatable, CaseIterable {
    case willSleep, screensDidSleep, screenLocked, screensaverStarted, sessionResigned, didWake
}

/// Sleep, screen lock and session notifications, delivered on the main actor inside the callback.
@MainActor
final class BitwardenLockMonitor {
    /// Workspace notifications, and the distributed ones the screen lock and screen saver post.
    struct Centers: Sendable {
        let workspace: NotificationCenter
        let distributed: NotificationCenter
    }

    static let workspaceSignals: [(Notification.Name, BitwardenSystemSignal)] = [
        (NSWorkspace.willSleepNotification, .willSleep),
        (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
        (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
        (NSWorkspace.didWakeNotification, .didWake)
    ]
    static let distributedSignals: [(Notification.Name, BitwardenSystemSignal)] = [
        (Notification.Name("com.apple.screenIsLocked"), .screenLocked),
        (Notification.Name("com.apple.screensaver.didstart"), .screensaverStarted)
    ]

    private var tokens: [NotificationToken] = []

    init(centers: Centers, handler: @escaping @MainActor @Sendable (BitwardenSystemSignal) -> Void) {
        let pairs = Self.workspaceSignals.map { (centers.workspace, $0.0, $0.1) }
            + Self.distributedSignals.map { (centers.distributed, $0.0, $0.1) }
        tokens = pairs.map { center, name, signal in
            // No queue: the wipe must finish before the poster, sleep included, goes on.
            let token = center.addObserver(forName: name, object: nil, queue: nil) { _ in
                guard Thread.isMainThread else {
                    // Async only so a poster off the main thread, as in a suite, never deadlocks on it.
                    Task { @MainActor in handler(signal) }
                    return
                }
                MainActor.assumeIsolated { handler(signal) }
            }
            return NotificationToken(token, center: center)
        }
    }

    func stop() { tokens = [] }
}
