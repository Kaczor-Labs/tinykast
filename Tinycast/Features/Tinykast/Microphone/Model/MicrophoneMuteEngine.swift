// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 5cf72043's mic mute service: the volume goes to zero with the switch.

import Foundation

/// Which inputs the mute owns, what each had before, and what one sweep does about it.
struct MicrophoneMuteEngine: Sendable {
    /// What an input had before the mute took it, by control; nil for a control it lacked.
    struct Record: Codable, Equatable, Sendable {
        var mute: [MicrophoneInput.Level]?
        var volume: [MicrophoneInput.Level]?

        var isValid: Bool {
            (mute != nil || volume != nil) && [mute, volume].compactMap { $0 }.allSatisfy(MicrophoneInput.valid)
        }
    }

    struct Outcome: Equatable, Sendable {
        var isMuted = false
        var failures: [MicrophoneInput.Failure] = []
        /// When an input held back by its retry limit is due again.
        var retryAt: TimeInterval?
    }

    private(set) var wanted: Bool
    private(set) var records: [String: Record] = [:]
    private var retries: [String: MicrophoneRetry] = [:]
    private var hasInvalidSave = false

    init(wanted: Bool, saved: Data?) {
        self.wanted = wanted
        guard let saved else { return }
        if let decoded = try? JSONDecoder().decode([String: Record].self, from: saved),
            decoded.allSatisfy({ !$0.key.isEmpty && $0.value.isValid })
        {
            records = decoded
        } else {
            hasInvalidSave = true
        }
    }

    var saved: Data? { records.isEmpty ? nil : try? JSONEncoder().encode(records) }

    /// Nothing to enforce and nothing owed back, so nothing needs to listen.
    var isIdle: Bool { !wanted && records.isEmpty }

    mutating func request(muted: Bool) {
        wanted = muted
        retries = [:]
    }

    mutating func sweep(
        _ audio: any MicrophoneAudioAccess, unmuteUntracked: Bool = false, now: TimeInterval
    ) -> (outcome: Outcome, inputs: [MicrophoneInput]) {
        var outcome = Outcome()
        if hasInvalidSave {
            hasInvalidSave = false
            outcome.failures.append(.invalidSavedLevels)
        }
        let inventory = audio.inputs()
        if let failure = inventory.failure {
            outcome.failures.append(failure)
            return (outcome, [])
        }
        if inventory.inputs.isEmpty, wanted { outcome.failures.append(.noInputs) }
        for input in inventory.inputs {
            do {
                if wanted {
                    try mute(input, audio, now: now, outcome: &outcome)
                } else if records[input.uid] != nil || unmuteUntracked {
                    try restore(input, audio)
                }
            } catch {
                outcome.failures.append(error)
            }
        }
        let current = audio.inputs().inputs
        if !wanted { forgetRestored(current) }
        outcome.isMuted = !current.isEmpty && current.allSatisfy(\.isSilenced)
        return (outcome, current)
    }

    private mutating func mute(
        _ input: MicrophoneInput, _ audio: any MicrophoneAudioAccess, now: TimeInterval, outcome: inout Outcome
    ) throws(MicrophoneInput.Failure) {
        let owned = records[input.uid] != nil
        if input.isSilenced {
            // Ours and holding, or one the user silenced, which is never ours to open later.
            if owned { retries[input.uid]?.sawSilence(at: now) }
            return
        }
        guard !input.mute.isEmpty || MicrophoneInput.valid(input.volume) else { throw .unsupported(input.uid) }
        if owned {
            var retry = retries[input.uid] ?? MicrophoneRetry()
            guard retry.allows(at: now) else {
                if retry.isTimed { outcome.retryAt = min(outcome.retryAt ?? .infinity, retry.notBefore) }
                return
            }
            retry.wrote(at: now)
            retries[input.uid] = retry
        } else {
            records[input.uid] = Record(
                mute: input.mute.isEmpty ? nil : input.mute,
                volume: MicrophoneInput.savable(input.volume) ? input.volume : nil)
        }
        try silence(input, audio)
    }

    private func silence(
        _ input: MicrophoneInput, _ audio: any MicrophoneAudioAccess
    ) throws(MicrophoneInput.Failure) {
        var switchFailure: MicrophoneInput.Failure?
        if input.mute.contains(where: { $0.value == 0 }) {
            do {
                try audio.write(input.mute.map { .init(element: $0.element, value: 1) }, control: .mute, on: input)
            } catch {
                switchFailure = error
            }
        }
        if MicrophoneInput.valid(input.volume) {
            try audio.write(input.volume.map { .init(element: $0.element, value: 0) }, control: .volume, on: input)
        } else if let switchFailure {
            throw switchFailure
        }
    }

    private func restore(
        _ input: MicrophoneInput, _ audio: any MicrophoneAudioAccess
    ) throws(MicrophoneInput.Failure) {
        guard let record = records[input.uid] else {
            // An explicit unmute opens a switch it never closed; a level it never saved stays.
            if input.mute.contains(where: { $0.value != 0 }) {
                try audio.write(input.mute.map { .init(element: $0.element, value: 0) }, control: .mute, on: input)
            }
            return
        }
        for (saved, current, control) in [
            (record.mute, input.mute, MicrophoneInput.Control.mute), (record.volume, input.volume, .volume),
        ] {
            guard let saved else { continue }
            guard Set(saved.map(\.element)) == Set(current.map(\.element)) else {
                throw .changedControls(input.uid)
            }
            if saved != current { try audio.write(saved, control: control, on: input) }
        }
    }

    private mutating func forgetRestored(_ inputs: [MicrophoneInput]) {
        for input in inputs {
            guard let record = records[input.uid],
                record.mute.map({ $0 == input.mute }) ?? true, record.volume.map({ $0 == input.volume }) ?? true
            else { continue }
            records[input.uid] = nil
        }
    }
}
