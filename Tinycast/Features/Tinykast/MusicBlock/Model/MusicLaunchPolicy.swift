// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's music launch support: keys 16-20, key-down only, never a repeat.

import Foundation

/// Only an observed media key explains an automatic launch of the system music app.
enum MusicLaunchPolicy {
    static let launchArmWindow: TimeInterval = 2
    static let blockedBundleIDs: Set<String> = ["com.apple.Music", "com.apple.iTunes"]
    static let launchKeys: Set<TinykastMediaKey.Key> = [.play, .next, .previous, .fast, .rewind]

    static func arms(_ key: TinykastMediaKey) -> Bool {
        key.isDown && !key.isRepeat && key.key.map(launchKeys.contains) == true
    }

    /// CGEventTimestamp is nanoseconds of uptime, the `systemUptime` clock; zero carries no time.
    static func uptime(eventTimestamp: UInt64) -> TimeInterval? {
        eventTimestamp > 0 ? TimeInterval(eventTimestamp) / 1_000_000_000 : nil
    }

    /// A newer click or key press takes precedence over the media key; bad evidence never blocks.
    static func shouldBlock(now: TimeInterval, keyAt: TimeInterval?, gestureAge: TimeInterval) -> Bool {
        guard now.isFinite, now >= 0, let keyAt, keyAt.isFinite, keyAt >= 0, !gestureAge.isNaN, gestureAge >= 0
        else { return false }
        let elapsed = now - keyAt
        return (0...launchArmWindow).contains(elapsed) && gestureAge > elapsed
    }
}
