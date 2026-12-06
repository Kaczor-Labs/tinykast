// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's selection controller: one surface for every tool and key.

import CoreGraphics
import Foundation

/// The selection surface's whole behaviour, in Quartz global points, with no window or event in it.
struct CaptureSelection: Sendable {
    struct Screen: Equatable, Sendable {
        let id: UInt32
        let frame: CGRect
        let scale: CGFloat
    }

    enum Outcome: Equatable, Sendable {
        case request(CaptureTool, ScreenshotRequest)
        case pixel(CGPoint)
    }

    enum Effect: Equatable, Sendable {
        case none
        /// Nil is a cancel.
        case finish(Outcome?)
        /// Copy the colour under this point and keep the surface up.
        case copyColor(CGPoint)
        /// The pointer itself moves, so the loupe and a later click agree.
        case warp(CGPoint)
        case toolChanged
    }

    /// What a release would capture right now.
    enum Highlight: Equatable, Sendable {
        case area(CGRect)
        case window(CGRect)
        case display(UInt32)
        case nothing
    }

    let screens: [Screen]
    let tools: [CaptureTool]
    /// Pickable windows, front to back.
    let windows: [ScreenshotWindow]
    let stills: Set<UInt32>
    let lastRegion: CGRect?
    private(set) var tool: CaptureTool
    private(set) var pointer: CGPoint?
    private(set) var drag: CaptureSelectionDrag?
    private(set) var isHolding = false
    private(set) var loupeVisible: Bool
    private(set) var zoom: Int
    var modifiers: CaptureSelectionModifiers = []
    private var dragScreen: Screen?

    init(
        screens: [Screen], tools: [CaptureTool], tool: CaptureTool, windows: [ScreenshotWindow] = [],
        stills: Set<UInt32> = [], lastRegion: CGRect? = nil, loupeVisible: Bool = false,
        zoom: Int = CaptureLoupe.standardZoom
    ) {
        self.screens = screens
        self.tools = tools
        self.tool = tool
        self.windows = windows
        self.stills = stills
        self.lastRegion = lastRegion.flatMap { region in screens.contains { $0.frame.contains(region) } ? region : nil }
        self.loupeVisible = loupeVisible || tool.picksPixel
        self.zoom = zoom
    }

    var isDragging: Bool { drag != nil }

    var keyContext: CaptureSelectionKeyMap.Context {
        .init(isDragging: isDragging, loupeVisible: loupeVisible, tools: tools, hasLastRegion: lastRegion != nil)
    }

    func screen(at point: CGPoint) -> Screen? { screens.first { $0.frame.contains(point) } ?? screens.first }

    /// The drag in hand as a rect on its display, squared, centred and snapped as captured.
    var area: CGRect? {
        guard let drag, let screen = dragScreen, !drag.isClick, !tool.picksPixel else { return nil }
        let rect = drag.rect(modifiers, in: screen.frame)
        return tool == .recording ? ScreenshotGeometry.evenPixelRect(rect, in: screen.frame, scale: screen.scale) : rect
    }

    var highlight: Highlight {
        if tool.picksPixel { return .nothing }
        if let area { return .area(area) }
        guard !tool.needsArea, let pointer, let screen = screen(at: pointer) else { return .nothing }
        guard let window = ScreenshotExclusion.window(at: pointer, in: windows) else {
            return tool == .recording ? .nothing : .display(screen.id)
        }
        return stills.contains(window.id) ? .window(window.frame) : .nothing
    }

    mutating func pointerMoved(to point: CGPoint?) { pointer = point }

    mutating func dragBegan(at point: CGPoint) {
        pointer = point
        dragScreen = screen(at: point)
        drag = CaptureSelectionDrag(at: point)
    }

    mutating func dragMoved(to point: CGPoint) {
        pointer = point
        guard let screen = dragScreen else { return }
        drag?.update(to: point, moving: isHolding, in: screen.frame)
    }

    mutating func dragEnded(at point: CGPoint) -> Effect {
        dragMoved(to: point)
        let (ended, screen, picked) = (drag, dragScreen, area)
        drag = nil
        dragScreen = nil
        isHolding = false
        guard let ended, let screen else { return .none }
        if tool.picksPixel { return .finish(.pixel(point)) }
        if let picked {
            return ScreenshotRequest.isValid(rect: picked) ? .finish(.request(tool, .rect(picked))) : .none
        }
        guard ended.isClick, !tool.needsArea else { return .none }
        let request = ScreenshotRequest.click(at: point, windows: windows, stills: stills, display: screen.id)
        if tool == .recording, case .display = request { return .none }
        return request.map { .finish(.request(tool, $0)) } ?? .none
    }

    mutating func scrolled(up: Bool) {
        guard loupeVisible else { return }
        zoom = CaptureLoupe.stepped(zoom, up: up)
    }

    mutating func handle(_ action: CaptureSelectionAction) -> Effect {
        switch action {
        case .cancel: return .finish(nil)
        case .confirm:
            guard let pointer, let screen = screen(at: pointer) else { return .none }
            if tool.picksPixel { return .finish(.pixel(pointer)) }
            return tool.needsArea ? .none : .finish(.request(tool, .display(screen.id)))
        case .hold(let held):
            isHolding = held && isDragging
            return .none
        case .repeatLast:
            guard let lastRegion, !tool.picksPixel else { return .none }
            return .finish(.request(tool, .rect(lastRegion)))
        case .toggleLoupe:
            loupeVisible.toggle()
            return .none
        case .copyColor:
            guard loupeVisible, let pointer else { return .none }
            return .copyColor(pointer)
        case .nudge(let dx, let dy):
            guard let pointer, let screen = screen(at: pointer) else { return .none }
            let moved = CaptureLoupe.nudged(pointer, dx: dx, dy: dy, scale: screen.scale)
            let kept = CGPoint(
                x: min(max(moved.x, screen.frame.minX), screen.frame.maxX - 1 / screen.scale),
                y: min(max(moved.y, screen.frame.minY), screen.frame.maxY - 1 / screen.scale))
            self.pointer = kept
            return .warp(kept)
        case .tool(let picked):
            guard tools.contains(picked), picked != tool else { return .none }
            tool = picked
            drag = nil
            dragScreen = nil
            if picked.picksPixel { loupeVisible = true }
            return .toolChanged
        }
    }
}
