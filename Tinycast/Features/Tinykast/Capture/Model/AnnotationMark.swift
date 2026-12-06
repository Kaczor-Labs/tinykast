// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's annotation model: tools, palette, strokes, numbered steps.

import CoreGraphics
import Foundation

/// The editor's tools in rail order, which is also the order of the number keys.
enum AnnotationTool: String, CaseIterable, Sendable {
    case select, arrow, pixelate, crop, text, rectangle, highlight, ellipse, line, counter

    /// Tools that make a mark by dragging a rectangle; such a mark resizes by its eight handles.
    var dragsRect: Bool {
        switch self {
        case .rectangle, .ellipse, .highlight, .pixelate: true
        case .select, .arrow, .text, .crop, .line, .counter: false
        }
    }

    /// A blur area has no colour of its own; Select and Crop draw nothing.
    var usesColor: Bool { usesStroke || self == .text || self == .highlight || self == .counter }

    var usesStroke: Bool { self == .arrow || self == .rectangle || self == .ellipse || self == .line }

    /// Drawn between two points, each a grip of its own.
    var joinsPoints: Bool { self == .arrow || self == .line }

    /// The number key that picks the tool; the tenth tool is on 0.
    var number: Int { ((Self.allCases.firstIndex(of: self) ?? 0) + 1) % 10 }

    static func numbered(_ number: Int) -> AnnotationTool? {
        let place = number == 0 ? 10 : number
        return allCases.indices.contains(place - 1) ? allCases[place - 1] : nil
    }
}

/// A fixed palette as sRGB components, so the canvas and the result share one colour.
enum AnnotationColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, black, white

    var components: (red: CGFloat, green: CGFloat, blue: CGFloat) {
        switch self {
        case .red: (0.93, 0.26, 0.21)
        case .orange: (1.00, 0.58, 0.00)
        case .yellow: (1.00, 0.80, 0.00)
        case .green: (0.20, 0.78, 0.35)
        case .blue: (0.04, 0.52, 1.00)
        case .purple: (0.69, 0.32, 0.87)
        case .black: (0.09, 0.09, 0.11)
        case .white: (1.00, 1.00, 1.00)
        }
    }

    func cgColor(alpha: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: components.red, green: components.green, blue: components.blue, alpha: alpha)
    }
}

/// Line widths in points; the capture's scale makes pixels, so Retina marks keep weight.
enum AnnotationStroke: String, CaseIterable, Sendable {
    case small, medium, large

    var width: CGFloat {
        switch self {
        case .small: 2
        case .medium: 4
        case .large: 7
        }
    }
}

/// Text has its own size presets, in points, so a thin arrow can sit beside a large label.
enum AnnotationTextSize {
    static let presets = [10, 12, 14, 16, 19, 24, 28, 36, 48, 64, 72, 96]
    static let standard = 19

    /// The preset one step away, or nil at either end.
    static func stepped(from size: Int, up: Bool) -> Int? {
        up ? presets.first(where: { $0 > size }) : presets.last(where: { $0 < size })
    }
}

/// A numbered step: a filled disc whose number is the next one not yet on the picture.
enum AnnotationCounter {
    /// The disc's diameter in points; the capture's scale turns it into pixels.
    static let diameter: CGFloat = 26

    static func rect(at centre: CGPoint, scale: CGFloat) -> CGRect {
        let side = diameter * scale
        return CGRect(x: centre.x - side / 2, y: centre.y - side / 2, width: side, height: side)
    }

    /// One more than the highest step on the picture, so a deleted step's number never repeats.
    static func next(in marks: [AnnotationMark]) -> Int {
        (marks.filter { $0.tool == .counter }.compactMap { Int($0.text) }.max() ?? 0) + 1
    }

    /// Dark digits on the two light colours, white on the rest.
    static func digitIsDark(on color: AnnotationColor) -> Bool { color == .yellow || color == .white }
}

/// What a blur area does to the pixels under it.
enum AnnotationBlurStyle: String, CaseIterable, Sendable {
    case pixelate, blur
}

/// One mark in image pixels, origin top left: an arrow keeps two points, the rest a rect.
struct AnnotationMark: Identifiable, Equatable, Sendable {
    let id: Int
    var tool: AnnotationTool
    var rect = CGRect.zero
    var points: [CGPoint] = []
    var text = ""
    var color = AnnotationColor.red
    var stroke = AnnotationStroke.medium
    var textSize = AnnotationTextSize.standard
    var blurStyle = AnnotationBlurStyle.pixelate

    var usesColor: Bool { tool.usesColor }
    var usesStroke: Bool { tool.usesStroke }
}
