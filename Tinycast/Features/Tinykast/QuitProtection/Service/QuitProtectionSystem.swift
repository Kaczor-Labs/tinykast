import AppKit

/// The system side of Quit Protection, injected so a suite can fake it.
struct QuitProtectionSystem: Sendable {
    let uptime: @Sendable () -> TimeInterval
    let frontmost: @MainActor @Sendable () -> QuitProtectionEngine.Target?
    let workspaceNotifications: @MainActor @Sendable () -> NotificationCenter
    let commandCharacter: @MainActor @Sendable (Int) -> String?
    let terminate: @MainActor @Sendable (Int32) -> Bool
    /// ⌘Q typed again, tagged so the tap lets it through.
    let replay: @MainActor @Sendable (_ pid: Int32, _ keyCode: UInt16) -> Void
    let sleep: @MainActor @Sendable (Duration) async throws -> Void
}

extension QuitProtectionSystem {
    static let live = QuitProtectionSystem(
        uptime: { ProcessInfo.processInfo.systemUptime },
        frontmost: {
            guard let app = NSWorkspace.shared.frontmostApplication, let bundleID = app.bundleIdentifier
            else { return nil }
            return QuitProtectionEngine.Target(processIdentifier: app.processIdentifier, bundleIdentifier: bundleID)
        },
        workspaceNotifications: { NSWorkspace.shared.notificationCenter },
        commandCharacter: { TinykastInput.commandCharacter($0) },
        terminate: { pid in NSRunningApplication(processIdentifier: pid)?.terminate() ?? false },
        replay: { pid, keyCode in TinykastInput.postKey(keyCode, flags: .maskCommand, to: pid) },
        sleep: { try await Task.sleep(for: $0) }
    )
}
