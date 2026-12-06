// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's loupe: nearest-neighbour pixels, a grid, a target, a readout.

import SwiftUI

/// The pixels around the pointer, magnified unsmoothed, with the target's colour and place.
struct CaptureLoupeView: View {
    private static let readoutHeight: CGFloat = 26

    /// The loupe with its readout chip, for placing it beside the pointer.
    static let size = CGSize(
        width: CaptureMetrics.loupe, height: CaptureMetrics.loupe + Theme.Spacing.sm + readoutHeight)

    let image: CGImage
    let pixel: (x: Int, y: Int)
    let zoom: Int
    let color: ColorValue?
    let value: String

    var body: some View {
        let side = CaptureMetrics.loupe
        let across = CaptureLoupe.pixelsAcross(side: side, zoom: zoom)
        let sample = PixelSampler.sample(of: image, rect: CaptureLoupe.sampleRect(around: pixel, across: across))
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        VStack(spacing: Theme.Spacing.sm) {
            Canvas { context, size in
                if let sample {
                    context.draw(
                        Image(decorative: sample, scale: 1).interpolation(.none),
                        in: CGRect(origin: .zero, size: size))
                }
                let cell = size.width / CGFloat(across)
                if zoom >= CaptureLoupe.gridZoom {
                    var grid = Path()
                    for line in 1..<across {
                        grid.move(to: CGPoint(x: CGFloat(line) * cell, y: 0))
                        grid.addLine(to: CGPoint(x: CGFloat(line) * cell, y: size.height))
                        grid.move(to: CGPoint(x: 0, y: CGFloat(line) * cell))
                        grid.addLine(to: CGPoint(x: size.width, y: CGFloat(line) * cell))
                    }
                    context.stroke(grid, with: .color(Theme.Colors.border), lineWidth: Theme.Size.hairline / 2)
                }
                let middle = CGFloat(across / 2) * cell
                let target = Path(CGRect(x: middle, y: middle, width: cell, height: cell))
                context.stroke(target, with: .color(.black), lineWidth: 3)
                context.stroke(target, with: .color(Theme.Colors.textPrimary), lineWidth: Theme.Size.hairline)
            }
            .frame(width: side, height: side)
            .background(Color.black)
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.Colors.textPrimary, lineWidth: Theme.Size.hairline) }
            HStack(spacing: Theme.Spacing.sm) {
                if let color {
                    ColorSwatch(color: color, cornerRadius: Theme.Radius.keyCap)
                        .frame(width: Theme.Spacing.xl, height: Theme.Spacing.xl)
                }
                Text(verbatim: value)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(verbatim: "\(pixel.x), \(pixel.y)")
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
            }
            .font(Theme.Typography.keyCap)
            .monospacedDigit()
            .padding(.horizontal, Theme.Spacing.md)
            .frame(width: side, height: Self.readoutHeight)
            .background(Theme.Colors.panelScrim)
            .background(GlassEffectView())
            .clipShape(Capsule())
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Pixel loupe", tableName: "Tinykast"))
        .accessibilityValue(Text(verbatim: value))
    }
}
