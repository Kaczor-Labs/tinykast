import AppKit
import CoreGraphics

extension TinykastTapHub {
    static func live() -> TinykastTapHub {
        TinykastTapHub(Environment(
            syntheticTag: Paster.tinycastEventTag, isTrusted: { Permissions.isAccessibilityTrusted() },
            makeSession: { TinykastTapThread.start($0) },
            watch: { hub in
                TinykastTapWatch(
                    token: TinykastTapMonitor(hub: hub),
                    sessionActive: TinykastTapPolicy.isOnConsole(CGSessionCopyCurrentDictionary() as? [String: Any]))
            }))
    }
}

/// What macOS never tells a tap by itself: a new Accessibility grant, and a switched-away login.
@MainActor
final class TinykastTapMonitor {
    private var tokens: [NotificationToken] = []
    private var grantToken: DarwinNotificationToken?

    init(hub: TinykastTapHub, center: NotificationCenter = .default, workspace: NotificationCenter? = nil) {
        let workspace = workspace ?? NSWorkspace.shared.notificationCenter
        tokens = [NSApplication.didBecomeActiveNotification, NSWindow.didBecomeKeyNotification].map { name in
            NotificationToken(center.addObserver(forName: name, object: nil, queue: .main) { [weak hub] _ in
                MainActor.assumeIsolated { hub?.refreshPermission() }
            }, center: center)
        }
        let transitions = [
            (NSWorkspace.sessionDidResignActiveNotification, false),
            (NSWorkspace.sessionDidBecomeActiveNotification, true),
        ]
        tokens += transitions.map { name, isActive in
            NotificationToken(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak hub] _ in
                MainActor.assumeIsolated { hub?.setSessionActive(isActive) }
            }, center: workspace)
        }
        // tccd's change reads back a moment after the notice, so trust is reread twice.
        grantToken = DarwinNotificationToken("com.apple.tcc.access.changed") { [weak hub] in
            hub?.refreshPermission()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak hub] in hub?.refreshPermission() }
        }
    }
}
