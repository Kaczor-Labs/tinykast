import CoreGraphics
import Foundation
import Observation

/// One capture surface on screen; closing it takes its window down and lets go of it.
@MainActor
final class CaptureHUDHandle {
    private var closing: (@MainActor () -> Void)?

    init(close: @escaping @MainActor () -> Void) { closing = close }

    func close() {
        let run = closing
        closing = nil
        run?()
    }
}

@MainActor
@Observable
final class CaptureCountdownModel {
    var remaining: Int

    init(remaining: Int) { self.remaining = remaining }
}

@MainActor
@Observable
final class RecordingPillModel {
    var state = RecordingPillState.starting
    var elapsed: TimeInterval = 0
    @ObservationIgnored var onPause: @MainActor () -> Void = {}
    @ObservationIgnored var onStop: @MainActor () -> Void = {}
}

@MainActor
@Observable
final class ScrollingCaptureModel {
    /// The stitched height so far, in pixels.
    var height = 0
    var isFinishing = false
    /// How the user ended it; a cancel wins over a Done pressed just before.
    private(set) var ending: Ending?

    enum Ending: Equatable, Sendable { case done, cancelled }

    func done() { ending = ending ?? .done }

    func cancel() { ending = .cancelled }
}

@MainActor
@Observable
final class CapturePreviewModel {
    var preview: CapturePreview
    let image: CGImage?
    let scale: CGFloat
    @ObservationIgnored var perform: @MainActor (CapturePreviewAction) -> Void = { _ in }
    @ObservationIgnored var onHover: @MainActor (Bool) -> Void = { _ in }
    /// Writes the capture to a temporary file for a drag out of the thumbnail.
    @ObservationIgnored var dragFile: (@MainActor () -> URL?)?

    init(preview: CapturePreview, image: CGImage?, scale: CGFloat) {
        self.preview = preview
        self.image = image
        self.scale = scale
    }
}

enum CaptureRegionGuideStyle: Sendable { case recording, scrolling }

/// Builds each surface's window; a suite swaps in handles that only count.
@MainActor
struct CaptureHUDFactory {
    var swatchToast: @MainActor (ColorValue, String) -> CaptureHUDHandle
    var countdown: @MainActor (CaptureCountdownModel) -> CaptureHUDHandle
    var pill: @MainActor (RecordingPillModel) -> CaptureHUDHandle
    var scrolling: @MainActor (ScrollingCaptureModel, _ region: CGRect) -> CaptureHUDHandle
    var preview: @MainActor (CapturePreviewModel, CapturePreviewPlacement.Corner) -> CaptureHUDHandle
    var pin: @MainActor (CGImage, _ scale: CGFloat, _ index: Int, _ actions: CapturePinActions) -> CaptureHUDHandle
    var regionGuide: @MainActor (CGRect, CaptureRegionGuideStyle) -> CaptureHUDHandle
    var copiedCard:
        @MainActor (
            CaptureCopiedValue, _ open: @escaping @MainActor (URL) -> Void, _ close: @escaping @MainActor () -> Void
        ) -> CaptureHUDHandle
    var clickRing: @MainActor (CGPoint) -> CaptureHUDHandle
}

/// What a pin asks of its owner; the pin itself only draws and moves.
@MainActor
struct CapturePinActions {
    var copy: @MainActor () -> Void = {}
    var saveAs: @MainActor () -> Void = {}
    var close: @MainActor () -> Void = {}
    var closeAll: @MainActor () -> Void = {}
}

/// Owns every capture HUD: one of each kind at a time, each taken down and released when done.
@MainActor
final class CaptureHUDController {
    /// The gap between a countdown leaving and the capture, so its fade is never in the picture.
    static let settle: TimeInterval = 0.12
    static let toastDwell: TimeInterval = 2.4

    private(set) var ledger = CaptureSurfaceLedger()
    private let feedback: TinykastFeedback
    private let factory: CaptureHUDFactory
    private let sleep: @MainActor (TimeInterval) async -> Void
    private var handles: [CaptureSurface: CaptureHUDHandle] = [:]
    private var timers: [CaptureSurface: Task<Void, Never>] = [:]
    private var pins: [UUID: CaptureHUDHandle] = [:]
    private var counting: UUID?
    private var previewDwell: TimeInterval?
    /// Held only while the preview is up, so its picture goes with it however it leaves.
    private var previewModel: CapturePreviewModel?
    /// Runs after a surface appears, so a running recording can leave the new window out.
    var onSurfacesChanged: @MainActor () -> Void = {}

    init(
        feedback: TinykastFeedback, factory: CaptureHUDFactory,
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.feedback = feedback
        self.factory = factory
        self.sleep = sleep
    }

    var isIdle: Bool { ledger.isIdle }
    var isCountingDown: Bool { counting != nil }
    var pinCount: Int { pins.count }

    func message(_ text: String, _ tone: DialogTone = .success) {
        feedback.message(text, tone)
        onSurfacesChanged()
    }

    func progress(_ text: String) {
        feedback.progress(text, nil)
        onSurfacesChanged()
    }

    func endProgress() { feedback.endProgress() }

    func swatch(_ color: ColorValue, _ text: String) {
        present(.toast, factory.swatchToast(color, text), for: Self.toastDwell)
    }

    /// Shows each remaining second; false when a second press cancelled it.
    func countdown(_ seconds: Int) async -> Bool {
        guard seconds > 0 else { return true }
        let id = UUID()
        counting = id
        let model = CaptureCountdownModel(remaining: seconds)
        present(.countdown, factory.countdown(model))
        for tick in CaptureCountdown.ticks(seconds) {
            model.remaining = tick
            await sleep(1)
            guard counting == id else { return false }
        }
        counting = nil
        dismiss(.countdown)
        await sleep(Self.settle)
        return true
    }

    func cancelCountdown() {
        guard counting != nil else { return }
        counting = nil
        dismiss(.countdown)
    }

    func showPill(_ model: RecordingPillModel) { present(.recordingPill, factory.pill(model)) }

    func showScrolling(_ model: ScrollingCaptureModel, region: CGRect) {
        present(.scrollingPill, factory.scrolling(model, region))
    }

    func showRegionGuide(_ rect: CGRect, _ style: CaptureRegionGuideStyle) {
        present(.regionGuide, factory.regionGuide(rect, style))
    }

    /// Zero `seconds` keeps the preview until dismissed; the dwell waits while it is hovered.
    func showPreview(_ model: CapturePreviewModel, corner: CapturePreviewPlacement.Corner, seconds: Int) {
        let dwell = seconds > 0 ? TimeInterval(seconds) : nil
        previewDwell = dwell
        model.onHover = { [weak self] inside in
            guard let self, handles[.preview] != nil else { return }
            timers.removeValue(forKey: .preview)?.cancel()
            if !inside, let previewDwell { arm(.preview, for: previewDwell) }
        }
        present(.preview, factory.preview(model, corner), for: dwell)
        previewModel = model
    }

    func showCopied(_ value: CaptureCopiedValue, open: @escaping @MainActor (URL) -> Void) {
        present(
            .copiedCard,
            factory.copiedCard(
                value,
                { [weak self] url in
                    open(url)
                    self?.dismiss(.copiedCard)
                }, { [weak self] in self?.dismiss(.copiedCard) }),
            for: CaptureCopiedValue.dwell)
    }

    func clickRing(at point: CGPoint) {
        present(.clickRing, factory.clickRing(point), for: ClickRing.duration, announces: false)
    }

    func pin(_ image: CGImage, scale: CGFloat, actions: CapturePinActions) {
        let id = UUID()
        var actions = actions
        actions.close = { [weak self] in self?.unpin(id) }
        actions.closeAll = { [weak self] in self?.closePins() }
        pins[id] = factory.pin(image, scale, pins.count, actions)
        ledger.opened(.pin)
    }

    func closePins() {
        for id in Array(pins.keys) { unpin(id) }
    }

    /// The owner's own surfaces are counted here too; noted once up, a recording leaves them out.
    func note(_ surface: CaptureSurface, open: Bool) {
        guard open else { return ledger.closed(surface) }
        ledger.opened(surface)
        onSurfacesChanged()
    }

    func dismiss(_ surface: CaptureSurface) {
        timers.removeValue(forKey: surface)?.cancel()
        if surface == .preview { previewModel = nil }
        guard let handle = handles.removeValue(forKey: surface) else { return }
        ledger.closed(surface)
        handle.close()
    }

    func dismissAll() {
        counting = nil
        for surface in Array(handles.keys) { dismiss(surface) }
        closePins()
        feedback.endProgress()
    }

    private func unpin(_ id: UUID) {
        guard let handle = pins.removeValue(forKey: id) else { return }
        ledger.closed(.pin)
        handle.close()
    }

    private func present(
        _ surface: CaptureSurface, _ handle: CaptureHUDHandle, for seconds: TimeInterval? = nil, announces: Bool = true
    ) {
        dismiss(surface)
        handles[surface] = handle
        ledger.opened(surface)
        if let seconds { arm(surface, for: seconds) }
        if announces { onSurfacesChanged() }
    }

    private func arm(_ surface: CaptureSurface, for seconds: TimeInterval) {
        timers[surface] = Task { [weak self, sleep] in
            await sleep(seconds)
            guard !Task.isCancelled else { return }
            self?.dismiss(surface)
        }
    }
}
