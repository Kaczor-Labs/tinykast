import AppKit
import SwiftUI

extension CaptureHUDFactory {
    /// Each surface is built when shown and let go when its handle closes; nothing is kept.
    static let live = CaptureHUDFactory(
        swatchToast: { color, text in
            presented(CaptureSwatchToast(color: color, text: text), anchor: .edgeInset(Theme.Size.hudEdgeOffset))
        },
        countdown: { model in
            presented(CaptureCountdownView(model: model), anchor: .heightFraction(CaptureMetrics.countdownHeight))
        },
        pill: { model in
            presented(
                RecordingPillView(model: model), anchor: .edgeInset(CaptureMetrics.pillInset), interactive: true)
        },
        scrolling: { model, region in ScrollingCapturePanel.open(model, region: region) },
        preview: { model, corner in CapturePreviewPanel.open(model, corner: corner) },
        pin: { image, scale, index, actions in CapturePinPanel.open(image, scale: scale, index: index, actions: actions) },
        regionGuide: { rect, style in CaptureOverlayPanel.guide(rect, style) },
        copiedCard: { value, open, close in
            presented(
                CaptureCopiedCard(value: value, open: open, close: close),
                anchor: .edgeInset(Theme.Size.hudEdgeOffset), interactive: true)
        },
        clickRing: { point in CaptureClickRingPanel.open(at: point) }
    )

    /// One of the app's own HUD panels, on the screen the pointer is on when it appears.
    private static func presented(
        _ view: some View, anchor: HUDPresenter.Anchor, interactive: Bool = false
    ) -> CaptureHUDHandle {
        let screen = NSScreen.underCursor ?? .primary
        let presenter = HUDPresenter(anchor: anchor, dwell: 0, screen: { screen })
        presenter.show(view, dwells: false, interactive: interactive)
        return CaptureHUDHandle {
            presenter.dismiss()
            // The fade holds its panel weakly, so the presenter outlives it by the fade only.
            Task {
                try? await Task.sleep(for: .seconds(Theme.Duration.exit * 2))
                withExtendedLifetime(presenter) {}
            }
        }
    }
}

extension CaptureMetrics {
    /// Above the app's own toast, so a recording and a report are both readable.
    static let pillInset = Theme.Size.hudEdgeOffset + Theme.Size.menuButton + Theme.Spacing.md
    static let countdownHeight: CGFloat = 0.45
    static let countdownSide: CGFloat = 112
    static let screenInset = Theme.Spacing.xxl
}

/// The colour that was copied, beside its value, in the toast's own shape.
struct CaptureSwatchToast: View {
    let color: ColorValue
    let text: String

    var body: some View {
        HStack(spacing: Theme.Spacing.md) {
            ColorSwatch(color: color, cornerRadius: Theme.Radius.keyCap)
                .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
            Text(verbatim: text)
                .font(Theme.Typography.bar)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .lineLimit(1)
        }
        .padding(.horizontal, Theme.Spacing.xl)
        .padding(.vertical, Theme.Spacing.lg)
        .frame(maxWidth: Theme.Size.hudMaxWidth, alignment: .leading)
        .fixedSize()
        .captureChrome(Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Copied \(text)", tableName: "Tinykast"))
    }
}

/// The seconds left before a capture, with a ring that drains once a second.
struct CaptureCountdownView: View {
    let model: CaptureCountdownModel
    @State private var drained = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.dialog, style: .continuous)
        ZStack {
            Circle()
                .trim(from: 0, to: drained ? 0 : 1)
                .stroke(Theme.Colors.progress, style: StrokeStyle(lineWidth: Theme.Size.dropHintStroke, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(Theme.Spacing.xl)
            Text(verbatim: String(model.remaining))
                .font(CaptureMetrics.countdownFont)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .contentTransition(.numericText(countsDown: true))
        }
        .frame(width: CaptureMetrics.countdownSide, height: CaptureMetrics.countdownSide)
        .captureChrome(shape)
        .onChange(of: model.remaining, initial: true) {
            drained = false
            withAnimation(.linear(duration: CaptureCountdown.ringSeconds)) { drained = true }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("Capture in \(model.remaining) seconds", tableName: "Tinykast"))
    }
}

/// The recording's clock with Pause and Stop, bottom centre, never in the recording itself.
struct RecordingPillView: View {
    let model: RecordingPillModel

    var body: some View {
        let state = model.state
        HStack(spacing: Theme.Spacing.md) {
            mark(state)
                .frame(width: Theme.Size.menuIcon, height: Theme.Size.menuIcon)
            Text(verbatim: RecordingClock.text(model.elapsed))
                .font(Theme.Typography.bar)
                .monospacedDigit()
                .foregroundStyle(Color.primary)
                .frame(width: CaptureMetrics.clockWidth, alignment: .leading)
                .accessibilityLabel(Text("Recording time", tableName: "Tinykast"))
            HStack(spacing: Theme.Spacing.xxs) {
                CaptureEditorBarButton(
                    symbol: state == .paused ? "play.fill" : "pause.fill",
                    title: state == .paused
                        ? String(localized: "Resume", table: "Tinykast") : String(localized: "Pause", table: "Tinykast"),
                    shortcut: nil, isSelected: false, action: model.onPause)
                CaptureEditorBarButton(
                    title: String(localized: "Stop Recording", table: "Tinykast"), shortcut: nil, isSelected: false,
                    action: model.onStop
                ) {
                    SymbolImage(name: "stop.fill", size: Theme.Size.noteGlyph, monochrome: true)
                        .foregroundStyle(Theme.Colors.destructive)
                }
            }
            .disabled(!state.buttonsEnabled)
            .opacity(state.buttonsEnabled ? 1 : CaptureMetrics.disabledOpacity)
        }
        .padding(.leading, Theme.Spacing.xl)
        .padding(.trailing, Theme.Spacing.xs)
        .frame(height: Theme.Size.menuButton)
        .captureChrome(Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Screen Recording", tableName: "Tinykast"))
    }

    @ViewBuilder
    private func mark(_ state: RecordingPillState) -> some View {
        if state.showsSpinner {
            Image(systemName: "progress.indicator")
                .font(Theme.Typography.menuIcon)
                .foregroundStyle(Theme.Colors.progress)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing)
        } else if state == .paused {
            Image(systemName: "pause.fill")
                .font(Theme.Typography.menuIcon)
                .foregroundStyle(Theme.Colors.textSecondary)
        } else {
            Circle()
                .fill(Theme.Colors.destructive)
                .frame(width: CaptureMetrics.statusDot, height: CaptureMetrics.statusDot)
        }
    }
}

/// What a text or code read just copied, with Open when it is one web address.
struct CaptureCopiedCard: View {
    let value: CaptureCopiedValue
    let open: @MainActor (URL) -> Void
    let close: @MainActor () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.menuPanel, style: .continuous)
        VStack(alignment: .leading, spacing: Theme.Spacing.md) {
            HStack(spacing: Theme.Spacing.md) {
                Image(systemName: "checkmark")
                    .font(Theme.Typography.menuIcon)
                    .foregroundStyle(DialogTone.success.tint)
                Text("Copied", tableName: "Tinykast")
                    .font(Theme.Typography.bar)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: Theme.Spacing.xl)
                if let link = value.link {
                    Button(String(localized: "Open", table: "Tinykast")) { open(link) }
                        .buttonStyle(.modalAction(.primary, fillsWidth: false))
                }
                CaptureEditorBarButton(
                    symbol: "xmark", title: String(localized: "Close", table: "Tinykast"), shortcut: nil,
                    isSelected: false, action: close)
            }
            Text(verbatim: value.value)
                .font(Theme.Typography.code)
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(4)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, maxHeight: CaptureCopiedValue.maxTextHeight, alignment: .topLeading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.Spacing.xl)
        .frame(width: CaptureCopiedValue.maxWidth)
        .captureChrome(shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Copied text", tableName: "Tinykast"))
    }
}

extension View {
    /// The toast's surface: the scrim over glass, clipped, with the app's panel hairline.
    func captureChrome(_ shape: some InsettableShape) -> some View {
        background(Theme.Colors.panelScrim)
            .background(GlassEffectView())
            .clipShape(shape)
            .overlay { shape.strokeBorder(Theme.Colors.border, lineWidth: Theme.Size.hairline) }
    }
}
