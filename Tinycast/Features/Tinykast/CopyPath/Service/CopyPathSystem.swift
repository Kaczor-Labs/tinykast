import AppKit

/// The system side of Copy Path, injected so a suite can fake it.
struct CopyPathSystem: Sendable {
    /// The app that owned the menu bar before the launcher opened is Finder.
    let finderIsFront: @MainActor @Sendable () -> Bool
    /// Finder's selected items, or the folder of its front window when none is selected.
    let files: @Sendable () async throws -> [URL]
    /// Main actor only, like every write to the shared pasteboard.
    let copy: @MainActor @Sendable (String) -> Bool
    let openAutomationSettings: @MainActor @Sendable () -> Void
}

extension CopyPathSystem {
    static let live = CopyPathSystem(
        finderIsFront: { NSWorkspace.shared.menuBarOwningApplication?.bundleIdentifier == TinykastFinder.bundleID },
        files: {
            let selection = try await TinykastFinder.selection()
            if !selection.isEmpty { return selection }
            return try await TinykastFinder.frontFolder().map { [$0] } ?? []
        },
        copy: { Paster.copyPlainText($0) },
        openAutomationSettings: { TinykastFinder.openAutomationSettings() })
}
