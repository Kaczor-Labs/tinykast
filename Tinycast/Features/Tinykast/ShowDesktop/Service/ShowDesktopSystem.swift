import Foundation

/// The system side of F3, injected so a suite can fake it.
struct ShowDesktopSystem: Sendable {
    /// False when the Dock call is gone from this macOS: F3 then stays Mission Control's.
    let isAvailable: Bool
    let standardFunctionKeys: @MainActor @Sendable () -> Bool
    /// Where System Settings announces a flipped F-key mode; a suite passes its own center.
    let preferenceCenter: NotificationCenter
    /// The Dock toggles: a second call brings the windows back.
    let toggleDesktop: @MainActor @Sendable () -> Void
}

extension ShowDesktopSystem {
    private typealias DockNotification = @convention(c) (CFString, Int32) -> Int32

    /// Private Dock SPI; ApplicationServices stays loaded with AppKit, so the handle is never closed.
    private static let dockNotification: DockNotification? = {
        guard
            let handle = dlopen(
                "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY),
            let symbol = dlsym(handle, "CoreDockSendNotification")
        else { return nil }
        return unsafeBitCast(symbol, to: DockNotification.self)
    }()

    static let live = ShowDesktopSystem(
        isAvailable: dockNotification != nil,
        standardFunctionKeys: {
            UserDefaults.standard.bool(forKey: ShowDesktopPolicy.standardFunctionKeysDefaultsKey)
        },
        preferenceCenter: DistributedNotificationCenter.default(),
        toggleDesktop: { _ = dockNotification?("com.apple.showdesktop.awake" as CFString, 0) }
    )
}
