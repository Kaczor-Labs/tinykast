// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's scrolling capture: overlapping slices joined, three limits.

import CoreGraphics
import Foundation

/// Joins captures of one region taken while its content scrolls up into a single tall picture.
struct ScrollingStitch: Sendable {
    enum Step: Equatable, Sendable {
        case started
        case appended(rows: Int)
        case unchanged
        /// The new capture shares nothing with the last one: the page jumped too far.
        case lost
        case full
    }

    static let maximumSeconds: TimeInterval = 120
    static let maximumFrames = 512
    static let maximumPixels = 60_000_000
    /// Rows that must agree before two captures count as the same page.
    static let minimumOverlap = 16
    static let matchShare = 0.92

    private(set) var width = 0
    private(set) var frames = 0
    private var strips: [CGImage] = []
    private var last: [UInt64] = []
    private(set) var height = 0

    var isEmpty: Bool { strips.isEmpty }

    mutating func add(_ frame: CGImage) -> Step {
        guard frames < Self.maximumFrames else { return .full }
        guard let rows = Self.signatures(of: frame) else { return .lost }
        frames += 1
        guard !strips.isEmpty else {
            guard let copy = Self.strip(of: frame, rows: 0..<frame.height) else { return .lost }
            (width, height, last, strips) = (frame.width, frame.height, rows, [copy])
            return .started
        }
        guard frame.width == width, rows.count == last.count else { return .lost }
        guard let shift = Self.shift(from: last, to: rows) else { return .lost }
        guard shift > 0 else { return .unchanged }
        guard (height + shift) * width <= Self.maximumPixels else { return .full }
        guard let added = Self.strip(of: frame, rows: (frame.height - shift)..<frame.height) else { return .lost }
        strips.append(added)
        height += shift
        last = rows
        return .appended(rows: shift)
    }

    /// The joined picture, top to bottom.
    func image() -> CGImage? {
        guard let first = strips.first, width > 0, height > 0,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: first.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        var top = height
        for strip in strips {
            top -= strip.height
            context.draw(strip, in: CGRect(x: 0, y: top, width: strip.width, height: strip.height))
        }
        return context.makeImage()
    }

    /// Rows the content moved up between two captures; zero when still, nil when unrelated.
    static func shift(from old: [UInt64], to new: [UInt64]) -> Int? {
        guard old.count == new.count, old.count > minimumOverlap else { return nil }
        if old == new { return 0 }
        for shift in 1...(old.count - minimumOverlap) {
            let overlap = old.count - shift
            var matches = 0
            for row in 0..<overlap where old[row + shift] == new[row] { matches += 1 }
            if Double(matches) >= Double(overlap) * matchShare { return shift }
        }
        return nil
    }

    /// One value per pixel row, top to bottom; low bits are dropped so dithering splits no row.
    static func signatures(of image: CGImage) -> [UInt64]? {
        let (width, height) = (image.width, image.height)
        guard width > 0, height > 0,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let data = context.data
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytes = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        // A scroll bar fades in and out at the edge, so the outer eighths are not compared.
        let columns = (width / 8)..<max(width / 8 + 1, width - width / 8)
        return (0..<height).map { row in
            var hash: UInt64 = 0xCBF2_9CE4_8422_2325
            for column in columns {
                let offset = (row * width + column) * 4
                for channel in 0..<3 {
                    hash = (hash ^ UInt64(bytes[offset + channel] >> 3)) &* 0x0000_0100_0000_01B3
                }
            }
            return hash
        }
    }

    /// A copy of the rows, so a kept strip never holds its whole capture in memory.
    private static func strip(of image: CGImage, rows: Range<Int>) -> CGImage? {
        guard !rows.isEmpty,
            let part = image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: image.width, height: rows.count)),
            let context = CGContext(
                data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        return context.makeImage()
    }
}
