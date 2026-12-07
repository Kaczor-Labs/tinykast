import AppKit
import Carbon.HIToolbox

/// The keys add-ons read from their taps and post back, so no module keeps its own copy.
enum TinykastInput {
    /// What a key types with ⌘ held on the current layout.
    @MainActor static func commandCharacter(_ keyCode: Int) -> String? {
        ASCIIKeyboardLayout.character(for: keyCode, modifiers: UInt32(cmdKey >> 8))
    }

    /// Every key code a tap can see, mapped through `character`.
    static func characters(_ character: (Int) -> String?) -> [UInt16: String] {
        (0..<128).reduce(into: [UInt16: String]()) { result, code in result[UInt16(code)] = character(code) }
    }

    /// Runs `handler` after each input source switch, until the token goes.
    @MainActor static func observeLayout(_ handler: @escaping @MainActor () -> Void) -> NotificationToken {
        let center = DistributedNotificationCenter.default()
        return NotificationToken(
            center.addObserver(
                forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil,
                queue: .main
            ) { _ in MainActor.assumeIsolated { handler() } }, center: center)
    }

    /// Tags an event as the app's own, so its taps let it through.
    nonisolated static func markOwn(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: Paster.tinycastEventTag)
    }

    /// A key down and up: to `pid` directly, or to the login session when there is none.
    nonisolated static func postKey(_ keyCode: CGKeyCode, flags: CGEventFlags, to pid: pid_t?) {
        let source = pid == nil ? CGEventSource(stateID: .combinedSessionState) : nil
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down) else { continue }
            event.flags = flags
            markOwn(event)
            if let pid { event.postToPid(pid) } else { event.post(tap: .cgSessionEventTap) }
        }
    }
}
