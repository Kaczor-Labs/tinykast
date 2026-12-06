// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's editor view: the numbered tool rail, the style and crop bars.

import SwiftUI

/// The tools in rail order; each one's number key is in its hover label.
struct CaptureEditorRail: View {
    let session: CaptureEditorSession

    var body: some View {
        VStack(spacing: Theme.Spacing.xxs) {
            ForEach(AnnotationTool.allCases, id: \.self) { tool in
                CaptureEditorBarButton(
                    symbol: tool.symbol, title: tool.title, shortcut: String(tool.number),
                    isSelected: session.document.tool == tool, tooltipAlignment: .leading
                ) { session.perform(.tool(tool)) }
            }
        }
        .padding(Theme.Spacing.xs)
        .background { Capsule().fill(Color.clear).frosted(in: Capsule()) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Tools", tableName: "Tinykast"))
    }
}

/// What the picked tool or selected mark can change; while cropping, the crop's two ways out.
struct CaptureEditorStyleBar: View {
    let session: CaptureEditorSession

    var body: some View {
        let document = session.document
        let subject = document.selected?.tool ?? document.tool
        HStack(spacing: Theme.Spacing.md) {
            if document.isCropping {
                Button { session.perform(.leaveCrop) } label: { Text("Cancel", tableName: "Tinykast") }
                    .buttonStyle(.modalAction(.cancel, fillsWidth: false))
                Button { session.perform(.applyCrop) } label: { Text("Apply Crop", tableName: "Tinykast") }
                    .buttonStyle(.modalAction(.primary, fillsWidth: false))
                    .tooltip(keyCaps: ["↩"])
            }
            if subject == .pixelate {
                group {
                    ForEach(AnnotationBlurStyle.allCases, id: \.self) { style in
                        CaptureEditorBarButton(
                            symbol: style.symbol, title: style.title, shortcut: nil,
                            isSelected: document.blurStyle == style
                        ) { session.document.pick(blur: style) }
                    }
                }
            }
            if subject.usesColor {
                group {
                    ForEach(AnnotationColor.allCases, id: \.self) { color in
                        CaptureEditorBarButton(title: color.title, shortcut: nil, isSelected: document.color == color) {
                            session.document.pick(color)
                        } glyph: {
                            Circle().fill(Color(cgColor: color.cgColor()))
                        }
                    }
                }
            }
            if subject.usesStroke {
                group {
                    ForEach(AnnotationStroke.allCases, id: \.self) { stroke in
                        CaptureEditorBarButton(title: stroke.title, shortcut: nil, isSelected: document.stroke == stroke) {
                            session.document.pick(stroke)
                        } glyph: {
                            Capsule().fill(Theme.Colors.textPrimary).frame(height: stroke.width)
                        }
                    }
                }
            }
            if subject == .text { group { textSize(document.textSize) } }
        }
    }

    /// Smaller and larger step through the size presets, with the size in points between them.
    @ViewBuilder
    private func textSize(_ size: Int) -> some View {
        let smaller = AnnotationTextSize.stepped(from: size, up: false)
        let larger = AnnotationTextSize.stepped(from: size, up: true)
        CaptureEditorBarButton(
            symbol: "textformat.size.smaller", title: String(localized: "Smaller Text", table: "Tinykast"),
            shortcut: nil, isSelected: false
        ) { session.document.pick(textSize: smaller ?? size) }
        .disabled(smaller == nil)
        Text(size, format: .number)
            .font(Theme.Typography.rowTrailing)
            .monospacedDigit()
            .accessibilityLabel(Text("Text size", tableName: "Tinykast"))
            .accessibilityValue(Text(size, format: .number))
        CaptureEditorBarButton(
            symbol: "textformat.size.larger", title: String(localized: "Larger Text", table: "Tinykast"),
            shortcut: nil, isSelected: false
        ) { session.document.pick(textSize: larger ?? size) }
        .disabled(larger == nil)
    }

    /// Behind the buttons, not around them: glass clips content, and hover labels draw outside.
    private func group<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: Theme.Spacing.xxs) { content() }
            .padding(Theme.Spacing.xs)
            .background { Capsule().fill(Color.clear).frosted(in: Capsule()) }
    }
}

private extension AnnotationTool {
    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .pixelate: "checkerboard.rectangle"
        case .crop: "crop"
        case .text: "textformat"
        case .rectangle: "rectangle"
        case .highlight: "highlighter"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .counter: "1.circle"
        }
    }

    var title: String {
        switch self {
        case .select: String(localized: "Select", table: "Tinykast")
        case .arrow: String(localized: "Arrow", table: "Tinykast")
        case .pixelate: String(localized: "Blur", table: "Tinykast")
        case .crop: String(localized: "Crop", table: "Tinykast")
        case .text: String(localized: "Text", table: "Tinykast")
        case .rectangle: String(localized: "Rectangle", table: "Tinykast")
        case .highlight: String(localized: "Highlighter", table: "Tinykast")
        case .ellipse: String(localized: "Ellipse", table: "Tinykast")
        case .line: String(localized: "Line", table: "Tinykast")
        case .counter: String(localized: "Numbered Step", table: "Tinykast")
        }
    }
}

private extension AnnotationBlurStyle {
    var symbol: String {
        switch self {
        case .pixelate: "checkerboard.rectangle"
        case .blur: "drop"
        }
    }

    var title: String {
        switch self {
        case .pixelate: String(localized: "Pixelate", table: "Tinykast")
        case .blur: String(localized: "Soft Blur", table: "Tinykast")
        }
    }
}

private extension AnnotationStroke {
    var title: String {
        switch self {
        case .small: String(localized: "Thin", table: "Tinykast")
        case .medium: String(localized: "Medium", table: "Tinykast")
        case .large: String(localized: "Thick", table: "Tinykast")
        }
    }
}

private extension AnnotationColor {
    var title: String {
        switch self {
        case .red: String(localized: "Red", table: "Tinykast")
        case .orange: String(localized: "Orange", table: "Tinykast")
        case .yellow: String(localized: "Yellow", table: "Tinykast")
        case .green: String(localized: "Green", table: "Tinykast")
        case .blue: String(localized: "Blue", table: "Tinykast")
        case .purple: String(localized: "Purple", table: "Tinykast")
        case .black: String(localized: "Black", table: "Tinykast")
        case .white: String(localized: "White", table: "Tinykast")
        }
    }
}
