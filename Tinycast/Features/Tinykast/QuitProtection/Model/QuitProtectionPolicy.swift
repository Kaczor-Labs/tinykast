import Foundation

/// How a confirmed ⌘Q reaches its app, and which app is never held back.
enum QuitProtectionPolicy {
    enum Route: Equatable, Sendable {
        /// Ask the app to quit, as its own Quit menu item would.
        case terminate
        /// Hand the key back: the app passes it on, or answers only to the key itself.
        case replay
    }

    static let finderBundleIdentifier = "com.apple.finder"
    /// Ignores a native quit request, so only the key itself quits it.
    static let steamBundleIdentifier = "com.valvesoftware.steam"

    /// Finder has no ⌘Q of its own, so its key passes untouched and nothing here can quit it.
    static func protects(bundleIdentifier: String) -> Bool {
        bundleIdentifier != finderBundleIdentifier
    }

    static func route(bundleIdentifier: String) -> Route {
        let replays =
            TinykastKeyForwarding.forwardsKeys(bundleIdentifier)
            || bundleIdentifier == steamBundleIdentifier
        return replays ? .replay : .terminate
    }
}
