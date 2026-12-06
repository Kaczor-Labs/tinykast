// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's screenshot support: coordinate conversions, click threshold.

import CoreGraphics

/// One display as it looked when the session froze it; `frame` is in Quartz global points.
struct ScreenshotFrozenDisplay: Sendable {
    let id: UInt32
    let frame: CGRect
    let image: CGImage

    /// The capture's pixels per point.
    var scale: CGFloat { frame.width > 0 ? CGFloat(image.width) / frame.width : 1 }
}

enum ScreenshotGeometry {
    static let clickThreshold: CGFloat = 4

    static func isClick(from origin: CGPoint, to end: CGPoint) -> Bool {
        abs(end.x - origin.x) < clickThreshold && abs(end.y - origin.y) < clickThreshold
    }

    /// Quartz (top-left origin) into Cocoa (bottom-left); the primary display anchors both.
    static func cocoaRect(fromQuartz rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The drag between two points, kept inside `bounds`; empty when it leaves them entirely.
    static func selection(from origin: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect {
        let rect = CGRect(x: min(origin.x, end.x), y: min(origin.y, end.y),
                          width: abs(end.x - origin.x), height: abs(end.y - origin.y))
        let clamped = rect.intersection(bounds)
        return clamped.isNull ? .zero : clamped
    }

    /// The frozen pixels under a Quartz global rect, rounded outward to whole pixels.
    static func crop(_ display: ScreenshotFrozenDisplay, to rect: CGRect) -> CGImage? {
        let size = display.frame.size
        guard size.width > 0, size.height > 0 else { return nil }
        let image = CGRect(x: 0, y: 0, width: display.image.width, height: display.image.height)
        let scaleX = image.width / size.width
        let scaleY = image.height / size.height
        let local = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let pixels = CGRect(x: local.minX * scaleX, y: local.minY * scaleY,
                            width: local.width * scaleX, height: local.height * scaleY).integral
            .intersection(image)
        guard !pixels.isNull, !pixels.isEmpty else { return nil }
        return display.image.cropping(to: pixels)
    }
}

struct CaptureSelectionModifiers: OptionSet, Sendable {
    let rawValue: Int
    /// Shift keeps the selection square.
    static let square = Self(rawValue: 1)
    /// Option grows it from where the drag began.
    static let fromCentre = Self(rawValue: 2)
}

/// One drag across a display: where it began, where it ends, and the pointer that drives it.
struct CaptureSelectionDrag: Equatable, Sendable {
    private(set) var anchor: CGPoint
    private(set) var end: CGPoint
    private var pointer: CGPoint

    init(at point: CGPoint) {
        anchor = point
        end = point
        pointer = point
    }

    var isClick: Bool { ScreenshotGeometry.isClick(from: anchor, to: end) }

    /// With `moving` the selection follows the pointer at its size, stopping at display edges.
    mutating func update(to point: CGPoint, moving: Bool, in bounds: CGRect) {
        defer { pointer = point }
        guard moving else { return end = point }
        let box = CGRect(
            x: min(anchor.x, end.x), y: min(anchor.y, end.y), width: abs(end.x - anchor.x),
            height: abs(end.y - anchor.y))
        let dx = min(max(point.x - pointer.x, bounds.minX - box.minX), bounds.maxX - box.maxX)
        let dy = min(max(point.y - pointer.y, bounds.minY - box.minY), bounds.maxY - box.maxY)
        anchor = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
        end = CGPoint(x: end.x + dx, y: end.y + dy)
    }

    func rect(_ modifiers: CaptureSelectionModifiers = [], in bounds: CGRect) -> CGRect {
        var dx = end.x - anchor.x, dy = end.y - anchor.y
        if modifiers.contains(.square) {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        let rect =
            modifiers.contains(.fromCentre)
            ? CGRect(x: anchor.x - abs(dx), y: anchor.y - abs(dy), width: abs(dx) * 2, height: abs(dy) * 2)
            : CGRect(x: min(anchor.x, anchor.x + dx), y: min(anchor.y, anchor.y + dy), width: abs(dx), height: abs(dy))
        let clamped = rect.intersection(bounds)
        return clamped.isNull ? .zero : clamped
    }
}

extension ScreenshotGeometry {
    /// Whole device pixels with even sides, as a video encoder needs; the origin never moves out.
    static func evenPixelRect(_ rect: CGRect, in frame: CGRect, scale: CGFloat) -> CGRect {
        guard scale > 0 else { return rect }
        let x = ((rect.minX - frame.minX) * scale).rounded(.down)
        let y = ((rect.minY - frame.minY) * scale).rounded(.down)
        let width = (rect.width * scale).rounded(.down), height = (rect.height * scale).rounded(.down)
        return CGRect(
            x: frame.minX + x / scale, y: frame.minY + y / scale,
            width: (width - width.truncatingRemainder(dividingBy: 2)) / scale,
            height: (height - height.truncatingRemainder(dividingBy: 2)) / scale)
    }

    /// The selection's size in device pixels, as the badge under it reads.
    static func badge(_ rect: CGRect, scale: CGFloat) -> String {
        "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded()))"
    }
}
