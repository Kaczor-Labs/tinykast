// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's screenshot support: the loupe's sample, zoom and placement.

import CoreGraphics
import Foundation

/// The pixel loupe's maths: what it samples, how far it magnifies and where it sits.
enum CaptureLoupe {
    static let zoomSteps = [4, 6, 8, 12, 16, 24]
    static let standardZoom = 8
    /// The gap between the pointer and the loupe's nearest corner.
    static let pointerGap: CGFloat = 16
    /// Below this magnification a grid line would be wider than the pixels it separates.
    static let gridZoom = 8

    static func stepped(_ zoom: Int, up: Bool) -> Int {
        (up ? zoomSteps.first { $0 > zoom } : zoomSteps.last { $0 < zoom }) ?? zoom
    }

    /// An odd count, so one whole pixel sits in the middle.
    static func pixelsAcross(side: CGFloat, zoom: Int) -> Int {
        let count = max(1, Int(side) / max(1, zoom))
        return count.isMultiple(of: 2) ? count + 1 : count
    }

    /// The device pixel under a global point on a display, kept inside the picture.
    static func pixel(at point: CGPoint, in frame: CGRect, scale: CGFloat, size: (width: Int, height: Int))
        -> (x: Int, y: Int)
    {
        let x = Int(((point.x - frame.minX) * scale).rounded(.down))
        let y = Int(((point.y - frame.minY) * scale).rounded(.down))
        return (min(max(x, 0), max(0, size.width - 1)), min(max(y, 0), max(0, size.height - 1)))
    }

    /// The square of pixels the loupe shows; past the picture's edge it draws empty.
    static func sampleRect(around pixel: (x: Int, y: Int), across: Int) -> CGRect {
        CGRect(x: pixel.x - across / 2, y: pixel.y - across / 2, width: across, height: across)
    }

    /// The point one nudge away, in global points.
    static func nudged(_ point: CGPoint, dx: Int, dy: Int, scale: CGFloat) -> CGPoint {
        CGPoint(x: point.x + CGFloat(dx) / max(scale, 0.1), y: point.y + CGFloat(dy) / max(scale, 0.1))
    }

    /// Below and right of the pointer, flipped at an edge so it never leaves the display.
    static func origin(pointer: CGPoint, size: CGSize, in bounds: CGRect) -> CGPoint {
        var x = pointer.x + pointerGap, y = pointer.y + pointerGap
        if x + size.width > bounds.maxX { x = pointer.x - pointerGap - size.width }
        if y + size.height > bounds.maxY { y = pointer.y - pointerGap - size.height }
        return CGPoint(x: max(bounds.minX, x), y: max(bounds.minY, y))
    }
}
