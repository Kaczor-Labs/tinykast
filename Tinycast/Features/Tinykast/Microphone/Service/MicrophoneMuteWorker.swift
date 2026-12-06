// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's mic mute service: one serial queue, one handoff per burst.

import Foundation
import Synchronization

/// Runs every CoreAudio call of the mute on one serial queue, so a held device never stalls main.
final class MicrophoneMuteWorker: Sendable {
    struct Report: Equatable, Sendable {
        let outcome: MicrophoneMuteEngine.Outcome
        /// The request this answers; nil for a sweep a hardware notice started.
        let request: UInt64?
    }

    struct Environment: Sendable {
        var clock: @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        /// Nil runs work on the worker's own queue; a suite passes its own to step it.
        var enqueue: (@Sendable (@escaping @Sendable () -> Void) -> Void)?
        var after: (@Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void)?
        let save: @Sendable (_ wanted: Bool, _ records: Data?) -> Void
        let report: @Sendable (Report) -> Void
    }

    private struct Work {
        var engine: MicrophoneMuteEngine
        var isListening = false
        var isStopped = false
        var retryDue: TimeInterval?
    }

    private struct Pending {
        var isQueued = false
        var relisten = false
    }

    static let stopTimeout: TimeInterval = 2

    private let queue = DispatchQueue(label: "tinykast.microphone-mute", qos: .userInitiated)
    private let work: Mutex<Work>
    private let pending = Mutex(Pending())
    private let audio: any MicrophoneAudioAccess
    private let environment: Environment

    init(audio: any MicrophoneAudioAccess, wanted: Bool, saved: Data?, environment: Environment) {
        self.audio = audio
        self.environment = environment
        work = Mutex(Work(engine: MicrophoneMuteEngine(wanted: wanted, saved: saved)))
    }

    /// Enforces a mute kept across a relaunch, and gives back what an earlier run still owes.
    func start() {
        enqueue { [self] in
            guard work.withLock({ !$0.engine.isIdle }) else { return }
            sweep(request: nil)
        }
    }

    func request(muted: Bool, unmuteUntracked: Bool, id: UInt64) {
        enqueue { [self] in
            work.withLock { $0.engine.request(muted: muted) }
            sweep(request: id, unmuteUntracked: unmuteUntracked)
        }
    }

    /// Gives every owned input back, then drops the listeners: an off switch strands no microphone.
    func stop(id: UInt64) {
        let done = DispatchSemaphore(value: 0)
        enqueue { [self] in
            defer { done.signal() }
            if work.withLock({ $0.engine.wanted }) {
                work.withLock { $0.engine.request(muted: false) }
                sweep(request: id)
            }
            work.withLock { work in
                work.isStopped = true
                work.isListening = false
            }
            audio.stopListening()
        }
        // A quit must not outrun the restore, or the input stays silent with nothing left to open it.
        if environment.enqueue == nil { _ = done.wait(timeout: .now() + Self.stopTimeout) }
    }

    private func enqueue(_ block: @escaping @Sendable () -> Void) {
        if let enqueue = environment.enqueue { enqueue(block) } else { queue.async(execute: block) }
    }

    private func noticed(_ notice: MicrophoneNotice) {
        let isFirst = pending.withLock { pending in
            if notice != .control { pending.relisten = true }
            defer { pending.isQueued = true }
            return !pending.isQueued
        }
        guard isFirst else { return }
        enqueue { [self] in
            let relisten = pending.withLock { pending in
                defer { pending = Pending() }
                return pending.relisten
            }
            sweep(request: nil, relisten: relisten)
        }
    }

    private func sweep(request: UInt64?, unmuteUntracked: Bool = false, relisten: Bool = false) {
        let now = environment.clock()
        let result = work.withLock { work -> (MicrophoneMuteEngine.Outcome, Bool, Data?, TimeInterval?)? in
            guard !work.isStopped else { return nil }
            let (outcome, inputs) = work.engine.sweep(audio, unmuteUntracked: unmuteUntracked, now: now)
            if work.engine.isIdle {
                if work.isListening { audio.stopListening() }
                work.isListening = false
            } else if !work.isListening || relisten {
                // Registrations die with the audio daemon and with a device, so they are rebuilt whole.
                audio.listen(to: inputs, on: queue) { [weak self] in self?.noticed($0) }
                work.isListening = true
            }
            var retryIn: TimeInterval?
            if let due = outcome.retryAt, work.retryDue.map({ due < $0 }) ?? true {
                work.retryDue = due
                retryIn = max(0, due - now)
            }
            return (outcome, work.engine.wanted, work.engine.saved, retryIn)
        }
        guard let (outcome, wanted, saved, retryIn) = result else { return }
        environment.save(wanted, saved)
        environment.report(Report(outcome: outcome, request: request))
        guard let retryIn else { return }
        let retry: @Sendable () -> Void = { [weak self] in
            self?.work.withLock { $0.retryDue = nil }
            self?.noticed(.control)
        }
        if let after = environment.after {
            after(retryIn, retry)
        } else {
            queue.asyncAfter(deadline: .now() + retryIn, execute: retry)
        }
    }
}
