// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's selection controller: its key map, Space held moves a drag.

import Foundation

/// A key as the selection panel reports it, free of AppKit.
enum CaptureSelectionKey: Equatable, Sendable {
    case escape, enter, space, left, right, up, down
    case character(Character)
}

/// What a key asks of the selection surface.
enum CaptureSelectionAction: Equatable, Sendable {
    case cancel, confirm, repeatLast, toggleLoupe, copyColor
    /// Space held during a drag moves the selection instead of resizing it.
    case hold(Bool)
    /// Device pixels, so one press moves the loupe by exactly one sample.
    case nudge(dx: Int, dy: Int)
    case tool(CaptureTool)
}

enum CaptureSelectionKeyMap {
    struct Context: Equatable, Sendable {
        var isDragging = false
        var loupeVisible = false
        var tools: [CaptureTool] = CaptureTool.allCases
        var hasLastRegion = false
    }

    static let nudgeStep = 1
    static let fastNudgeStep = 10

    /// Nil leaves the key alone; a key with Command or Control held is never the surface's.
    static func action(
        for key: CaptureSelectionKey, isDown: Bool = true, shift: Bool = false, command: Bool = false,
        context: Context
    ) -> CaptureSelectionAction? {
        guard isDown else { return key == .space ? .hold(false) : nil }
        guard !command else { return nil }
        let step = shift ? fastNudgeStep : nudgeStep
        switch key {
        case .escape: return .cancel
        case .enter: return context.isDragging ? nil : .confirm
        case .space: return context.isDragging ? .hold(true) : nil
        case .left: return context.loupeVisible ? .nudge(dx: -step, dy: 0) : nil
        case .right: return context.loupeVisible ? .nudge(dx: step, dy: 0) : nil
        case .up: return context.loupeVisible ? .nudge(dx: 0, dy: -step) : nil
        case .down: return context.loupeVisible ? .nudge(dx: 0, dy: step) : nil
        case .character(let character):
            guard !context.isDragging else { return nil }
            switch character.lowercased() {
            case "r": return context.hasLastRegion ? .repeatLast : nil
            case "s": return context.tools.contains(.scrolling) ? .tool(.scrolling) : nil
            case "z": return .toggleLoupe
            case "c": return context.loupeVisible ? .copyColor : nil
            default:
                return character.wholeNumberValue.flatMap { CaptureTool.numbered($0, among: context.tools) }
                    .map(CaptureSelectionAction.tool)
            }
        }
    }
}
