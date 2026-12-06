// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint ec6a9623's screenshot service: one copy per capture, then the preview.

import Foundation
import ImageIO

/// Takes a finished selection to the clipboard, a file, the preview, the editor or a pin.
@MainActor
final class ScreenshotController {
    typealias Shot = (image: CGImage, scale: CGFloat)

    static let textSymbol = "text.viewfinder"

    private let context: TinykastContext
    private let system: ScreenshotSystem
    private let hud: CaptureHUDController
    private let timeZone: TimeZone
    private var running = false
    private var work: Task<Void, Never>?
    private var operation: UUID?
    /// The last capture as PNG, so Edit Last Screenshot never holds a full bitmap between edits.
    private(set) var lastCapture: (png: Data, scale: CGFloat)?
    private var closeEditor: (@MainActor () -> Void)?
    private var export: Task<Void, Never>?
    private var autoCopy = CaptureAutoCopy()

    init(
        context: TinykastContext, system: ScreenshotSystem, hud: CaptureHUDController, timeZone: TimeZone = .current
    ) {
        self.context = context
        self.system = system
        self.hud = hud
        self.timeZone = timeZone
    }

    var preferences: CapturePreferences { CapturePreferences(read: context.values.string) }
    var isEditing: Bool { closeEditor != nil }

    /// What the preview leaves out while its feature's switch is off.
    private var hiddenActions: Set<CapturePreviewAction> {
        var hidden: Set<CapturePreviewAction> = []
        if !context.isEnabled(CaptureSwitch.pins) { hidden.insert(.pin) }
        if !context.isEnabled(CaptureSwitch.text) { hidden.insert(.copyText) }
        return hidden
    }
    var isBusy: Bool { work != nil || isEditing }

    func start() { running = true }

    func stop() {
        running = false
        operation = nil
        work?.cancel()
        work = nil
        export?.cancel()
        export = nil
        autoCopy.cancel()
        closePreview()
        endEditing()
        lastCapture = nil
    }

    /// Waits out the work in hand, so a suite never sleeps.
    func settled() async {
        await work?.value
        await export?.value
    }

    /// The picture a request names, cut from what the surface froze.
    static func shot(
        _ request: ScreenshotRequest, in frozen: [ScreenshotFrozenDisplay], stills: [UInt32: CGImage],
        frames: [ScreenshotWindow]
    ) throws -> Shot {
        switch request {
        case .rect(let rect):
            guard ScreenshotRequest.isValid(rect: rect) else { throw ScreenshotRequest.Failure.invalidRect }
            guard let display = frozen.first(where: { $0.frame.contains(rect) }),
                let image = ScreenshotGeometry.crop(display, to: rect)
            else { throw ScreenshotRequest.Failure.targetUnavailable }
            return (image, display.scale)
        case .window(let id):
            guard let frame = frames.first(where: { $0.id == id })?.frame else {
                throw ScreenshotRequest.Failure.targetUnavailable
            }
            if let image = stills[id] {
                return (image, frame.width > 0 ? max(1, (CGFloat(image.width) / frame.width).rounded()) : 1)
            }
            // No still of its own: the window as it sat on screen beats a click that does nothing.
            guard let display = frozen.first(where: { $0.frame.intersects(frame) }),
                let image = ScreenshotGeometry.crop(display, to: frame.intersection(display.frame))
            else { throw ScreenshotRequest.Failure.targetUnavailable }
            return (image, display.scale)
        case .display(let id):
            guard let display = frozen.first(where: { $0.id == id }) else {
                throw ScreenshotRequest.Failure.targetUnavailable
            }
            return (display.image, display.scale)
        }
    }

    func deliver(_ shot: Shot) {
        run { [self] in try await finish(shot) }
    }

    func read(_ image: CGImage, as read: CaptureTextRead) {
        run { [self] in try await copyText(in: image, as: read) }
    }

    func report(_ error: any Error) {
        hud.message(ScreenshotRequest.failureMessage(error), .danger)
    }

    func editLast() {
        guard running, !isBusy else { return }
        guard let lastCapture else { return report(ScreenshotRequest.Failure.nothingToEdit) }
        run { [self] in
            guard let image = await Self.decode(lastCapture.png) else {
                throw ScreenshotRequest.Failure.encodingFailed
            }
            try Task.checkCancellation()
            closePreview()
            edit(image, scale: lastCapture.scale)
        }
    }

    func pinLast() {
        guard running, context.isEnabled(CaptureSwitch.pins) else { return }
        guard let lastCapture else { return report(ScreenshotRequest.Failure.nothingToEdit) }
        run { [self] in
            guard let image = await Self.decode(lastCapture.png) else {
                throw ScreenshotRequest.Failure.encodingFailed
            }
            try Task.checkCancellation()
            pin(image, scale: lastCapture.scale, data: lastCapture.png)
        }
    }

    private func run(_ body: @escaping @MainActor @Sendable () async throws -> Void) {
        guard running else { return }
        let id = UUID()
        operation = id
        work = Task {
            do {
                try await body()
            } catch {
                if operation == id, !(error is CancellationError) { report(error) }
            }
            guard operation == id else { return }
            operation = nil
            work = nil
        }
    }

    /// The file first, so a failed clipboard write still leaves the picture saved.
    private func finish(_ shot: Shot) async throws {
        let capture = UUID()
        autoCopy.schedule(capture, changeCount: system.clipboardChangeCount())
        let data = try await Self.png(shot.image, scale: shot.scale)
        try Task.checkCancellation()
        lastCapture = (data, shot.scale)
        let preferences = preferences
        if preferences.editAfterCapture {
            autoCopy.cancel()
            return edit(shot.image, scale: shot.scale)
        }
        var state = CapturePreview(kind: .screenshot, hidden: hiddenActions)
        if preferences.destination != .clipboard {
            state.didSave(to: try await Self.save(data, in: folder(), date: context.now(), timeZone: timeZone))
        }
        try Task.checkCancellation()
        // A clipboard the user changed while the picture was encoded keeps what they copied.
        if preferences.destination != .file, autoCopy.claim(capture, changeCount: system.clipboardChangeCount()) {
            if system.writeClipboard(data, state.savedFile) {
                state.didCopy()
            } else if state.savedFile == nil {
                throw ScreenshotRequest.Failure.clipboardFailed
            }
        }
        guard preferences.showsPreview else { return announce(state) }
        showPreview(state, shot: shot, data: data)
    }

    private func announce(_ state: CapturePreview) {
        if let saved = state.savedFile {
            let name = saved.deletingLastPathComponent().lastPathComponent
            hud.message(String(localized: "Saved to \(name)", table: "Tinykast"))
        } else if state.copied {
            hud.message(String(localized: "Copied", table: "Tinykast"))
        }
    }

    private func showPreview(_ state: CapturePreview, shot: Shot, data: Data) {
        let model = CapturePreviewModel(preview: state, image: shot.image, scale: shot.scale)
        model.perform = { [weak self, weak model] action in
            guard let self, let model else { return }
            perform(action, on: model, shot: shot, data: data)
        }
        model.dragFile = { [timeZone, now = context.now] in
            let folder = FileManager.default.temporaryDirectory.appending(path: "Capture Drag \(UUID().uuidString)")
            let url = folder.appending(path: ScreenshotFileName.name(date: now(), timeZone: timeZone))
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: url)
                return url
            } catch {
                return nil
            }
        }
        hud.showPreview(model, corner: preferences.previewCorner, seconds: preferences.previewSeconds)
    }

    private func closePreview() { hud.dismiss(.preview) }

    private func perform(_ action: CapturePreviewAction, on model: CapturePreviewModel, shot: Shot, data: Data) {
        guard model.preview.isEnabled(action) else { return }
        switch action {
        case .copy:
            guard system.writeClipboard(data, Self.matching(model.preview.savedFile, data)) else {
                return report(ScreenshotRequest.Failure.clipboardFailed)
            }
            model.preview.didCopy()
            hud.message(String(localized: "Copied", table: "Tinykast"))
        case .save:
            model.preview.willSave()
            run { [self] in
                do {
                    let url = try await Self.save(data, in: folder(), date: context.now(), timeZone: timeZone)
                    model.preview.didSave(to: url)
                } catch {
                    model.preview.saveFailed()
                    throw error
                }
            }
        case .reveal:
            if let url = model.preview.savedFile { system.reveal(url) }
        case .edit:
            closePreview()
            edit(shot.image, scale: shot.scale)
        case .pin:
            closePreview()
            pin(shot.image, scale: shot.scale, data: data)
        case .copyText:
            read(shot.image, as: .text)
        case .discard:
            if let url = model.preview.savedFile { system.trash(url) }
            if lastCapture?.png == data { lastCapture = nil }
            closePreview()
        case .close:
            closePreview()
        }
    }

    /// The saved file travels with a copy only while its bytes are still this capture.
    private static func matching(_ file: URL?, _ data: Data) -> URL? {
        guard let file, (try? Data(contentsOf: file)) == data else { return nil }
        return file
    }

    private func pin(_ image: CGImage, scale: CGFloat, data: Data) {
        var actions = CapturePinActions()
        actions.copy = { [weak self] in
            guard let self else { return }
            if system.writeClipboard(data, nil) {
                hud.message(String(localized: "Copied", table: "Tinykast"))
            } else {
                report(ScreenshotRequest.Failure.clipboardFailed)
            }
        }
        actions.saveAs = { [weak self] in
            guard let self,
                let url = system.chooseSaveFile(ScreenshotFileName.name(date: context.now(), timeZone: timeZone))
            else { return }
            do { try data.write(to: url, options: .atomic) } catch { report(error) }
        }
        hud.pin(image, scale: scale, actions: actions)
    }

    private func edit(_ image: CGImage, scale: CGFloat) {
        closeEditor = system.edit(image, scale) { [weak self] outcome in self?.finishEditing(outcome) }
        hud.note(.editor, open: true)
    }

    /// The editor stays open until its result is written, so a failed write loses no annotation.
    private func finishEditing(_ outcome: CaptureEditorOutcome) {
        guard closeEditor != nil, export == nil else { return }
        let document: AnnotationDocument
        var chosen: URL?
        var pins = false
        switch outcome {
        case .discard: return endEditing()
        case .close(let edited):
            guard edited.isDirty else { return endEditing() }
            return askToDiscard()
        case .copy(let edited), .save(let edited): document = edited
        case .pin(let edited):
            guard context.isEnabled(CaptureSwitch.pins) else { return }
            document = edited
            pins = true
        case .saveAs(let edited):
            guard let url = system.chooseSaveFile(ScreenshotFileName.name(date: context.now(), timeZone: timeZone))
            else { return }
            document = edited
            chosen = url
        }
        export = Task {
            do {
                let rendered = try await Self.render(document)
                try Task.checkCancellation()
                lastCapture = (rendered.data, document.scale)
                if pins {
                    endEditing()
                    pin(rendered.image, scale: document.scale, data: rendered.data)
                } else if case .copy = outcome {
                    guard system.writeClipboard(rendered.data, nil) else {
                        throw ScreenshotRequest.Failure.clipboardFailed
                    }
                    endEditing()
                    hud.message(String(localized: "Copied", table: "Tinykast"))
                } else {
                    let url =
                        if let chosen {
                            try await Self.write(rendered.data, to: chosen)
                        } else {
                            try await Self.save(rendered.data, in: folder(), date: context.now(), timeZone: timeZone)
                        }
                    try Task.checkCancellation()
                    endEditing()
                    let state = CapturePreview(kind: .screenshot, savedFile: url, hidden: hiddenActions)
                    if preferences.showsPreview {
                        showPreview(state, shot: (rendered.image, document.scale), data: rendered.data)
                    } else {
                        announce(state)
                    }
                }
            } catch {
                if !(error is CancellationError) { report(error) }
            }
            if !Task.isCancelled { export = nil }
        }
    }

    /// Our own dialog; with none to ask (no app running) the edits are kept.
    private func askToDiscard() {
        export = Task {
            hud.note(.dialog, open: true)
            let discard = await context.feedback.confirmDestructive(
                String(localized: "Discard this screenshot's edits?", table: "Tinykast"),
                String(localized: "It was not copied or saved yet.", table: "Tinykast"),
                String(localized: "Discard", table: "Tinykast"))
            hud.note(.dialog, open: false)
            guard !Task.isCancelled else { return }
            export = nil
            if discard { endEditing() }
        }
    }

    private func endEditing() {
        guard let close = closeEditor else { return }
        closeEditor = nil
        hud.note(.editor, open: false)
        close()
    }

    private func folder() throws -> URL {
        try preferences.folder.map { URL(filePath: $0, directoryHint: .isDirectory) } ?? system.desktop()
    }

    /// Only the text leaves: the picture stays in memory and is never written to disk.
    private func copyText(in image: CGImage, as read: CaptureTextRead) async throws {
        hud.progress(
            read == .code
                ? String(localized: "Reading code…", table: "Tinykast")
                : String(localized: "Recognizing text…", table: "Tinykast"))
        defer { hud.endProgress() }
        let count = system.clipboardChangeCount()
        var codes: [String] = []
        var text: String?
        if read.detectsCodes { codes = (try? await system.detectCodes(image)) ?? [] }
        try Task.checkCancellation()
        // A code found by the combined read wins, so the slower text pass is skipped.
        if read.recognisesText, read == .text || codes.isEmpty {
            guard let lines = try? await system.recognizeText(image) else {
                try Task.checkCancellation()
                throw ScreenshotRequest.Failure.recognitionFailed
            }
            text = ScreenText.join(lines)
        }
        try Task.checkCancellation()
        let value: String
        do {
            value = try read.value(text: text, codes: codes)
        } catch CaptureTextRead.Failure.noCode {
            throw ScreenshotRequest.Failure.noCode
        } catch {
            throw ScreenshotRequest.Failure.noText
        }
        // Whatever the user copied while the picture was read is theirs to keep.
        guard system.clipboardChangeCount() == count else { return }
        guard system.writeText(value) else { throw ScreenshotRequest.Failure.clipboardFailed }
        hud.endProgress()
        hud.showCopied(CaptureCopiedValue(value: value)) { [system] in system.open($0) }
    }

    @concurrent
    private static func png(_ image: CGImage, scale: CGFloat) async throws -> Data {
        do {
            return try AnnotationRenderer.png(image, scale: scale)
        } catch {
            throw ScreenshotRequest.Failure.encodingFailed
        }
    }

    @concurrent
    private static func render(_ document: AnnotationDocument) async throws -> (image: CGImage, data: Data) {
        do {
            let image = try AnnotationRenderer.image(document.finished())
            return (image, try AnnotationRenderer.png(image, scale: document.scale))
        } catch {
            throw ScreenshotRequest.Failure.encodingFailed
        }
    }

    @concurrent
    private static func decode(_ data: Data) async -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Save As writes where the save panel pointed, which already asked before replacing a file.
    @concurrent
    private static func write(_ data: Data, to url: URL) async throws -> URL {
        try data.write(to: url, options: .atomic)
        return url
    }

    @concurrent
    static func save(_ data: Data, in folder: URL, date: Date, timeZone: TimeZone) async throws -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var collision = 0
        while true {
            try Task.checkCancellation()
            let url = folder.appending(
                path: ScreenshotFileName.name(date: date, timeZone: timeZone, collision: collision))
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch CocoaError.fileWriteFileExists {
                collision += 1
            }
        }
    }
}
