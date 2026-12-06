// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint ec6a9623's quick preview: its actions and keys; Copy stays live.

import CoreGraphics
import Foundation

enum CapturePreviewAction: String, CaseIterable, Sendable {
    case copy, save, reveal, edit, pin, copyText, discard, close
}

enum CapturePreviewKey: Equatable, Sendable {
    case escape, delete, enter
    case character(Character)
}

/// The floating preview of one finished capture: which buttons it shows and which still answer.
struct CapturePreview: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case screenshot, recording }

    /// Seconds before the preview leaves by itself; zero keeps it until dismissed.
    static let dwells = [0, 1, 2, 3, 5, 10]

    let kind: Kind
    private(set) var savedFile: URL?
    private(set) var copied = false
    /// A save is being written, so a second press cannot start another.
    private(set) var isSaving = false
    /// Why a recording sits where it does, when it was rescued or recovered.
    var caption: String?
    /// Actions whose feature is switched off, so the strip never offers them.
    let hidden: Set<CapturePreviewAction>

    init(
        kind: Kind, savedFile: URL? = nil, copied: Bool = false, caption: String? = nil,
        hidden: Set<CapturePreviewAction> = []
    ) {
        self.kind = kind
        self.savedFile = savedFile
        self.copied = copied
        self.caption = caption
        self.hidden = hidden
    }

    /// The strip, left to right; Reveal appears once there is a file to show.
    var actions: [CapturePreviewAction] {
        let reveal: [CapturePreviewAction] = savedFile == nil ? [] : [.reveal]
        let all: [CapturePreviewAction] =
            switch kind {
            case .screenshot: [.copy, .save] + reveal + [.edit, .pin, .copyText, .discard]
            case .recording: reveal + [.copy, .discard]
            }
        return all.filter { !hidden.contains($0) }
    }

    /// Only a second save does harm, a duplicate file; a second copy just restores the clipboard.
    func isEnabled(_ action: CapturePreviewAction) -> Bool {
        guard actions.contains(action) || action == .close else { return false }
        return action != .save || (savedFile == nil && !isSaving)
    }

    mutating func didCopy() { copied = true }

    mutating func willSave() { isSaving = true }

    mutating func saveFailed() { isSaving = false }

    mutating func didSave(to url: URL) {
        savedFile = url
        isSaving = false
    }

    /// Escape and ⌘W only close: nothing is deleted unless Discard is asked for.
    static func action(for key: CapturePreviewKey, command: Bool) -> CapturePreviewAction? {
        switch key {
        case .escape: return command ? nil : .close
        case .delete: return .discard
        case .enter: return command ? nil : .edit
        case .character(let character):
            switch (character.lowercased(), command) {
            case ("c", true): return .copy
            case ("s", true): return .save
            case ("w", true): return .close
            case ("e", false): return .edit
            case ("p", false): return .pin
            case ("t", false): return .copyText
            default: return nil
            }
        }
    }
}

/// One automatic copy per capture: a newer one cancels it, and a changed clipboard is kept.
struct CaptureAutoCopy: Equatable, Sendable {
    private var pending: UUID?
    private var changeCount = 0

    /// Called when a capture is taken, before its picture is encoded.
    mutating func schedule(_ capture: UUID, changeCount: Int) {
        pending = capture
        self.changeCount = changeCount
    }

    /// True once, for the newest capture, while the clipboard is as that capture found it.
    mutating func claim(_ capture: UUID, changeCount: Int) -> Bool {
        guard pending == capture else { return false }
        pending = nil
        return changeCount == self.changeCount
    }

    mutating func cancel() { pending = nil }
}

enum CapturePreviewPlacement {
    enum Corner: String, CaseIterable, Sendable { case bottomRight, bottomLeft, topRight, topLeft }

    /// The panel's Cocoa origin in a screen's visible frame.
    static func origin(_ size: CGSize, corner: Corner, in visible: CGRect, inset: CGFloat) -> CGPoint {
        let left = visible.minX + inset, right = visible.maxX - inset - size.width
        let bottom = visible.minY + inset, top = visible.maxY - inset - size.height
        switch corner {
        case .bottomRight: return CGPoint(x: right, y: bottom)
        case .bottomLeft: return CGPoint(x: left, y: bottom)
        case .topRight: return CGPoint(x: right, y: top)
        case .topLeft: return CGPoint(x: left, y: top)
        }
    }

    /// Aspect-fit inside `box` and never larger than the picture's own point size.
    static func thumbnail(pixels: CGSize, scale: CGFloat, in box: CGSize) -> CGSize {
        let points = CGSize(width: pixels.width / max(scale, 0.1), height: pixels.height / max(scale, 0.1))
        guard points.width > 0, points.height > 0 else { return .zero }
        let fit = min(1, box.width / points.width, box.height / points.height)
        return CGSize(width: (points.width * fit).rounded(), height: (points.height * fit).rounded())
    }
}

/// A pinned capture's window maths: where a new pin opens and how the keys move it.
enum CapturePinGeometry {
    static let minimumSize = CGSize(width: 90, height: 60)
    static let opacities = [1.0, 0.85, 0.7, 0.5]
    static let nudge: CGFloat = 1
    static let fastNudge: CGFloat = 12
    /// A pin never opens larger than this share of the screen.
    static let screenFraction: CGFloat = 0.6

    static func size(pixels: CGSize, scale: CGFloat, in visible: CGRect) -> CGSize {
        let points = CGSize(width: pixels.width / max(scale, 0.1), height: pixels.height / max(scale, 0.1))
        guard points.width > 0, points.height > 0 else { return minimumSize }
        let fit = min(1, visible.width * screenFraction / points.width, visible.height * screenFraction / points.height)
        let grow = max(1, minimumSize.width / (points.width * fit), minimumSize.height / (points.height * fit))
        return CGSize(width: (points.width * fit * grow).rounded(), height: (points.height * fit * grow).rounded())
    }

    /// Each pin opens one step down and right of the last, wrapping before it leaves the screen.
    static func origin(index: Int, size: CGSize, in visible: CGRect, step: CGFloat) -> CGPoint {
        let room = max(1, Int(min(visible.width - size.width, visible.height - size.height) / max(step, 1)))
        let offset = CGFloat(index % room) * step
        return CGPoint(
            x: visible.midX - size.width / 2 + offset, y: visible.midY - size.height / 2 - offset)
    }
}
