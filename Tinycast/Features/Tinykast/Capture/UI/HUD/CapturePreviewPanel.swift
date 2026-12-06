// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint ec6a9623's quick preview: a draggable thumbnail over an action strip.

import AppKit
import SwiftUI

/// The floating preview of a finished capture, in a corner of the screen it was taken on.
enum CapturePreviewPanel {
    @MainActor
    static func open(_ model: CapturePreviewModel, corner: CapturePreviewPlacement.Corner) -> CaptureHUDHandle {
        let panel = CaptureFloatingPanel(
            content: CaptureFloatingPanel.hosting(CapturePreviewView(model: model)), takesKey: true)
        panel.title = String(localized: "Capture Preview", table: "Tinykast")
        panel.onKeyDown = { [weak model] event in
            guard let model, let key = key(event),
                let action = CapturePreview.action(for: key, command: event.hasCommand),
                model.preview.isEnabled(action)
            else { return false }
            model.perform(action)
            return true
        }
        if let visible = (NSScreen.underCursor ?? .primary)?.visibleFrame {
            panel.setFrameOrigin(
                CapturePreviewPlacement.origin(
                    panel.frame.size, corner: corner, in: visible, inset: CaptureMetrics.screenInset))
        }
        panel.fadeIn(duration: Theme.Duration.enter) { panel.orderFrontRegardless() }
        // The handle lets go as it closes, so the fade itself keeps the panel until it is over.
        return CaptureHUDHandle { panel.fadeOut(duration: Theme.Duration.exit) { withExtendedLifetime(panel) {} } }
    }

    @MainActor
    private static func key(_ event: NSEvent) -> CapturePreviewKey? {
        if event.isEscape { return .escape }
        if event.isReturn { return .enter }
        if event.isDelete { return .delete }
        return event.charactersIgnoringModifiers?.first.map(CapturePreviewKey.character)
    }
}

struct CapturePreviewView: View {
    let model: CapturePreviewModel

    var body: some View {
        let preview = model.preview
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.menuPanel, style: .continuous)
        VStack(spacing: Theme.Spacing.md) {
            thumbnail
            if let caption = preview.caption {
                Text(verbatim: caption)
                    .font(Theme.Typography.keyCap)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: CaptureMetrics.previewThumbnail.width)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: Theme.Spacing.xxs) {
                ForEach(preview.actions, id: \.self) { action in
                    CaptureEditorBarButton(
                        title: action.title(preview), shortcut: action.shortcut, isSelected: false
                    ) {
                        model.perform(action)
                    } glyph: {
                        SymbolImage(name: action.symbol(preview), size: Theme.Size.noteGlyph, monochrome: true)
                            .foregroundStyle(action == .discard ? Theme.Colors.destructive : Color.primary)
                    }
                    .disabled(!preview.isEnabled(action))
                    .opacity(preview.isEnabled(action) ? 1 : CaptureMetrics.disabledOpacity)
                }
            }
        }
        .padding(Theme.Spacing.lg)
        .captureChrome(shape)
        .overlay(alignment: .topTrailing) {
            CaptureEditorBarButton(
                symbol: "xmark", title: String(localized: "Close", table: "Tinykast"), shortcut: "esc",
                isSelected: false, tooltipEdge: .bottom, tooltipAlignment: .trailing
            ) { model.perform(.close) }
            .padding(Theme.Spacing.xs)
        }
        .onHover { model.onHover($0) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Capture Preview", tableName: "Tinykast"))
    }

    @ViewBuilder
    private var thumbnail: some View {
        let box = CaptureMetrics.previewThumbnail
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous)
        ZStack {
            if let image = model.image {
                let size = CapturePreviewPlacement.thumbnail(
                    pixels: CGSize(width: image.width, height: image.height), scale: model.scale, in: box)
                Image(decorative: image, scale: model.scale)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(Theme.Colors.cardStroke, lineWidth: Theme.Size.hairline) }
            } else {
                SymbolImage(name: "film", size: Theme.Size.rowIcon, monochrome: true)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
        }
        .frame(width: box.width, height: box.height)
        .contentShape(Rectangle())
        .onDrag {
            guard let file = model.dragFile?(), let provider = NSItemProvider(contentsOf: file) else {
                return NSItemProvider()
            }
            return provider
        }
        .tooltip(String(localized: "Drag the capture into another app.", table: "Tinykast"), edge: .bottom)
        .accessibilityLabel(Text("Capture thumbnail", tableName: "Tinykast"))
    }
}

extension CapturePreviewAction {
    func title(_ preview: CapturePreview) -> String {
        switch self {
        case .copy:
            if preview.copied {
                String(localized: "Copy Again", table: "Tinykast")
            } else {
                String(localized: "Copy", table: "Tinykast")
            }
        case .save:
            if preview.savedFile == nil {
                String(localized: "Save", table: "Tinykast")
            } else {
                String(localized: "Saved", table: "Tinykast")
            }
        case .reveal: String(localized: "Show in Finder", table: "Tinykast")
        case .edit: String(localized: "Edit", table: "Tinykast")
        case .pin: String(localized: "Pin", table: "Tinykast")
        case .copyText: String(localized: "Copy Text", table: "Tinykast")
        case .discard: String(localized: "Discard", table: "Tinykast")
        case .close: String(localized: "Close", table: "Tinykast")
        }
    }

    func symbol(_ preview: CapturePreview) -> String {
        switch self {
        case .copy: preview.copied ? "checkmark.circle" : "doc.on.doc"
        case .save: preview.savedFile == nil ? "square.and.arrow.down" : "checkmark.circle"
        case .reveal: "folder"
        case .edit: "pencil.tip.crop.circle"
        case .pin: "pin"
        case .copyText: "text.viewfinder"
        case .discard: "trash"
        case .close: "xmark"
        }
    }

    var shortcut: String? {
        switch self {
        case .copy: "⌘C"
        case .save: "⌘S"
        case .edit: "E"
        case .pin: "P"
        case .copyText: "T"
        case .discard: "⌫"
        case .close: "esc"
        case .reveal: nil
        }
    }
}
