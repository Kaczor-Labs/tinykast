// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's selection controller: dim, outline, size badge, guide bar.

import AppKit
import SwiftUI

/// One frozen display, dimmed outside the target, with crosshair, badge, loupe and guide.
struct CaptureSelectionView: View {
    let session: CaptureSelectionSession
    let display: ScreenshotFrozenDisplay

    var body: some View {
        let selection = session.selection
        let pointer = selection.pointer.flatMap { display.frame.contains($0) ? local($0) : nil }
        let target = target(selection.highlight)
        ZStack(alignment: .topLeading) {
            Image(decorative: display.image, scale: 1).resizable()
            if !selection.tool.picksPixel {
                Path { path in
                    path.addRect(bounds)
                    if let target { path.addRect(target) }
                }
                .fill(Theme.Colors.dialogDimming, style: FillStyle(eoFill: true))
            }
            if let target { outline(target, isWindow: isWindow(selection.highlight)) }
            if let pointer, !selection.isDragging { crosshair(pointer) }
            if let area = selection.area, let target, !target.isEmpty {
                badge(ScreenshotGeometry.badge(area, scale: display.scale), under: target)
            }
            if let pointer, selection.loupeVisible, let global = selection.pointer {
                loupe(at: pointer, global: global, zoom: selection.zoom)
            }
            if pointer != nil, !selection.isDragging {
                CaptureGuideBar(session: session)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Theme.Size.hudEdgeOffset)
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !session.selection.isDragging { session.selection.dragBegan(at: global(value.startLocation)) }
                    session.selection.modifiers = CaptureSelectionSurface.modifiers(NSEvent.modifierFlags)
                    session.selection.dragMoved(to: global(value.location))
                }
                .onEnded { value in session.apply(session.selection.dragEnded(at: global(value.location))) }
        )
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): session.selection.pointerMoved(to: global(location))
            case .ended:
                if let pointer = session.selection.pointer, display.frame.contains(pointer) {
                    session.selection.pointerMoved(to: nil)
                }
            }
        }
        .pointerStyle(.rectSelection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Capture selection", tableName: "Tinykast"))
        .accessibilityHint(
            Text("Drag to pick an area, click a window, or press Return for the whole screen.", tableName: "Tinykast")
        )
        .accessibilityAddTraits(.allowsDirectInteraction)
    }

    private var bounds: CGRect { CGRect(origin: .zero, size: display.frame.size) }

    private func local(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x - display.frame.minX, y: point.y - display.frame.minY)
    }

    private func global(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x + display.frame.minX, y: point.y + display.frame.minY)
    }

    private func isWindow(_ highlight: CaptureSelection.Highlight) -> Bool {
        if case .window = highlight { return true }
        return false
    }

    /// The highlight as a rect on this display; nil when it lies on another one.
    private func target(_ highlight: CaptureSelection.Highlight) -> CGRect? {
        let rect: CGRect
        switch highlight {
        case .area(let area), .window(let area): rect = area
        case .display(let id): return id == display.id ? bounds : nil
        case .nothing: return nil
        }
        let clipped = rect.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY).intersection(bounds)
        return clipped.isNull || clipped.isEmpty ? nil : clipped
    }

    /// The accent outside, a light hairline inside, so the edge reads on any picture.
    private func outline(_ rect: CGRect, isWindow: Bool) -> some View {
        ZStack {
            if isWindow {
                Path(rect).fill(Theme.Colors.dropTarget.opacity(CaptureMetrics.windowHighlightOpacity))
            }
            Path(rect).stroke(Theme.Colors.dropTarget, lineWidth: Theme.Size.dropHintStroke)
            Path(rect.insetBy(dx: Theme.Size.dropHintStroke / 2, dy: Theme.Size.dropHintStroke / 2))
                .stroke(Theme.Colors.textPrimary, lineWidth: Theme.Size.hairline)
        }
        .allowsHitTesting(false)
    }

    private func crosshair(_ point: CGPoint) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: point.y))
            path.addLine(to: CGPoint(x: bounds.width, y: point.y))
            path.move(to: CGPoint(x: point.x, y: 0))
            path.addLine(to: CGPoint(x: point.x, y: bounds.height))
        }
        .stroke(Theme.Colors.textPrimary.opacity(CaptureMetrics.crosshairOpacity), lineWidth: Theme.Size.hairline)
        .allowsHitTesting(false)
    }

    private func badge(_ text: String, under rect: CGRect) -> some View {
        let height = CaptureMetrics.badgeHeight
        let y = min(rect.maxY + Theme.Spacing.lg + height / 2, bounds.maxY - Theme.Spacing.sm - height / 2)
        return Text(verbatim: text)
            .font(Theme.Typography.keyCap)
            .monospacedDigit()
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, Theme.Spacing.md)
            .frame(height: height)
            .background(Theme.Colors.panelScrim)
            .background(GlassEffectView())
            .clipShape(Capsule())
            .position(x: min(max(rect.midX, Theme.Spacing.xxxl * 2), bounds.maxX - Theme.Spacing.xxxl * 2), y: y)
            .allowsHitTesting(false)
    }

    private func loupe(at point: CGPoint, global: CGPoint, zoom: Int) -> some View {
        let size = CaptureLoupeView.size
        let origin = CaptureLoupe.origin(pointer: point, size: size, in: bounds)
        let pixel = CaptureLoupe.pixel(
            at: global, in: display.frame, scale: display.scale, size: (display.image.width, display.image.height))
        let color = PixelSampler.color(in: display.image, x: pixel.x, y: pixel.y)
        return CaptureLoupeView(
            image: display.image, pixel: pixel, zoom: zoom, color: color,
            value: session.echo.map { "✓ \($0)" } ?? color.map(session.value) ?? ""
        )
        .offset(x: origin.x, y: origin.y)
        .allowsHitTesting(false)
    }
}

/// The tools with their digit keys, and the keys the picked tool answers to.
struct CaptureGuideBar: View {
    let session: CaptureSelectionSession

    var body: some View {
        let selection = session.selection
        HStack(spacing: Theme.Spacing.md) {
            if selection.tools.count > 1 {
                HStack(spacing: Theme.Spacing.xxs) {
                    ForEach(selection.tools, id: \.self) { tool in
                        CaptureEditorBarButton(
                            symbol: tool.symbol, title: tool.title, shortcut: String(tool.number),
                            isSelected: selection.tool == tool
                        ) { session.apply(session.selection.handle(.tool(tool))) }
                    }
                }
                .padding(Theme.Spacing.xs)
                .background { Capsule().fill(Color.clear).frosted(in: Capsule()) }
            }
            HStack(spacing: Theme.Spacing.lg) {
                ForEach(Self.hints(for: selection), id: \.key) { hint in
                    HStack(spacing: Theme.Spacing.xs) {
                        KeyCapChip(text: hint.key, style: .outline)
                        Text(hint.label)
                            .font(Theme.Typography.keyCap)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
            }
            .padding(.horizontal, Theme.Spacing.xl)
            .frame(height: Theme.Size.menuButton)
            .background { Capsule().fill(Color.clear).frosted(in: Capsule()) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Capture tools", tableName: "Tinykast"))
    }

    static func hints(for selection: CaptureSelection) -> [(key: String, label: String)] {
        var hints: [(String, String)] = []
        if selection.tool.picksPixel {
            hints.append(("↩", String(localized: "Pick", table: "Tinykast")))
            hints.append(("C", String(localized: "Copy and Stay", table: "Tinykast")))
            hints.append(("←→", String(localized: "Nudge", table: "Tinykast")))
        } else {
            if !selection.tool.needsArea { hints.append(("↩", String(localized: "Whole Screen", table: "Tinykast"))) }
            hints.append(("space", String(localized: "Move", table: "Tinykast")))
            if selection.lastRegion != nil { hints.append(("R", String(localized: "Last Area", table: "Tinykast"))) }
            hints.append(("Z", String(localized: "Loupe", table: "Tinykast")))
        }
        hints.append(("esc", String(localized: "Cancel", table: "Tinykast")))
        return hints
    }
}

extension CaptureTool {
    var symbol: String {
        switch self {
        case .screenshot: "camera.viewfinder"
        case .recording: "record.circle"
        case .text: "text.viewfinder"
        case .color: "eyedropper"
        case .scrolling: "scroll"
        case .code: "qrcode.viewfinder"
        }
    }

    var title: String {
        switch self {
        case .screenshot: String(localized: "Screenshot", table: "Tinykast")
        case .recording: String(localized: "Recording", table: "Tinykast")
        case .text: String(localized: "Copy Text", table: "Tinykast")
        case .color: String(localized: "Color", table: "Tinykast")
        case .scrolling: String(localized: "Scrolling Capture", table: "Tinykast")
        case .code: String(localized: "QR Code", table: "Tinykast")
        }
    }
}
