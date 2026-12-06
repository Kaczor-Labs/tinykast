// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's recorder support: GIF sizes, frame rates, clipboard limit.

import CoreGraphics
import Foundation

enum RecordingFormat: String, CaseIterable, Sendable { case video, gif }

/// How a clip becomes a GIF: how large, how many frames a second, and which moments are drawn.
struct RecordingGIFPlan: Equatable, Sendable {
    static let longEdges = [420, 600, 800]
    static let frameRates = [8, 12, 15]
    /// A GIF this long is the wrong format; frames past it are dropped, not the Mac's memory.
    static let maximumFrames = 1800
    /// Past this a GIF goes to the clipboard as a file only.
    static let clipboardByteLimit = 64 * 1024 * 1024

    let longEdge: Int
    let frameRate: Int

    init(longEdge: Int = 600, frameRate: Int = 12) {
        self.longEdge = Self.longEdges.contains(longEdge) ? longEdge : 600
        self.frameRate = Self.frameRates.contains(frameRate) ? frameRate : 12
    }

    /// GIF states a delay in hundredths of a second, so the rate is rounded to what plays.
    var delay: TimeInterval { (100 / Double(frameRate)).rounded() / 100 }

    /// The frame size: the long edge capped, the aspect kept, never enlarged.
    func size(for source: CGSize) -> (width: Int, height: Int) {
        guard source.width > 0, source.height > 0 else { return (1, 1) }
        let fit = min(1, CGFloat(longEdge) / max(source.width, source.height))
        return (max(1, Int((source.width * fit).rounded())), max(1, Int((source.height * fit).rounded())))
    }

    /// One time per frame across the kept part of the clip.
    func frameTimes(from start: TimeInterval, to end: TimeInterval) -> [TimeInterval] {
        guard end > start, start.isFinite, end.isFinite else { return [] }
        let count = min(Self.maximumFrames, max(1, Int(((end - start) / delay).rounded(.down))))
        return (0..<count).map { start + Double($0) * delay }
    }

    /// True when the kept part needs more than `maximumFrames`, so the GIF ends before the clip.
    func truncates(from start: TimeInterval, to end: TimeInterval) -> Bool {
        guard end > start, start.isFinite, end.isFinite else { return false }
        return ((end - start) / delay).rounded(.down) > Double(Self.maximumFrames)
    }
}
