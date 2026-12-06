// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 60f2b37f's recorder service: countdown, pause, pill, optional microphone.

import CoreGraphics
import Foundation

/// One recording at a time, from the Record command through the pill's controls to the trimmer.
@MainActor
final class RecordingController {
    private let context: TinykastContext
    private let system: RecordingSystem
    private let hud: CaptureHUDController
    private let timeZone: TimeZone
    private(set) var state = RecordingState()
    private var running = false
    /// The recording in hand; a callback or task for an older one finds it changed and stands down.
    private var operation: UUID?
    private var options = RecordingOptions()
    private var startedAt = Date.distantPast
    private var capture: (any RecordingCapture)?
    private var clip: URL?
    private var capturing: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var closeTrimmer: (@MainActor () -> Void)?
    private var stopTicking: (@MainActor () -> Void)?
    private var stopWatchingClicks: (@MainActor () -> Void)?
    private var allowSleep: (@MainActor () -> Void)?
    private var diskCheck: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var endedWhileStarting: UUID?
    private var excluded: Set<UInt32> = []
    private let pill = RecordingPillModel()

    init(context: TinykastContext, system: RecordingSystem, hud: CaptureHUDController, timeZone: TimeZone = .current) {
        self.context = context
        self.system = system
        self.hud = hud
        self.timeZone = timeZone
        pill.onPause = { [weak self] in self?.togglePause() }
        pill.onStop = { [weak self] in self?.stopRecording() }
    }

    var isIdle: Bool { state.phase == .idle }

    func start() { running = true }

    /// A clip already recorded is never lost: it is saved as it is, untrimmed.
    func stop() {
        running = false
        operation = nil
        let (capture, clip, options, date) = (capture, clip, options, startedAt)
        self.capture = nil
        self.clip = nil
        closeTrimmer?()
        closeTrimmer = nil
        hud.cancelCountdown()
        hideRecording()
        state.reset()
        guard let clip else { return }
        let previous = capturing
        enqueue {
            await previous?.value
            try? await capture?.stop()
            try await self.output(clip, nil, options, date: date, saving: true)
        }
    }

    /// What a Record command does with no target in hand yet; `.begin` asks the caller for one.
    func command() -> RecordingState.Step {
        guard running else { return .ignore }
        let step = state.command()
        switch step {
        case .stop: finishRecording()
        case .cancelCountdown:
            operation = nil
            hud.cancelCountdown()
            hud.message(String(localized: "Cancelled", table: "Tinykast"), .neutral)
        case .begin, .ignore: break
        }
        return step
    }

    func recordDisplayUnderCursor() {
        guard command() == .begin else { return }
        guard let display = system.displayUnderCursor() else { return fail(RecordingTarget.Failure.targetUnavailable) }
        begin(.display(display))
    }

    /// Waits out the capture and export in hand, so a suite never sleeps.
    func settled() async {
        await diskCheck?.value
        await capturing?.value
        await refresh?.value
        await saving?.value
    }

    /// The pill's stop control.
    func stopRecording() {
        guard state.stopRequested() else { return }
        finishRecording()
    }

    func togglePause() {
        guard let paused = state.togglePause(at: context.now()) else { return }
        capture?.setPaused(paused)
        refreshPill()
    }

    func begin(_ target: RecordingTarget) {
        var options = RecordingOptions(read: context.values.string)
        guard running, state.picked(countdown: options.countdown > 0) else { return }
        let id = UUID()
        operation = id
        let onEnded: @MainActor (any Error) -> Void = { [weak self] _ in self?.ended(id) }
        capturing = Task {
            var file: URL?
            do {
                if options.countdown > 0 {
                    guard await hud.countdown(options.countdown), operation == id, state.countdownFinished() else {
                        if operation == id { fail(CancellationError(), silently: true) }
                        return
                    }
                }
                showPill()
                if options.microphone, !(await system.microphoneAccess()) {
                    // A missing microphone costs the narration, never the recording.
                    options.microphone = false
                    hud.message(String(localized: "Recording without microphone", table: "Tinykast"), .neutral)
                }
                guard RecordingDisk.canStart(freeBytes: await system.freeBytes()) else {
                    throw RecordingTarget.Failure.diskFull
                }
                guard operation == id else { return }
                let url = try system.workFolder().appending(path: "\(id.uuidString).mov")
                file = url
                if case .area(let rect) = target { hud.showRegionGuide(rect, .recording) }
                excluded = system.excludedWindows()
                let capture = try await system.start(target, options, url, excluded, onEnded)
                guard operation == id, state.started(at: context.now()) else {
                    try? await capture.stop()
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.capture = capture
                if capture.droppedMicrophone {
                    hud.message(String(localized: "Recording without microphone", table: "Tinykast"), .neutral)
                }
                self.options = options
                clip = url
                startedAt = context.now()
                showRecording()
                if endedWhileStarting == id { stopRecording() }
            } catch {
                if let file { try? FileManager.default.removeItem(at: file) }
                guard operation == id else { return }
                fail(error)
            }
        }
    }

    /// A surface that appeared mid-recording joins the stream's exclusions before it is seen.
    func surfacesChanged() {
        guard let capture, state.isRecording else { return }
        let current = system.excludedWindows()
        guard CaptureWindowExclusion.needsRefresh(current: current, applied: excluded) else { return }
        excluded.formUnion(current)
        let ids = excluded
        // One after another: a slow rebuild must never land after a newer one and undo it.
        refresh = Task { [previous = refresh] in
            await previous?.value
            await capture.exclude(ids)
        }
    }

    /// The capture stopped by itself (its window closed, sharing stopped): keep what it recorded.
    private func ended(_ id: UUID) {
        guard operation == id else { return }
        if state.phase == .starting { endedWhileStarting = id }
        stopRecording()
    }

    private func finishRecording() {
        stopWatching()
        refreshPill()
        guard let id = operation, let capture, let clip else {
            hideRecording()
            return state.reset()
        }
        self.capture = nil
        let onAnswer: @MainActor (RecordingTrimmerAnswer) -> Void = { [weak self] answer in self?.answer(answer, id) }
        capturing = Task {
            do {
                var stopFailure: (any Error)?
                do { try await capture.stop() } catch { stopFailure = error }
                let duration = (try? await system.duration(clip)) ?? 0
                guard duration > 0 else { throw stopFailure ?? RecordingTarget.Failure.emptyRecording }
                guard operation == id, state.finished() else { return }
                hideRecording()
                guard options.opensEditor else { return answer(.save(RecordingTrim(duration: duration)), id) }
                closeTrimmer = system.trim(clip, duration, onAnswer)
                hud.note(.trimmer, open: true)
            } catch {
                guard operation == id else { return }
                self.clip = nil
                try? FileManager.default.removeItem(at: clip)
                fail(error)
            }
        }
    }

    private func answer(_ answer: RecordingTrimmerAnswer, _ id: UUID) {
        guard operation == id, let clip else { return }
        let (options, date) = (options, startedAt)
        operation = nil
        if closeTrimmer != nil { hud.note(.trimmer, open: false) }
        closeTrimmer = nil
        self.clip = nil
        state.reset()
        switch answer {
        case .discard:
            try? FileManager.default.removeItem(at: clip)
        case .save(let trim):
            enqueue { try await self.output(clip, trim, options, date: date, saving: true) }
        case .copy(let trim):
            enqueue { try await self.output(clip, trim, options, date: date, saving: false) }
        }
    }

    /// Exports one after another, so a switch-off save never races the export before it.
    private func enqueue(_ work: @escaping @MainActor () async throws -> Void) {
        let previous = saving
        saving = Task {
            await previous?.value
            do {
                try await work()
            } catch {
                fail(error, resetting: false)
            }
        }
    }

    /// A nil trim keeps the clip whole.
    private func output(
        _ clip: URL, _ trim: RecordingTrim?, _ options: RecordingOptions, date: Date, saving: Bool
    ) async throws {
        hud.progress(String(localized: "Saving Recording…", table: "Tinykast"))
        defer { hud.endProgress() }
        let folder =
            try saving
            ? options.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? system.desktop()
            : system.workFolder()
        if saving { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let trim = trim ?? RecordingTrim(duration: 0)
        let isGIF = options.format == .gif
        let destination = RecordingRescue.freeName(
            in: folder, date: date, timeZone: timeZone,
            fileExtension: isGIF ? "gif" : options.container.fileExtension)
        let poster = await system.poster(clip)
        var truncated = false
        do {
            if isGIF {
                truncated = try await system.exportGIF(clip, trim, options.gif, destination)
            } else {
                var plan = RecordingExport.copy
                if !trim.isWhole || options.container != .mov {
                    plan = .plan(
                        trim, container: options.container,
                        passthroughWorks: await system.passthroughWorks(clip, options.container))
                }
                try await system.export(clip, trim, plan, destination)
            }
        } catch {
            let desktop = [(try? system.desktop())].compactMap { $0 }
            guard let kept = await RecordingRescue.keep(clip, in: desktop, date: date, timeZone: timeZone)
            else { throw RecordingTarget.Failure.exportFailed }
            return showPreview(
                kept, poster,
                caption: String(localized: "Export failed, so the whole recording is on the Desktop.", table: "Tinykast"))
        }
        var notice: String?
        var rescued: URL?
        if truncated {
            let desktop = [(try? system.desktop())].compactMap { $0 }
            rescued = await RecordingRescue.keep(
                clip, in: saving ? [folder] + desktop : desktop, date: date, timeZone: timeZone)
            notice =
                rescued == nil
                ? String(localized: "The GIF stopped at its length limit.", table: "Tinykast")
                : String(
                    localized: "The GIF stopped at its length limit, so the whole recording is kept as a video.",
                    table: "Tinykast")
        } else {
            try? FileManager.default.removeItem(at: clip)
        }
        guard !saving else { return showPreview(destination, poster, caption: notice) }
        guard system.writeClipboard(destination) else {
            let desktop = [(try? system.desktop())].compactMap { $0 }
            guard let kept = await RecordingRescue.keep(destination, in: desktop, date: date, timeZone: timeZone)
            else { throw RecordingTarget.Failure.clipboardFailed }
            return showPreview(
                kept, poster,
                caption: String(localized: "Could not copy, so the recording is on the Desktop.", table: "Tinykast"))
        }
        if let rescued { return showPreview(rescued, poster, caption: notice) }
        hud.endProgress()
        hud.message(
            notice ?? String(localized: "Recording Copied", table: "Tinykast"), notice == nil ? .success : .danger)
    }

    /// Where the island's "tap to reveal" went: the file's preview, with Reveal, Copy and Discard.
    func showPreview(_ file: URL, _ poster: CGImage?, caption: String?) {
        hud.endProgress()
        let model = CapturePreviewModel(
            preview: CapturePreview(kind: .recording, savedFile: file, caption: caption), image: poster, scale: 2)
        model.dragFile = { file }
        model.perform = { [weak self, weak model] action in
            guard let self, let model, model.preview.isEnabled(action) else { return }
            switch action {
            case .reveal: system.reveal(file)
            case .copy:
                if system.writeClipboard(file) {
                    model.preview.didCopy()
                    hud.message(String(localized: "Recording Copied", table: "Tinykast"))
                } else {
                    hud.message(RecordingTarget.failureMessage(RecordingTarget.Failure.clipboardFailed), .danger)
                }
            case .discard:
                system.trash(file)
                fallthrough
            case .close:
                hud.dismiss(.preview)
            case .save, .edit, .pin, .copyText: break
            }
        }
        let preferences = CapturePreferences(read: context.values.string)
        hud.showPreview(model, corner: preferences.previewCorner, seconds: preferences.previewSeconds)
    }

    private func showPill() {
        refreshPill()
        hud.showPill(pill)
    }

    private func showRecording() {
        refreshPill()
        allowSleep = system.keepAwake()
        stopTicking = system.everySecond { [weak self] in
            self?.refreshPill()
            self?.checkDisk()
            self?.surfacesChanged()
        }
        if options.showsClicks {
            stopWatchingClicks = system.watchClicks { [weak self] point in
                guard let self, state.isRecording, !state.isPaused else { return }
                hud.clickRing(at: point)
            }
        }
    }

    private func refreshPill() {
        guard let state = state.pill else { return }
        pill.state = state
        pill.elapsed = self.state.elapsed(at: context.now()) ?? pill.elapsed
    }

    /// Asking for free space is slow, so only the decision to stop comes back to the main actor.
    private func checkDisk() {
        guard diskCheck == nil, let id = operation else { return }
        diskCheck = Task {
            let free = await system.freeBytes()
            diskCheck = nil
            guard operation == id, RecordingDisk.shouldStop(freeBytes: free), state.stopRequested() else { return }
            hud.message(String(localized: "Recording stopped: the disk is almost full.", table: "Tinykast"), .danger)
            finishRecording()
        }
    }

    /// What runs only while a recording does: the tick, the click monitor, the sleep hold.
    private func stopWatching() {
        stopTicking?()
        stopTicking = nil
        stopWatchingClicks?()
        stopWatchingClicks = nil
        allowSleep?()
        allowSleep = nil
        hud.dismiss(.clickRing)
    }

    private func hideRecording() {
        stopWatching()
        hud.dismiss(.recordingPill)
        hud.dismiss(.regionGuide)
        excluded = []
        pill.elapsed = 0
    }

    private func fail(_ error: any Error, resetting: Bool = true, silently: Bool = false) {
        if resetting {
            operation = nil
            state.reset()
            hideRecording()
        }
        if silently { return }
        hud.message(RecordingTarget.failureMessage(error), .danger)
    }
}
