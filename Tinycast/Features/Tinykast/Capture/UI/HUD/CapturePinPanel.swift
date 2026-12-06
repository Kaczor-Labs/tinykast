// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's pinned screenshot: a borderless picture that keeps its aspect.

import AppKit
import Carbon.HIToolbox
import SwiftUI

/// What a pin's strip changes about its own window.
@MainActor
@Observable
final class CapturePinState {
    var opacityIndex = 0
    @ObservationIgnored var setOpacity: @MainActor (Double) -> Void = { _ in }
    @ObservationIgnored var passClicks: @MainActor () -> Void = {}

    func cycleOpacity() {
        opacityIndex = (opacityIndex + 1) % CapturePinGeometry.opacities.count
        setOpacity(CapturePinGeometry.opacities[opacityIndex])
    }
}

/// A pinned capture: content, not chrome, so later captures show it like any other window.
final class CapturePinPanel: NSPanel {
    private let actions: CapturePinActions

    @MainActor
    static func open(_ image: CGImage, scale: CGFloat, index: Int, actions: CapturePinActions) -> CaptureHUDHandle {
        let visible = (NSScreen.underCursor ?? .primary)?.visibleFrame ?? NSRect(origin: .zero, size: Theme.Size.settingsWindow)
        let size = CapturePinGeometry.size(
            pixels: CGSize(width: image.width, height: image.height), scale: scale, in: visible)
        let state = CapturePinState()
        let panel = CapturePinPanel(size: size, actions: actions)
        state.setOpacity = { [weak panel] in panel?.alphaValue = $0 }
        state.passClicks = { [weak panel] in panel?.ignoresMouseEvents = true }
        panel.contentView = CaptureHostingView(
            rootView: CapturePinView(image: image, scale: scale, state: state, actions: actions).motionScope())
        panel.setFrame(
            NSRect(
                origin: CapturePinGeometry.origin(
                    index: index, size: size, in: visible, step: CaptureMetrics.pinCascade),
                size: size),
            display: false)
        panel.orderFrontRegardless()
        return CaptureHUDHandle { panel.orderOut(nil) }
    }

    private init(size: CGSize, actions: CapturePinActions) {
        self.actions = actions
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        animationBehavior = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        isRestorable = false
        isMovableByWindowBackground = true
        contentAspectRatio = size
        contentMinSize = CapturePinGeometry.minimumSize
        title = String(localized: "Pinned Screenshot", table: "Tinykast")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        super.sendEvent(event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        let step = event.hasShift ? CapturePinGeometry.fastNudge : CapturePinGeometry.nudge
        switch Int(event.keyCode) {
        case kVK_Escape: actions.close()
        case kVK_ANSI_W where event.hasCommand: actions.close()
        case kVK_ANSI_C where event.hasCommand: actions.copy()
        case kVK_ANSI_S where event.hasCommand: actions.saveAs()
        case kVK_LeftArrow: setFrameOrigin(NSPoint(x: frame.minX - step, y: frame.minY))
        case kVK_RightArrow: setFrameOrigin(NSPoint(x: frame.minX + step, y: frame.minY))
        case kVK_UpArrow: setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY + step))
        case kVK_DownArrow: setFrameOrigin(NSPoint(x: frame.minX, y: frame.minY - step))
        default: return false
        }
        return true
    }
}

struct CapturePinView: View {
    let image: CGImage
    let scale: CGFloat
    let state: CapturePinState
    let actions: CapturePinActions
    @State private var hovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous)
        Image(decorative: image, scale: scale)
            .resizable()
            .interpolation(.high)
            .background(WindowDragBackground())
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.Colors.cardStroke, lineWidth: Theme.Size.hairline) }
            .overlay(alignment: .top) {
                if hovered {
                    strip
                        .padding(Theme.Spacing.sm)
                        .transition(.opacity)
                }
            }
            .onHover { inside in
                withAnimation(.easeOut(duration: Theme.Duration.hover)) { hovered = inside }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Pinned Screenshot", tableName: "Tinykast"))
    }

    private var strip: some View {
        HStack(spacing: Theme.Spacing.xxs) {
            button("doc.on.doc", String(localized: "Copy", table: "Tinykast"), "⌘C", actions.copy)
            button("square.and.arrow.down", String(localized: "Save As…", table: "Tinykast"), "⌘S", actions.saveAs)
            button(
                "circle.lefthalf.filled", String(localized: "Change Opacity", table: "Tinykast"), nil,
                state.cycleOpacity)
            button(
                "cursorarrow.rays",
                String(localized: "Let Clicks Through (Close All Pins brings it back)", table: "Tinykast"), nil,
                state.passClicks)
            button("xmark", String(localized: "Close", table: "Tinykast"), "esc", actions.close)
            button("xmark.circle", String(localized: "Close All Pins", table: "Tinykast"), nil, actions.closeAll)
        }
        .padding(Theme.Spacing.xxs)
        .captureChrome(Capsule())
        // A strip over someone's picture takes the dark branch, the one the tokens were tuned on.
        .environment(\.colorScheme, .dark)
    }

    private func button(
        _ symbol: String, _ title: String, _ shortcut: String?, _ action: @escaping @MainActor () -> Void
    ) -> some View {
        CaptureEditorBarButton(
            symbol: symbol, title: title, shortcut: shortcut, isSelected: false, tooltipEdge: .bottom, action: action)
    }
}
