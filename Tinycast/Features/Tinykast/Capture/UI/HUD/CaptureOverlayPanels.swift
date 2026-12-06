// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's capture overlays: region outline, scrolling bar, click ring.

import AppKit
import SwiftUI

/// The outline around a region being recorded or stitched: one stroke outside, click-through.
enum CaptureOverlayPanel {
    @MainActor
    static func guide(_ rect: CGRect, _ style: CaptureRegionGuideStyle) -> CaptureHUDHandle {
        let stroke = Theme.Size.dropHintStroke
        let frame = CaptureWindows.cocoa(rect).insetBy(dx: -stroke, dy: -stroke)
        let view = Rectangle()
            .strokeBorder(
                style == .recording ? Theme.Colors.destructive : Theme.Colors.dropTarget,
                style: StrokeStyle(lineWidth: stroke, dash: [Theme.Size.dropHintDash]))
            .frame(width: frame.width, height: frame.height)
            .accessibilityHidden(true)
        let hosting = NSHostingView(rootView: view)
        hosting.setFrameSize(frame.size)
        let panel = CaptureFloatingPanel(content: hosting, level: .statusBar)
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        return CaptureHUDHandle { panel.orderOut(nil) }
    }
}

/// The bar under a region being stitched: how tall the picture is, and how to end it.
enum ScrollingCapturePanel {
    @MainActor
    static func open(_ model: ScrollingCaptureModel, region: CGRect) -> CaptureHUDHandle {
        let panel = CaptureFloatingPanel(
            content: CaptureFloatingPanel.hosting(ScrollingCaptureView(model: model)), takesKey: true,
            level: .statusBar)
        panel.title = String(localized: "Scrolling Capture", table: "Tinykast")
        panel.onKeyDown = { [weak model] event in
            if event.isReturn { model?.done() } else if event.isEscape { model?.cancel() } else { return false }
            return true
        }
        let target = CaptureWindows.cocoa(region)
        let visible = NSScreen.screens.first { $0.frame.intersects(target) }?.visibleFrame ?? target
        panel.setFrameOrigin(origin(panel.frame.size, beside: target, in: visible))
        panel.orderFrontRegardless()
        panel.makeKey()
        return CaptureHUDHandle { panel.orderOut(nil) }
    }

    /// Under the region, else over it, else inside its lower edge: never stitched in twice.
    static func origin(_ size: CGSize, beside region: CGRect, in visible: CGRect) -> CGPoint {
        let gap = Theme.Spacing.xl
        let x = min(max(region.midX - size.width / 2, visible.minX + gap), visible.maxX - gap - size.width)
        if region.minY - gap - size.height >= visible.minY { return CGPoint(x: x, y: region.minY - gap - size.height) }
        if region.maxY + gap + size.height <= visible.maxY { return CGPoint(x: x, y: region.maxY + gap) }
        return CGPoint(x: x, y: region.minY + gap)
    }
}

struct ScrollingCaptureView: View {
    let model: ScrollingCaptureModel

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            Image(systemName: model.isFinishing ? "progress.indicator" : "scroll")
                .font(Theme.Typography.menuIcon)
                .foregroundStyle(Theme.Colors.progress)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, isActive: model.isFinishing)
                .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
            Text(
                model.height > 0
                    ? String(localized: "Scroll down · \(model.height) px", table: "Tinykast")
                    : String(localized: "Scroll down to capture", table: "Tinykast")
            )
            .font(Theme.Typography.bar)
            .monospacedDigit()
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            Button {
                model.done()
            } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Text("Done", tableName: "Tinykast")
                    KeyCapChip(text: "↩", style: .outline)
                }
            }
            .buttonStyle(.modalAction(.primary, fillsWidth: false))
            Button {
                model.cancel()
            } label: {
                HStack(spacing: Theme.Spacing.xs) {
                    Text("Cancel", tableName: "Tinykast")
                    KeyCapChip(text: "esc", style: .outline)
                }
            }
            .buttonStyle(.modalAction(.cancel, fillsWidth: false))
        }
        .disabled(model.isFinishing)
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.md)
        .fixedSize()
        .captureChrome(Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Scrolling Capture", tableName: "Tinykast"))
    }
}

/// The ring a click leaves while recording; it belongs in the picture, so it is not chrome.
final class CaptureClickRingPanel: NSPanel {
    @MainActor
    static func open(at point: CGPoint) -> CaptureHUDHandle {
        let frame = ClickRing.frame(around: point)
        let panel = CaptureClickRingPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: ClickRingView(start: Date()).frame(width: frame.width, height: frame.height))
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
        return CaptureHUDHandle { panel.orderOut(nil) }
    }

    override var canBecomeKey: Bool { false }
}

struct ClickRingView: View {
    let start: Date

    var body: some View {
        TimelineView(.animation) { timeline in
            let progress = timeline.date.timeIntervalSince(start) / ClickRing.duration
            let diameter = ClickRing.diameter(progress: progress)
            Circle()
                .strokeBorder(Theme.Colors.dropTarget, lineWidth: ClickRing.lineWidth)
                .frame(width: diameter, height: diameter)
                .opacity(ClickRing.opacity(progress: progress))
        }
        .accessibilityHidden(true)
    }
}
