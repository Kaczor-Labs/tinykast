// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's recorder support: the pause clock that cuts paused spans out.

import Foundation

/// What the recording pill shows; the buttons answer only while there is something to stop.
enum RecordingPillState: Equatable, Sendable {
    case starting, recording, paused, saving

    var buttonsEnabled: Bool { self == .recording || self == .paused }
    var showsSpinner: Bool { self == .starting || self == .saving }
}

/// A pill has room for the real clock: minutes and seconds, then hours.
enum RecordingClock {
    static func text(_ elapsed: TimeInterval) -> String {
        let seconds = Int(max(0, elapsed.isFinite ? elapsed : 0))
        let (hours, minutes) = (seconds / 3600, seconds / 60 % 60)
        let tail = String(format: "%02d", seconds % 60)
        return hours > 0 ? "\(hours):" + String(format: "%02d", minutes) + ":\(tail)" : "\(minutes):\(tail)"
    }
}

/// Maps capture time to file time: a paused span takes no room, and samples inside it are dropped.
struct RecordingPauseClock: Equatable, Sendable {
    /// Every finished pause, oldest first, from its press to its resume.
    private(set) var spans: [Range<TimeInterval>] = []
    private(set) var pausedAt: TimeInterval?

    var isPaused: Bool { pausedAt != nil }
    var pausedTotal: TimeInterval { spans.reduce(0) { $0 + $1.upperBound - $1.lowerBound } }

    mutating func pause(at time: TimeInterval) {
        if pausedAt == nil { pausedAt = time }
    }

    mutating func resume(at time: TimeInterval) {
        guard let pausedAt else { return }
        if time > pausedAt { spans.append(pausedAt..<time) }
        self.pausedAt = nil
    }

    /// Nil for a sample stamped inside any pause, however late it arrives; others keep their place.
    func fileTime(for time: TimeInterval) -> TimeInterval? {
        if let pausedAt, time >= pausedAt { return nil }
        var paused: TimeInterval = 0
        for span in spans where time >= span.lowerBound {
            guard time >= span.upperBound else { return nil }
            paused += span.upperBound - span.lowerBound
        }
        return time - paused
    }

    /// Where the file ends when the capture stops at `time`.
    func length(at time: TimeInterval) -> TimeInterval {
        (pausedAt.map { min($0, time) } ?? time) - pausedTotal
    }
}

/// The ring drawn where the pointer clicked, so a viewer sees the click a recording cannot show.
enum ClickRing {
    static let duration: TimeInterval = 0.45
    static let startDiameter: CGFloat = 14
    static let endDiameter: CGFloat = 46
    static let lineWidth: CGFloat = 2.5

    static func diameter(progress: Double) -> CGFloat {
        let eased = 1 - pow(1 - min(max(progress, 0), 1), 3)
        return startDiameter + (endDiameter - startDiameter) * eased
    }

    static func opacity(progress: Double) -> Double { 1 - min(max(progress, 0), 1) }

    /// The overlay's square frame around a click, in whichever space the point is in.
    static func frame(around point: CGPoint) -> CGRect {
        let side = endDiameter + lineWidth * 2
        return CGRect(x: point.x - side / 2, y: point.y - side / 2, width: side, height: side)
    }
}
