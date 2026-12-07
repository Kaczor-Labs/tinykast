import AppKit

/// The system side of ⌘M, injected so a suite can fake it.
struct HideCommandMSystem: Sendable {
    let ownPID: Int32
    let frontmost: @MainActor @Sendable () -> HideCommandMTarget?
    let commandCharacter: @MainActor @Sendable (Int) -> String?
    let hasWindows: @MainActor @Sendable (Int32) -> Bool
    let hide: @MainActor @Sendable (Int32) -> Bool
    let replay: @MainActor @Sendable (_ pid: Int32, _ keyCode: Int) -> Void
}

extension HideCommandMSystem {
    static let live = HideCommandMSystem(
        ownPID: ProcessInfo.processInfo.processIdentifier,
        frontmost: {
            NSWorkspace.shared.frontmostApplication.map {
                HideCommandMTarget(
                    processIdentifier: $0.processIdentifier, bundleIdentifier: $0.bundleIdentifier,
                    canHide: $0.activationPolicy == .regular)
            }
        },
        commandCharacter: { TinykastInput.commandCharacter($0) },
        hasWindows: { pid in
            let windows =
                CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            return windows.contains {
                ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == 0
            }
        },
        hide: { pid in NSRunningApplication(processIdentifier: pid)?.hide() ?? false },
        replay: { pid, keyCode in TinykastInput.postKey(CGKeyCode(keyCode), flags: .maskCommand, to: pid) }
    )
}
