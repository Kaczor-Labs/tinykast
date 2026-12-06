// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's selection controller: a panel per display, frozen first.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What the selection panels draw from: the pure selection and the frozen pixels behind it.
@MainActor
@Observable
final class CaptureSelectionSession {
    var selection: CaptureSelection
    /// The value C just copied, shown under the loupe for a moment.
    var echo: String?
    @ObservationIgnored let frozen: [ScreenshotFrozenDisplay]
    @ObservationIgnored let format: ColorPickerFormat
    @ObservationIgnored let bareHex: Bool
    @ObservationIgnored var apply: @MainActor (CaptureSelection.Effect) -> Void = { _ in }

    init(_ setup: CaptureSelectionSetup) {
        selection = setup.selection
        frozen = setup.frozen
        format = setup.format
        bareHex = setup.bareHex
    }

    func value(of color: ColorValue) -> String { format.string(for: color, bareHex: bareHex) }
}

/// The one selection surface: a panel over each frozen display; it answers once, then leaves.
@MainActor
final class CaptureSelectionSurface {
    /// Trackpad scrolling arrives in many small steps; this much of it is one zoom step.
    private static let scrollStep: CGFloat = 12

    private let session: CaptureSelectionSession
    private let copyColor: @MainActor (CGPoint) -> String?
    private let zoomChanged: @MainActor (Int) -> Void
    private var panels: [CaptureSelectionPanel] = []
    private var completion: (@MainActor (CaptureSelection.Outcome?, Bool) -> Void)?
    private var changedTool = false
    private var scrolled: CGFloat = 0
    private var echo: Task<Void, Never>?

    init(
        setup: CaptureSelectionSetup, copyColor: @escaping @MainActor (CGPoint) -> String?,
        completion: @escaping @MainActor (CaptureSelection.Outcome?, Bool) -> Void
    ) {
        session = CaptureSelectionSession(setup)
        self.copyColor = copyColor
        zoomChanged = setup.zoomChanged
        self.completion = completion
        session.apply = { [weak self] in self?.apply($0) }
        panels = setup.frozen.map { display in
            let panel = CaptureSelectionPanel(frame: CaptureWindows.cocoa(display.frame))
            panel.onEvent = { [weak self] in self?.handle($0) ?? false }
            panel.contentView = CaptureHostingView(
                rootView: CaptureSelectionView(session: session, display: display)
                    // Chrome over foreign pixels takes the dark branch the tokens were tuned on.
                    .environment(\.colorScheme, .dark)
                    .motionScope())
            return panel
        }
        panels.forEach { $0.orderFrontRegardless() }
        let cursor = NSEvent.mouseLocation
        (panels.first { $0.frame.contains(cursor) } ?? panels.first)?.makeKey()
        session.selection.pointerMoved(to: CGEvent(source: nil)?.location)
    }

    func finish(_ outcome: CaptureSelection.Outcome?) {
        guard let completion else { return }
        self.completion = nil
        echo?.cancel()
        panels.forEach { $0.orderOut(nil) }
        panels = []
        completion(outcome, changedTool)
    }

    private func apply(_ effect: CaptureSelection.Effect) {
        switch effect {
        case .none: break
        case .finish(let outcome): finish(outcome)
        case .warp(let point): CGWarpMouseCursorPosition(point)
        case .toolChanged: changedTool = true
        case .copyColor(let point):
            guard let value = copyColor(point) else { return }
            session.echo = value
            echo?.cancel()
            echo = Task { [weak session] in
                try? await Task.sleep(for: .seconds(Theme.Duration.copyFeedback))
                if !Task.isCancelled { session?.echo = nil }
            }
        }
    }

    /// True when the event was the surface's and goes no further.
    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .rightMouseDown:
            finish(nil)
            return true
        case .scrollWheel:
            scrolled += event.scrollingDeltaY
            guard abs(scrolled) >= (event.hasPreciseScrollingDeltas ? Self.scrollStep : 1) else { return true }
            let zoom = session.selection.zoom
            session.selection.scrolled(up: scrolled > 0)
            if session.selection.zoom != zoom { zoomChanged(session.selection.zoom) }
            scrolled = 0
            return true
        case .flagsChanged:
            session.selection.modifiers = Self.modifiers(event.modifierFlags)
            return false
        case .keyDown, .keyUp:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let key = Self.key(event),
                let action = CaptureSelectionKeyMap.action(
                    for: key, isDown: event.type == .keyDown, shift: flags.contains(.shift),
                    command: flags.contains(.command) || flags.contains(.control),
                    context: session.selection.keyContext)
            else { return true }
            apply(session.selection.handle(action))
            return true
        default:
            return false
        }
    }

    static func modifiers(_ flags: NSEvent.ModifierFlags) -> CaptureSelectionModifiers {
        var modifiers: CaptureSelectionModifiers = []
        if flags.contains(.shift) { modifiers.insert(.square) }
        if flags.contains(.option) { modifiers.insert(.fromCentre) }
        return modifiers
    }

    private static func key(_ event: NSEvent) -> CaptureSelectionKey? {
        switch Int(event.keyCode) {
        case kVK_Escape: .escape
        case kVK_Return, kVK_ANSI_KeypadEnter: .enter
        case kVK_Space: .space
        case kVK_LeftArrow: .left
        case kVK_RightArrow: .right
        case kVK_UpArrow: .up
        case kVK_DownArrow: .down
        default: event.charactersIgnoringModifiers?.first.map(CaptureSelectionKey.character)
        }
    }
}

/// Every event goes to the surface first, so keys need no focus and a right click cancels.
final class CaptureSelectionPanel: NSPanel, CaptureExcludedWindow {
    var onEvent: ((NSEvent) -> Bool)?

    init(frame: NSRect) {
        super.init(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(Int(CGShieldingWindowLevel()))
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        isRestorable = false
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if onEvent?(event) == true { return }
        super.sendEvent(event)
    }
}
