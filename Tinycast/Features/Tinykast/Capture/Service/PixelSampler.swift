// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's quick tools: one pixel read in its own profile, then sRGB.

import CoreGraphics
import Foundation

/// Reads colours out of a frozen display; every format states sRGB, so the pixel converts first.
enum PixelSampler {
    /// Nil outside the picture. `x`, `y` are device pixels from the top left.
    static func color(in image: CGImage, x: Int, y: Int) -> ColorValue? {
        guard (0..<image.width).contains(x), (0..<image.height).contains(y),
            let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return false }
            context.interpolationQuality = .none
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return nil }
        return ColorValue(red: Double(bytes[0]) / 255, green: Double(bytes[1]) / 255, blue: Double(bytes[2]) / 255)
    }

    /// The colour under a Quartz global point on whichever frozen display holds it.
    static func color(at point: CGPoint, in frozen: [ScreenshotFrozenDisplay]) -> ColorValue? {
        guard let display = frozen.first(where: { $0.frame.contains(point) }) else { return nil }
        let pixel = CaptureLoupe.pixel(
            at: point, in: display.frame, scale: display.scale, size: (display.image.width, display.image.height))
        return color(in: display.image, x: pixel.x, y: pixel.y)
    }

    /// The loupe's square of pixels, with whatever hangs past the edge left clear.
    static func sample(of image: CGImage, rect: CGRect) -> CGImage? {
        let (width, height) = (Int(rect.width), Int(rect.height))
        guard width > 0, height > 0,
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let inside = rect.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !inside.isNull, !inside.isEmpty, let part = image.cropping(to: inside) else { return context.makeImage() }
        context.interpolationQuality = .none
        context.draw(
            part,
            in: CGRect(
                x: inside.minX - rect.minX, y: rect.maxY - inside.maxY, width: inside.width, height: inside.height))
        return context.makeImage()
    }
}
