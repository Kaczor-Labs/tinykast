// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint faada18d's Finder cut and paste: take ⌘V, check on main, replay.

import Foundation
import Synchronization

/// Plain ⌘V in Finder with a copied image saves it there as a PNG; anything else gets ⌘V back.
@MainActor
final class PasteImageController {
    private final class TapState: Sendable {
        let gate = Mutex(PasteImageGate())
    }

    static func text(for failure: PasteImageFailure) -> String {
        switch failure {
        case .noFolder: String(localized: "Open a folder to paste the image.", table: "Tinykast")
        case .automationRefused: String(localized: "Allow Automation access for Finder.", table: "Tinykast")
        case .finderSilent: String(localized: "Finder did not answer.", table: "Tinykast")
        case .unreadable: String(localized: "The copied image could not be read.", table: "Tinykast")
        case .tooLarge: String(localized: "The copied image is too large.", table: "Tinykast")
        case .notSaved: String(localized: "The image could not be saved here.", table: "Tinykast")
        }
    }

    private let context: TinykastContext
    private let system: PasteImageSystem
    private let state = TapState()
    private var isRunning = false
    private(set) var work: Task<Void, Never>?

    init(context: TinykastContext, system: PasteImageSystem) {
        self.context = context
        self.system = system
    }

    /// `cutHolds` says the cut-and-paste handler already took this key, so it is not a paste to check.
    func start(cutHolds: @escaping @Sendable (UInt16) -> Bool) -> TinykastTap {
        isRunning = true
        relayout()
        refreshFinder()
        return TinykastTap(
            switchID: FinderToolsAddon.pasteImageSwitchID, mask: TinykastTapPolicy.mask(for: [.keyDown, .keyUp]),
            handler: .synchronous { [state, weak self] type, event in
                let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
                if type == .keyDown, cutHolds(UInt16(truncatingIfNeeded: keyCode)) { return .pass }
                let verdict = state.gate.withLock { gate in
                    guard type == .keyDown else { return gate.keyUp(keyCode: keyCode) }
                    return gate.keyDown(
                        keyCode: keyCode, flags: event.flags,
                        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                }
                switch verdict {
                case .pass: return .pass
                case .swallow: return .swallow
                case .check(let pid):
                    Task { @MainActor [weak self] in self?.paste(finderPID: pid) }
                    return .swallow
                }
            },
            reset: { [weak self] in self?.dropHeldKey() })
    }

    func stop() {
        isRunning = false
        work?.cancel()
        work = nil
        state.gate.withLock { $0 = PasteImageGate() }
    }

    func relayout() {
        let keyCode = PasteImagePolicy.keyCode(commandCharacter: system.commandCharacter)
        state.gate.withLock { $0.keyCode = keyCode }
    }

    func refreshFinder() {
        let pid = system.frontFinder()
        state.gate.withLock { $0.finderPID = pid }
    }

    /// Events were lost, so a held key's key-up may never come.
    private func dropHeldKey() {
        refreshFinder()
        state.gate.withLock { $0.holdsKey = false }
    }

    private func paste(finderPID pid: Int32) {
        guard isRunning else { return }
        let keyCode = state.gate.withLock { $0.keyCode }
        guard system.frontFinder() == pid, PasteImagePolicy.accepts(types: system.clipboardTypes()) else {
            return replay(keyCode)
        }
        let date = context.now()
        work = Task { [weak self, system] in
            let focus = await system.focus()
            guard let self, !Task.isCancelled, isRunning else { return }
            guard system.frontFinder() == pid, !PasteImagePolicy.passesThrough(focus: focus, finderPID: pid),
                let clip = system.clipboardImage()
            else { return replay(keyCode) }
            let failure = await system.save(clip, date)
            guard !Task.isCancelled, isRunning else { return }
            finish(failure: failure)
        }
    }

    private func replay(_ keyCode: Int) {
        system.replay(keyCode)
        finish()
    }

    private func finish(failure: PasteImageFailure? = nil) {
        work = nil
        state.gate.withLock { $0.isSaving = false }
        guard let failure else { return }
        guard failure == .automationRefused else {
            return context.feedback.message(Self.text(for: failure), .danger)
        }
        Task { [context, system] in
            let open = String(localized: "Open System Settings", table: "Tinykast")
            if await context.feedback.confirm(Self.text(for: failure), nil, open) { system.openAutomationSettings() }
        }
    }
}
