// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's scrolling capture: the capture loop, controls and limits.

import CoreGraphics
import Foundation

/// Photographs one area again and again while its content scrolls, and joins what it saw.
@MainActor
final class ScrollingCaptureService {
    enum Result {
        /// `partial` when a limit ended the capture before the user did.
        case image(CGImage, partial: Bool)
        case cancelled
        case failed
    }

    static let interval: TimeInterval = 0.12
    /// How far one automatic step scrolls, as a share of the height, so slices always overlap.
    static let autoScrollShare: CGFloat = 0.4

    private let system: ScreenshotSystem
    private let hud: CaptureHUDController
    private let now: @MainActor () -> Date
    private let sleep: @MainActor (TimeInterval) async -> Void

    init(
        system: ScreenshotSystem, hud: CaptureHUDController, now: @escaping @MainActor () -> Date,
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.system = system
        self.hud = hud
        self.now = now
        self.sleep = sleep
    }

    func run(region: CGRect, exclusion: ScreenshotExclusion, autoScroll: Bool) async -> Result {
        let model = ScrollingCaptureModel()
        hud.showRegionGuide(region, .scrolling)
        hud.showScrolling(model, region: region)
        defer {
            hud.dismiss(.scrollingPill)
            hud.dismiss(.regionGuide)
        }
        var stitch = ScrollingStitch()
        var partial = false
        let started = now()
        while model.ending == nil, !Task.isCancelled {
            guard let frame = try? await system.captureArea(region, exclusion) else { break }
            let step: ScrollingStitch.Step
            (stitch, step) = await Self.adding(frame, to: stitch)
            if step == .full {
                partial = true
                break
            }
            model.height = stitch.height
            if now().timeIntervalSince(started) >= ScrollingStitch.maximumSeconds {
                partial = true
                break
            }
            if autoScroll {
                system.scroll(CGPoint(x: region.midX, y: region.midY), Int(region.height * Self.autoScrollShare))
            }
            await sleep(Self.interval)
        }
        if model.ending == .cancelled || Task.isCancelled { return .cancelled }
        model.isFinishing = true
        guard let image = await Self.joined(stitch) else { return .failed }
        return .image(image, partial: partial)
    }

    @concurrent
    private static func adding(
        _ frame: CGImage, to stitch: ScrollingStitch
    ) async -> (ScrollingStitch, ScrollingStitch.Step) {
        var stitch = stitch
        let step = stitch.add(frame)
        return (stitch, step)
    }

    @concurrent
    private static func joined(_ stitch: ScrollingStitch) async -> CGImage? { stitch.image() }
}
