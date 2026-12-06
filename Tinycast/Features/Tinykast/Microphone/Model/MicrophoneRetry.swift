// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's mic mute support: bounded retries for one fought-over input.

import Foundation

/// How often one input may be silenced again when something keeps reopening it.
struct MicrophoneRetry: Equatable, Sendable {
    static let freeAttempts = 3
    static let maximumAttempts = 10
    static let longestWait: TimeInterval = 30
    /// A write that held this long ended the fight.
    static let settle: TimeInterval = 2
    static let forget: TimeInterval = 60

    private(set) var attempts = 0
    private(set) var lastWrite: TimeInterval = -.infinity

    var notBefore: TimeInterval {
        guard attempts >= Self.freeAttempts else { return lastWrite }
        return lastWrite + min(Self.longestWait, 0.25 * pow(2, Double(attempts - Self.freeAttempts)))
    }

    /// Past the last timed attempt only a hardware notice retries, so nothing polls forever.
    var isTimed: Bool { attempts < Self.maximumAttempts }

    mutating func allows(at now: TimeInterval) -> Bool {
        if now - lastWrite >= Self.forget { attempts = 0 }
        return now >= notBefore
    }

    mutating func wrote(at now: TimeInterval) {
        attempts = min(attempts + 1, Self.maximumAttempts)
        lastWrite = now
    }

    mutating func sawSilence(at now: TimeInterval) {
        if now - lastWrite >= Self.settle { attempts = 0 }
    }
}
