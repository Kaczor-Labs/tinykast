import SwiftUI

/// The message pill's recipe with a progress ring, a percentage and one button: cancel, or reveal.
struct DownloadsPillView: View {
    private static let glowOpacity = 0.14
    private static let glowRadius: CGFloat = 150
    private static let rimOpacity = 0.25
    private static let ringWidth: CGFloat = 2

    let content: DownloadsPillContent
    let actions: DownloadsPill.Actions
    @State private var hovered = false
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            Button(action: actions.open) {
                HStack(spacing: metrics.spacing.md) {
                    mark
                    Text(text)
                        .font(metrics.typography.bar)
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let percent {
                        Text(verbatim: "\(percent)%")
                            .font(metrics.typography.bar.monospacedDigit())
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                }
            }
            .buttonStyle(.plain)
            // A screen reader would otherwise read every tick of a running download.
            .accessibilityAddTraits(.updatesFrequently)
            .accessibilityLabel(Text("Downloads", tableName: "Tinykast"))
            .accessibilityValue(text)
            trailing
        }
        .padding(.horizontal, metrics.spacing.xl)
        .padding(.vertical, metrics.spacing.lg)
        .frame(maxWidth: metrics.size.hudMaxWidth, alignment: .leading)
        .fixedSize()
        .background { glow }
        .background(hovered ? Theme.Colors.controlHover : Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(Capsule())
        .overlay { rim }
        .onHover { isHovered in
            withAnimation(.easeOut(duration: Theme.Duration.hover)) { hovered = isHovered }
        }
    }

    private var text: String {
        switch content {
        case .progress(let progress): progress.bonded ? BondingPolicy.marked(progress.text) : progress.text
        case .result(let result): result.text
        }
    }

    private var percent: Int? {
        if case .progress(let progress) = content { return progress.percent }
        return nil
    }

    private var tint: Color {
        switch content {
        case .progress: Theme.Colors.progress
        case .result(let result): (result.tone == .success ? DialogTone.success : .neutral).tint
        }
    }

    @ViewBuilder
    private var mark: some View {
        Group {
            switch content {
            case .progress(let progress):
                if let percent = progress.percent {
                    ZStack {
                        Circle().stroke(tint.opacity(0.2), lineWidth: Self.ringWidth)
                        Circle().trim(from: 0, to: CGFloat(percent) / 100)
                            .stroke(tint, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .padding(Self.ringWidth / 2)
                } else {
                    Image(systemName: progress.bonded ? BondingPolicy.markSymbol : "progress.indicator")
                        .foregroundStyle(tint)
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
                }
            case .result(let result):
                Image(systemName: result.tone == .success ? "checkmark" : "info").foregroundStyle(tint)
            }
        }
        .font(metrics.typography.menuIcon)
        .frame(width: metrics.size.menuIcon, height: metrics.size.menuIcon)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var trailing: some View {
        switch content {
        case .progress(let progress):
            Button {
                actions.cancel(progress.target)
            } label: {
                Image(systemName: "xmark")
                    .font(metrics.typography.menuIcon.weight(.semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: metrics.size.menuIcon, height: metrics.size.menuIcon)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Cancel", tableName: "Tinykast"))
        case .result(let result):
            if !result.files.isEmpty {
                Button {
                    actions.reveal(result.files)
                } label: {
                    Text("Reveal in Finder", tableName: "Tinykast")
                        .font(metrics.typography.bar)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var glow: some View {
        GeometryReader { proxy in
            Capsule().fill(
                RadialGradient(
                    colors: [tint.opacity(Self.glowOpacity), tint.opacity(0.03), .clear],
                    center: UnitPoint(
                        x: (metrics.spacing.xl + metrics.size.menuIcon / 2) / proxy.size.width, y: 0.5),
                    startRadius: 0, endRadius: Self.glowRadius))
        }
    }

    private var rim: some View {
        Capsule().strokeBorder(
            hovered
                ? AnyShapeStyle(Theme.Colors.border)
                : AnyShapeStyle(
                    LinearGradient(
                        colors: [tint.opacity(Self.rimOpacity), tint.opacity(0.06), .clear],
                        startPoint: .leading, endPoint: .trailing)),
            lineWidth: Theme.Size.hairline)
    }
}
