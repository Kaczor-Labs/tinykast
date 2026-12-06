// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's GIF writer: frames through ImageIO, looping, staged first.

import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Turns a clip, or any run of frames, into a looping GIF.
enum RecordingGIFExporter {
    /// One GIF being written; ImageIO needs the frame count before the first frame.
    final class Writer {
        private let destination: CGImageDestination
        private let frameCount: Int
        private var written = 0

        init?(url: URL, frameCount: Int) {
            guard frameCount > 0,
                let destination = CGImageDestinationCreateWithURL(
                    url as CFURL, UTType.gif.identifier as CFString, frameCount, nil)
            else { return nil }
            self.destination = destination
            self.frameCount = frameCount
            let loop = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary
            CGImageDestinationSetProperties(destination, loop)
        }

        func add(_ image: CGImage, delay: TimeInterval) {
            guard written < frameCount else { return }
            let timing =
                [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay, kCGImagePropertyGIFUnclampedDelayTime: delay,
                    ]
                ] as CFDictionary
            CGImageDestinationAddImage(destination, image, timing)
            written += 1
        }

        /// False when a frame is missing or ImageIO could not close the file.
        func finish() -> Bool { written == frameCount && CGImageDestinationFinalize(destination) }
    }

    static func write(_ frames: [CGImage], delay: TimeInterval, to url: URL) throws {
        guard let writer = Writer(url: url, frameCount: frames.count) else { throw RecordingTarget.Failure.exportFailed }
        for frame in frames { writer.add(frame, delay: delay) }
        guard writer.finish() else { throw RecordingTarget.Failure.exportFailed }
    }

    /// A failed or cancelled export leaves nothing at the destination; true when cut short.
    @concurrent
    static func export(
        _ clip: URL, _ trim: RecordingTrim, _ plan: RecordingGIFPlan, to destination: URL
    ) async throws -> Bool {
        let asset = AVURLAsset(url: clip)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RecordingTarget.Failure.exportFailed
        }
        let natural = try await track.load(.naturalSize)
        let size = plan.size(for: natural)
        let duration = try await asset.load(.duration).seconds
        let end = trim.isWhole ? duration : min(trim.end, duration)
        let times = plan.frameTimes(from: trim.isWhole ? 0 : trim.start, to: end)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size.width, height: size.height)
        let tolerance = CMTime(seconds: plan.delay / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        let staged = RecordingExporter.stagingURL(for: destination)
        guard let writer = Writer(url: staged, frameCount: times.count) else { throw RecordingTarget.Failure.exportFailed }
        do {
            var previous: CGImage?
            for seconds in times {
                try Task.checkCancellation()
                let time = CMTime(seconds: seconds, preferredTimescale: 600)
                // A moment that will not decode repeats the frame before it, so the timing holds.
                let image = (try? await generator.image(at: time).image) ?? previous
                guard let image else { throw RecordingTarget.Failure.exportFailed }
                writer.add(image, delay: plan.delay)
                previous = image
            }
            guard writer.finish() else { throw RecordingTarget.Failure.exportFailed }
            try FileManager.default.moveItem(at: staged, to: destination)
            return plan.truncates(from: trim.isWhole ? 0 : trim.start, to: end)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
    }

    @concurrent
    static func poster(_ clip: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        return try? await generator.image(at: .zero).image
    }
}
