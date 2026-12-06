// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's editor view: actions on top, tool rail beside, style below.

import SwiftUI

/// The ways out on top, tools beside the capture, the picked tool's style below.
struct CaptureEditorView: View {
    let session: CaptureEditorSession
    let canvasSize: CGSize

    var body: some View {
        VStack(spacing: Theme.Spacing.md) {
            CaptureEditorActions(session: session)
            HStack(spacing: Theme.Spacing.md) {
                CaptureEditorRail(session: session)
                CaptureEditorCanvas(session: session, area: canvasSize)
            }
            CaptureEditorStyleBar(session: session)
                .frame(height: Theme.Size.menuButton)
        }
        .padding(Theme.Spacing.xl)
        .frame(minWidth: Theme.Size.panelWidth)
        .background(WindowDragBackground())
        .background(Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.dialog, style: .continuous))
    }
}

private struct CaptureEditorActions: View {
    let session: CaptureEditorSession

    var body: some View {
        let document = session.document
        HStack(spacing: Theme.Spacing.md) {
            CaptureEditorBarButton(
                symbol: "arrow.uturn.backward", title: String(localized: "Undo", table: "Tinykast"),
                shortcut: "⌘Z", isSelected: false, tooltipEdge: .bottom
            ) { session.perform(.undo) }
            .disabled(!document.canUndo)
            CaptureEditorBarButton(
                symbol: "arrow.uturn.forward", title: String(localized: "Redo", table: "Tinykast"),
                shortcut: "⇧⌘Z", isSelected: false, tooltipEdge: .bottom
            ) { session.perform(.redo) }
            .disabled(!document.canRedo)
            Spacer(minLength: Theme.Spacing.md)
            CaptureEditorDragChip(session: session)
            Button { session.perform(.discard) } label: { Text("Discard", tableName: "Tinykast") }
                .buttonStyle(.modalAction(.cancel, fillsWidth: false))
                .tooltip("⌘⌫", edge: .bottom)
            Button { session.perform(.save) } label: { Text("Save", tableName: "Tinykast") }
                .buttonStyle(.modalAction(.standard, fillsWidth: false))
                .tooltip("⌘S", edge: .bottom)
            Button { session.perform(.copy) } label: { Text("Copy", tableName: "Tinykast") }
                .buttonStyle(.modalAction(.primary, fillsWidth: false))
                .tooltip("⌘C", edge: .bottom)
        }
    }
}

/// Shaped like the buttons beside it, but a drag source: a click does nothing.
private struct CaptureEditorDragChip: View {
    let session: CaptureEditorSession
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: metrics.spacing.xs) {
            SymbolImage(name: "arrow.up.doc", size: Theme.Size.noteGlyph, monochrome: true)
            Text("Drag", tableName: "Tinykast")
        }
        .font(metrics.typography.rowTrailing)
        .padding(.horizontal, metrics.spacing.xl)
        .frame(height: metrics.size.dialogButtonHeight)
        .background(Capsule().fill(Theme.Colors.controlSurface))
        .contentShape(Capsule())
        .onDrag {
            let provider = CaptureEditorExport.provider(session.document, in: session.dragFolder)
            session.document.markExported()
            return provider
        }
        .tooltip(String(localized: "Drag the image into another app.", table: "Tinykast"), edge: .bottom)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Drag image", tableName: "Tinykast"))
        .accessibilityHint(Text("Drag the image into another app.", tableName: "Tinykast"))
    }
}

/// A square glyph button with its name and shortcut in the hover label.
struct CaptureEditorBarButton<Glyph: View>: View {
    let title: String
    let shortcut: String?
    let isSelected: Bool
    /// `.bottom` for a button in the window's top row, where a label above it would be clipped.
    var tooltipEdge = VerticalEdge.top
    var tooltipAlignment = HorizontalAlignment.center
    let action: () -> Void
    @ViewBuilder let glyph: Glyph

    var body: some View {
        BarButton(isSelected: isSelected, isCompact: true, action: action) {
            glyph.frame(width: Theme.Size.noteGlyph, height: Theme.Size.noteGlyph)
        }
        .focusable(false)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .tooltip(shortcut.map { "\(title)  \($0)" } ?? title, alignment: tooltipAlignment, edge: tooltipEdge)
    }
}

extension CaptureEditorBarButton where Glyph == SymbolImage {
    init(
        symbol: String, title: String, shortcut: String?, isSelected: Bool, tooltipEdge: VerticalEdge = .top,
        tooltipAlignment: HorizontalAlignment = .center, action: @escaping () -> Void
    ) {
        self.init(
            title: title, shortcut: shortcut, isSelected: isSelected, tooltipEdge: tooltipEdge,
            tooltipAlignment: tooltipAlignment, action: action
        ) {
            SymbolImage(name: symbol, size: Theme.Size.noteGlyph, monochrome: true)
        }
    }
}
