// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's recorder session: start order, then stop, drain and finish.

import AppKit
import AVFoundation
import ScreenCaptureKit

/// One recording: the stream, the optional microphone and the writer they feed on one serial queue.
@MainActor
final class ScreenRecordingCapture: RecordingCapture {
    private let session: RecordingSession
    private var systemPauses: [NotificationToken] = []

    private init(session: RecordingSession) {
        self.session = session
    }

    static func start(_ target: RecordingTarget, _ options: RecordingOptions, _ file: URL, excluded: Set<UInt32>,
                      ended: @escaping @MainActor (any Error) -> Void) async throws -> any RecordingCapture {
        let capture = ScreenRecordingCapture(
            session: try await RecordingSession.open(target, options, file, excluded: excluded, ended: ended))
        // A stream does not outlive sleep or a user switch, so both end the recording as it is.
        let center = NSWorkspace.shared.notificationCenter
        capture.systemPauses = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
            .map { name in
                NotificationToken(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { ended(RecordingTarget.Failure.captureFailed) }
                }, center: center)
            }
        return capture
    }

    func stop() async throws {
        systemPauses = []
        try await session.close()
    }

    func setPaused(_ paused: Bool) { session.setPaused(paused) }

    func exclude(_ windows: Set<UInt32>) async { await session.exclude(windows) }

    var droppedMicrophone: Bool { session.droppedMicrophone }
}

struct RecordingSession: Sendable {
    private let queue: DispatchQueue
    private let writer: RecordingWriter
    private let engine: RecordingCaptureEngine
    private let microphone: RecordingMicrophone?
    let droppedMicrophone: Bool

    @concurrent
    static func open(_ target: RecordingTarget, _ options: RecordingOptions, _ file: URL, excluded: Set<UInt32>,
                     ended: @escaping @MainActor (any Error) -> Void) async throws -> RecordingSession {
        let source = try await RecordingCaptureEngine.source(
            target, systemAudio: options.systemAudio, frameRate: options.frameRate, excluded: excluded)
        let writer = try RecordingWriter(
            url: file, width: source.configuration.width, height: source.configuration.height,
            codec: options.codec, systemAudio: options.systemAudio, microphone: options.microphone,
            frameRate: options.frameRate,
            onFailure: { Task { @MainActor in ended(RecordingTarget.Failure.captureFailed) } })
        guard writer.start() else { throw RecordingTarget.Failure.captureFailed }
        let queue = DispatchQueue(label: "tinykast.capture.recording", qos: .userInitiated)
        let engine = RecordingCaptureEngine(
            queue: queue,
            onSample: { sample, kind in writer.append(sample, kind: kind) },
            onStop: { error in Task { @MainActor in ended(error) } })
        do {
            try await engine.start(
                filter: source.filter, configuration: source.configuration, displayID: source.displayID
            ) { time in
                queue.sync { writer.beginSession(at: time) }
            }
        } catch {
            writer.cancel()
            throw error
        }
        var microphone: RecordingMicrophone?
        if options.microphone {
            let capture = RecordingMicrophone(queue: queue) { writer.append($0, kind: .microphone) }
            if await capture.start() { microphone = capture }
        }
        return RecordingSession(
            queue: queue, writer: writer, engine: engine, microphone: microphone,
            droppedMicrophone: options.microphone && microphone == nil)
    }

    /// The press's host time travels with it, so samples either side of it land on the right side.
    func setPaused(_ paused: Bool) {
        let time = CMClockGetTime(CMClockGetHostTimeClock())
        queue.async { writer.setPaused(paused, at: time) }
    }

    func exclude(_ windows: Set<UInt32>) async { await engine.exclude(windows) }

    /// The stop time is read first, so the file is as long as the recording felt.
    @concurrent
    func close() async throws {
        let end = CMClockGetTime(CMClockGetHostTimeClock())
        await engine.stop()
        await microphone?.stop()
        queue.sync {}
        guard await writer.finish(at: end) else { throw RecordingTarget.Failure.captureFailed }
    }
}
