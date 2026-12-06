// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's capture service: one session and one permission route.

import CoreGraphics
import Foundation
import Observation

/// The capture add-on's running half: one selection surface at a time, routed by its tool.
@MainActor
final class CaptureCoordinator: TinykastModule {
    let hud: CaptureHUDController
    let screenshots: ScreenshotController
    let recording: RecordingController
    let colors: ColorPickerController
    private let context: TinykastContext
    private let system: ScreenshotSystem
    private let exclusion: ScreenshotExclusion
    private let scrolling: ScrollingCaptureService
    private let recovery: ScreenRecordingRecovery
    private(set) var session = CaptureSession()
    private var permission: CapturePermission
    private var running = false
    private var enabled: Set<String> = []
    private var flow: Task<Void, Never>?
    private var closeSurface: (@MainActor () -> Void)?
    private var delaying = false

    init(
        context: TinykastContext, system: ScreenshotSystem, recorder: RecordingSystem, factory: CaptureHUDFactory,
        exclusion: ScreenshotExclusion = ScreenshotExclusion(
            pid: ProcessInfo.processInfo.processIdentifier, bundleID: Bundle.main.bundleIdentifier),
        sleep: @escaping @MainActor (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    ) {
        self.context = context
        self.system = system
        self.exclusion = exclusion
        let hud = CaptureHUDController(feedback: context.feedback, factory: factory, sleep: sleep)
        self.hud = hud
        screenshots = ScreenshotController(context: context, system: system, hud: hud)
        let recording = RecordingController(context: context, system: recorder, hud: hud)
        self.recording = recording
        colors = ColorPickerController(context: context, system: system, hud: hud)
        scrolling = ScrollingCaptureService(system: system, hud: hud, now: context.now)
        recovery = ScreenRecordingRecovery(context: context, system: recorder) { [weak recording] file in
            let caption = String(localized: "Recovered a recording from the last session.", table: "Tinykast")
            recording?.showPreview(file, await recorder.poster(file), caption: caption)
        }
        permission = CapturePermission(
            requested: context.values.string(CapturePreferences.Key.screenAccessRequested) == "1")
    }

    func start() {
        running = true
        hud.onSurfacesChanged = { [weak self] in self?.recording.surfacesChanged() }
        applySwitches()
        #if DEBUG
            CaptureSelfTest.runIfAsked(self)
        #endif
    }

    func stop() {
        running = false
        flow?.cancel()
        flow = nil
        closeSurface?()
        closeSurface = nil
        applySwitches()
        hud.dismissAll()
        session.reset()
    }

    /// Each switch starts and stops its own half; the module itself runs while any of them is on.
    private func applySwitches() {
        var wanted = Set([CaptureSwitch.recording, CaptureSwitch.colorPicker].filter { running && context.isEnabled($0) })
        // One controller serves every still feature, so it runs while any of their switches is on.
        if running, CaptureSwitch.stills.contains(where: context.isEnabled) { wanted.insert(CaptureSwitch.screenshots) }
        defer { enabled = wanted }
        if !context.isEnabled(CaptureSwitch.pins) { hud.closePins() }
        toggle(CaptureSwitch.screenshots, wanted, start: screenshots.start, stop: screenshots.stop)
        toggle(CaptureSwitch.colorPicker, wanted, start: colors.start, stop: colors.stop)
        toggle(
            CaptureSwitch.recording, wanted,
            start: { [recording, recovery] in
                recording.start()
                recovery.start()
            },
            stop: { [recording, recovery] in
                recovery.stop()
                recording.stop()
            })
        guard running else { return }
        withObservationTracking {
            _ = context.switchStore.stored
        } onChange: { [weak self] in
            Task { @MainActor in self?.applySwitches() }
        }
    }

    private func toggle(_ id: String, _ wanted: Set<String>, start: () -> Void, stop: () -> Void) {
        if wanted.contains(id), !enabled.contains(id) { start() }
        if !wanted.contains(id), enabled.contains(id) { stop() }
    }

    var tools: [CaptureTool] { CaptureTool.allCases.filter { context.isEnabled($0.switchID) } }

    /// Opens the selection surface on a tool; a press while a capture delay counts down cancels it.
    func open(_ tool: CaptureTool) { begin(tool, wholeDisplay: false) }

    func captureDisplay() { begin(.screenshot, wholeDisplay: true) }

    func record(_ kind: RecordingKind) {
        guard running, context.isEnabled(CaptureSwitch.recording) else { return }
        guard recording.isIdle else {
            _ = recording.command()
            return
        }
        switch kind {
        case .pick: open(.recording)
        case .screen:
            guard let id = session.begin() else { return }
            flow = Task {
                defer { session.end(id) }
                if await hasAccess(for: .recording) { recording.recordDisplayUnderCursor() }
            }
        }
    }

    func togglePause() {
        guard running else { return }
        recording.togglePause()
    }

    /// Waits out the flow in hand, so a suite never sleeps.
    func settled() async {
        await flow?.value
        await screenshots.settled()
        await recording.settled()
    }

    private func begin(_ tool: CaptureTool, wholeDisplay: Bool) {
        guard running, context.isEnabled(tool.switchID) else { return }
        if delaying {
            flow?.cancel()
            hud.cancelCountdown()
            return hud.message(String(localized: "Cancelled", table: "Tinykast"), .neutral)
        }
        if tool.takesStill, screenshots.isBusy { return }
        guard let id = session.begin() else { return }
        flow = Task {
            defer { session.end(id) }
            do {
                try await run(tool, wholeDisplay: wholeDisplay)
            } catch {
                if !(error is CancellationError) { screenshots.report(error) }
            }
        }
    }

    private func run(_ tool: CaptureTool, wholeDisplay: Bool) async throws {
        guard await hasAccess(for: tool) else { return }
        let preferences = screenshots.preferences
        if tool.takesStill, preferences.delay > 0 {
            delaying = true
            let counted = await hud.countdown(preferences.delay)
            delaying = false
            guard counted else { return }
        }
        try Task.checkCancellation()
        if wholeDisplay {
            let frozen = try await system.freeze(system.cursor(), exclusion, preferences.includesPointer)
            guard let display = frozen.first else { throw ScreenshotRequest.Failure.targetUnavailable }
            return screenshots.deliver((display.image, display.scale))
        }
        let frozen = try await system.freeze(nil, exclusion, false)
        try Task.checkCancellation()
        // With no display there is no panel to answer, and the surface would wait for ever.
        guard !frozen.isEmpty else { throw ScreenshotRequest.Failure.targetUnavailable }
        let pickable = exclusion.pickable(system.windows())
        // Stills cost a capture per window, so only tools that keep a window's picture pay.
        let needsStills = tool == .screenshot || tool == .text || tool == .code
        let stills = needsStills ? try await system.freezeWindows(pickable) : [:]
        try Task.checkCancellation()
        let selection = CaptureSelection(
            screens: frozen.map { .init(id: $0.id, frame: $0.frame, scale: $0.scale) }, tools: tools, tool: tool,
            windows: pickable, stills: Set(pickable.map(\.id)), lastRegion: preferences.lastRegion,
            loupeVisible: preferences.startsWithLoupe, zoom: preferences.loupeZoom)
        let setup = CaptureSelectionSetup(
            frozen: frozen, selection: selection, format: preferences.colorFormat, bareHex: preferences.bareHex,
            zoomChanged: { [values = context.values] in
                values.set(String($0), for: CapturePreferences.Key.loupeZoom)
            })
        guard let picked = await select(setup) else { return }
        try Task.checkCancellation()
        try await route(picked.outcome, fromChooser: picked.fromChooser, frozen: frozen, stills: stills, frames: pickable)
    }

    private func select(_ setup: CaptureSelectionSetup) async -> (outcome: CaptureSelection.Outcome, fromChooser: Bool)? {
        defer { hud.note(.selection, open: false) }
        return await withCheckedContinuation { continuation in
            closeSurface = system.select(
                setup,
                { [colors] point in colors.pick(at: point, in: setup.frozen, announce: false) },
                { [weak self] outcome, fromChooser in
                    self?.closeSurface = nil
                    continuation.resume(returning: outcome.map { ($0, fromChooser) })
                })
            hud.note(.selection, open: true)
        }
    }

    private func route(
        _ outcome: CaptureSelection.Outcome, fromChooser: Bool, frozen: [ScreenshotFrozenDisplay],
        stills: [UInt32: CGImage], frames: [ScreenshotWindow]
    ) async throws {
        switch outcome {
        case .pixel(let point):
            colors.pick(at: point, in: frozen)
        case .request(let tool, let request):
            if case .rect(let rect) = request {
                context.values.set(CapturePreferences.string(rect), for: CapturePreferences.Key.lastRegion)
            }
            switch tool {
            case .screenshot:
                screenshots.deliver(try ScreenshotController.shot(request, in: frozen, stills: stills, frames: frames))
            case .text, .code:
                let shot = try ScreenshotController.shot(request, in: frozen, stills: stills, frames: frames)
                let read = CaptureTextRead(tool: tool, fromChooser: fromChooser)
                screenshots.read(shot.image, as: read.allowing(codes: context.isEnabled(CaptureSwitch.codes)))
            case .recording:
                switch request {
                case .rect(let rect): recording.begin(.area(rect))
                case .window(let id): recording.begin(.window(id))
                case .display(let id): recording.begin(.display(id))
                }
            case .scrolling:
                guard case .rect(let rect) = request else { return }
                let scale = frozen.first { $0.frame.contains(rect) }?.scale ?? 1
                try await scroll(rect, scale: scale)
            case .color: break
            }
        }
    }

    private func scroll(_ rect: CGRect, scale: CGFloat) async throws {
        let auto = screenshots.preferences.autoScrolls && context.isAccessibilityTrusted
        switch await scrolling.run(region: rect, exclusion: exclusion, autoScroll: auto) {
        case .image(let image, let partial):
            screenshots.deliver((image, scale))
            if partial {
                hud.message(String(localized: "Scrolling capture stopped at its limit.", table: "Tinykast"), .neutral)
            }
        case .cancelled:
            hud.message(String(localized: "Cancelled", table: "Tinykast"), .neutral)
        case .failed:
            throw ScreenshotRequest.Failure.encodingFailed
        }
    }

    /// True with Screen Recording access; otherwise the one prompt, then our own dialog.
    private func hasAccess(for tool: CaptureTool) async -> Bool {
        switch permission.check(granted: system.hasAccess()) {
        case .proceed: return true
        case .request:
            context.values.set("1", for: CapturePreferences.Key.screenAccessRequested)
            if permission.afterRequest(granted: system.requestAccess()) == .proceed { return true }
        case .explain, .wait:
            guard !CapturePermission.worksWithoutAccess(tool) else { break }
            hud.note(.dialog, open: true)
            let opens = await context.feedback.confirm(
                String(localized: "Screen Recording access is required", table: "Tinykast"),
                String(
                    localized: "Allow it under Privacy & Security in System Settings, then try again.", table: "Tinykast"),
                String(localized: "Open System Settings", table: "Tinykast"))
            hud.note(.dialog, open: false)
            if opens { system.openScreenRecordingSettings() }
            return false
        }
        if CapturePermission.worksWithoutAccess(tool) { colors.sampleWithSystem() }
        return false
    }
}
