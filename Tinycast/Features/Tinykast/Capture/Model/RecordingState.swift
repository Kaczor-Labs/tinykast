// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's recorder service: one recording's phases, countdown and pause.

import Foundation

/// What a Record command asks for; an area or a window is picked on the selection surface first.
enum RecordingKind: String, Sendable, CaseIterable {
    case pick, screen
}

/// One recording from command to trimmer; every command and callback goes through here.
struct RecordingState: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case counting
        case starting
        case recording(since: Date)
        /// `since` already has every earlier pause taken out; `at` is when this one began.
        case paused(since: Date, at: Date)
        case stopping
        case trimming
    }

    enum Step: Equatable, Sendable {
        case begin
        case cancelCountdown
        case stop
        case ignore
    }

    private(set) var phase = Phase.idle

    var isRecording: Bool {
        switch phase {
        case .recording, .paused: true
        default: false
        }
    }

    var isPaused: Bool {
        if case .paused = phase { return true }
        return false
    }

    /// Any Record command stops a recording and cancels a countdown, so one key does all three.
    mutating func command() -> Step {
        switch phase {
        case .idle: return .begin
        case .counting:
            phase = .idle
            return .cancelCountdown
        case .recording, .paused:
            phase = .stopping
            return .stop
        case .starting, .stopping, .trimming: return .ignore
        }
    }

    /// A target is in hand: count down first, or start at once.
    mutating func picked(countdown: Bool) -> Bool {
        guard phase == .idle else { return false }
        phase = countdown ? .counting : .starting
        return true
    }

    mutating func countdownFinished() -> Bool {
        guard phase == .counting else { return false }
        phase = .starting
        return true
    }

    mutating func started(at date: Date) -> Bool {
        guard phase == .starting else { return false }
        phase = .recording(since: date)
        return true
    }

    /// True when now paused, false when resumed, nil when there is nothing to pause.
    mutating func togglePause(at now: Date) -> Bool? {
        switch phase {
        case .recording(let since):
            phase = .paused(since: since, at: now)
            return true
        case .paused(let since, let at):
            phase = .recording(since: since.addingTimeInterval(max(0, now.timeIntervalSince(at))))
            return false
        default: return nil
        }
    }

    mutating func stopRequested() -> Bool {
        guard isRecording else { return false }
        phase = .stopping
        return true
    }

    mutating func finished() -> Bool {
        guard phase == .stopping else { return false }
        phase = .trimming
        return true
    }

    /// A failure anywhere, the trimmer's answer, or the switch going off.
    mutating func reset() { phase = .idle }

    /// Recorded time, which stands still while paused.
    func elapsed(at now: Date) -> TimeInterval? {
        switch phase {
        case .recording(let since): max(0, now.timeIntervalSince(since))
        case .paused(let since, let at): max(0, at.timeIntervalSince(since))
        default: nil
        }
    }

    var pill: RecordingPillState? {
        switch phase {
        case .starting: .starting
        case .recording: .recording
        case .paused: .paused
        case .stopping: .saving
        case .idle, .counting, .trimming: nil
        }
    }
}
