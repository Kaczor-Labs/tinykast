// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 675f696a's session activity support: when a tap may be in the event chain.

import CoreGraphics

/// The pure rules of the shared tap: its mask bits, when it may run, and how it comes back.
enum TinykastTapPolicy {
    /// Waits before each rebuild of a session that ended on its own; past the last, a change retries.
    static let rebuildDelays: [Double] = [0, 1, 5]
    /// A session that lived this long ended for a new reason, so its rebuilds start over.
    static let stableLifetime: Double = 30

    static func mask(for type: CGEventType) -> CGEventMask {
        mask(rawType: type.rawValue)
    }

    static func mask(for types: [CGEventType]) -> CGEventMask {
        types.reduce(0) { $0 | mask(for: $1) }
    }

    static func mask(rawType: UInt32) -> CGEventMask {
        guard rawType < CGEventMask.bitWidth else { return 0 }
        return 1 << CGEventMask(rawType)
    }

    static func options(hasSynchronousConsumers: Bool) -> CGEventTapOptions {
        hasSynchronousConsumers ? .defaultTap : .listenOnly
    }

    static func isDisabledNotice(_ type: CGEventType) -> Bool {
        type == .tapDisabledByTimeout || type == .tapDisabledByUserInput
    }

    /// A tap left in a switched-away login session stalls the account on screen, so none runs there.
    static func shouldRun(hasSubscribers: Bool, trusted: Bool, sessionActive: Bool) -> Bool {
        hasSubscribers && trusted && sessionActive
    }

    static func rebuildDelay(attempt: Int) -> Double? {
        rebuildDelays.indices.contains(attempt) ? rebuildDelays[attempt] : nil
    }

    /// Unreadable counts as on screen: an active session never announces that it became active.
    static func isOnConsole(_ session: [String: Any]?) -> Bool {
        guard let value = session?[kCGSessionOnConsoleKey as String] else { return true }
        return (value as? Bool) ?? true
    }
}
