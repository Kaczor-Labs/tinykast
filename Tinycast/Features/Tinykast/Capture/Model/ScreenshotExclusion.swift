// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's capture policy and pickable windows.

import CoreGraphics

/// One on-screen window as the window list reports it; `frame` is in Quartz global points.
struct ScreenshotWindow: Equatable, Sendable {
    let id: UInt32
    let ownerPID: Int32
    var bundleID: String?
    let frame: CGRect
    var layer = 0
    var alpha = 1.0
    /// WindowServer's sharing state isn't none.
    var isShared = true
    /// The selection surface or other capture UI of ours, which no capture ever shows.
    var isCaptureUI = false
}

/// Of our own windows, only capture UI and those that opt out of sharing stay out of a still.
struct ScreenshotExclusion: Equatable, Sendable {
    static let minimumPickSize: CGFloat = 40

    let pid: Int32
    let bundleID: String?

    func excludes(_ window: ScreenshotWindow) -> Bool {
        let own = window.ownerPID == pid || (bundleID != nil && window.bundleID == bundleID)
        return own && (window.isCaptureUI || !window.isShared)
    }

    /// Windows a click can capture, front to back: ordinary, visible, big enough, not excluded.
    func pickable(_ windows: [ScreenshotWindow]) -> [ScreenshotWindow] {
        windows.filter {
            $0.layer == 0 && !excludes($0) && $0.alpha > 0.01
                && $0.frame.width >= Self.minimumPickSize && $0.frame.height >= Self.minimumPickSize
        }
    }

    static func window(at point: CGPoint, in frontToBack: [ScreenshotWindow]) -> ScreenshotWindow? {
        frontToBack.first { $0.frame.contains(point) }
    }
}

/// Which of the app's own windows a capture must leave out, decided without a window server.
enum CaptureWindowExclusion {
    enum Kind: Equatable, Sendable {
        /// A HUD pill or box: the toast, the countdown, the recording pill.
        case hud
        /// A capture surface of the add-on: selection, preview, guides, scrolling controls.
        case captureUI
        /// A pinned capture is content the user placed, so it stays in the picture.
        case pin
        case other
    }

    struct Window: Equatable, Sendable {
        let id: UInt32
        let kind: Kind
    }

    static func excludedIDs(_ own: [Window]) -> Set<UInt32> {
        Set(own.filter { $0.kind == .hud || $0.kind == .captureUI }.map(\.id))
    }

    /// The shareable windows a content filter excludes, in the order the window server listed them.
    static func excluded<Shareable>(_ windows: [Shareable], id: (Shareable) -> UInt32, ids: Set<UInt32>) -> [Shareable] {
        windows.filter { ids.contains(id($0)) }
    }

    /// A running stream's filter is rebuilt only when a window it does not yet exclude appears.
    static func needsRefresh(current: Set<UInt32>, applied: Set<UInt32>) -> Bool { !current.isSubset(of: applied) }
}

extension CaptureWindowExclusion.Window {
    /// A window number that is no window server ID, such as `1 << 32`, yields nil rather than trapping.
    init?(windowNumber: Int, kind: CaptureWindowExclusion.Kind) {
        guard let id = UInt32(exactly: windowNumber), id > 0 else { return nil }
        self.init(id: id, kind: kind)
    }
}
