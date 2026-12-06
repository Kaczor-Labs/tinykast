import SwiftUI

/// The message pill's recipe with a progress ring, Cancel while sending, Reveal and Open after.
struct TailnetPillView: View {
    private static let glowOpacity = 0.14
    private static let glowRadius: CGFloat = 150
    private static let rimOpacity = 0.25
    private static let ringWidth: CGFloat = 2

    let content: TailnetPillContent
    let cancel: @MainActor () -> Void
    var reveal: @MainActor ([URL]) -> Void = { _ in }
    var open: @MainActor (URL) -> Void = { _ in }
    @Environment(\.metrics) private var metrics

    var body: some View {
        HStack(spacing: metrics.spacing.md) {
            HStack(spacing: metrics.spacing.md) {
                mark
                Text(content.text)
                    .font(metrics.typography.bar)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let percent = content.percent {
                    Text(verbatim: "\(percent)%")
                        .font(metrics.typography.bar.monospacedDigit())
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            // A screen reader would otherwise read every tick of a running transfer.
            .accessibilityAddTraits(.updatesFrequently)
            if case .sending = content {
                Button(action: cancel) {
                    Image(systemName: "xmark")
                        .font(metrics.typography.menuIcon.weight(.semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: metrics.size.menuIcon, height: metrics.size.menuIcon)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Cancel", tableName: "Tinykast"))
            }
            if case .received(let files) = content {
                Button { reveal(files) } label: { Text("Reveal in Finder", tableName: "Tinykast") }
                    .buttonStyle(.link)
                if let file = files.first, files.count == 1 {
                    Button { open(file) } label: { Text("Open", tableName: "Tinykast") }
                        .buttonStyle(.link)
                }
            }
        }
        .padding(.horizontal, metrics.spacing.xl)
        .padding(.vertical, metrics.spacing.lg)
        .frame(maxWidth: metrics.size.hudMaxWidth, alignment: .leading)
        .fixedSize()
        .background { glow }
        .background(Theme.Colors.panelScrim)
        .background(GlassEffectView())
        .clipShape(Capsule())
        .overlay { rim }
    }

    private var tint: Color {
        switch content {
        case .sending, .receiving: Theme.Colors.progress
        case .result(_, .success), .received: DialogTone.success.tint
        case .result(_, .danger): DialogTone.danger.tint
        case .result(_, .neutral): DialogTone.neutral.tint
        }
    }

    @ViewBuilder
    private var mark: some View {
        Group {
            switch content {
            case .sending, .receiving:
                if let percent = content.percent {
                    ZStack {
                        Circle().stroke(tint.opacity(0.2), lineWidth: Self.ringWidth)
                        Circle().trim(from: 0, to: CGFloat(percent) / 100)
                            .stroke(tint, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                    }
                    .padding(Self.ringWidth / 2)
                } else {
                    Image(systemName: "progress.indicator")
                        .foregroundStyle(tint)
                        .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
                }
            case .result(_, let tone):
                Image(systemName: tone == .success ? "checkmark" : tone == .danger ? "exclamationmark" : "info")
                    .foregroundStyle(tint)
            case .received:
                Image(systemName: "checkmark")
                    .foregroundStyle(tint)
            }
        }
        .font(metrics.typography.menuIcon)
        .frame(width: metrics.size.menuIcon, height: metrics.size.menuIcon)
        .accessibilityHidden(true)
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
            LinearGradient(
                colors: [tint.opacity(Self.rimOpacity), tint.opacity(0.06), .clear],
                startPoint: .leading, endPoint: .trailing),
            lineWidth: Theme.Size.hairline)
    }
}
