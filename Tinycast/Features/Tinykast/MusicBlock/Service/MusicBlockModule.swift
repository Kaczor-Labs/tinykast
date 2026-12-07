// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint
// Adapted from Vorssaint 89d2626's music launch blocker: quitting a launch a media key started.

import Foundation

@MainActor
final class MusicBlockModule: TinykastModule {
    private let context: TinykastContext
    private let system: MusicBlockSystem
    private var trigger = MusicLaunchTrigger()
    private var tapToken: UUID?
    private var watch: AnyObject?
    private var armedKey: TinykastMediaKey.Key?
    private(set) var resuming: Task<Void, Never>?

    init(context: TinykastContext, system: MusicBlockSystem) {
        self.context = context
        self.system = system
    }

    func start() {
        guard tapToken == nil else { return }
        tapToken = context.subscribe(TinykastTap(
            switchID: MusicBlockAddon.switchID, mask: TinykastTapPolicy.mask(rawType: TinykastMediaKey.eventType),
            handler: .observe { [weak self] event in self?.noted(event.mediaKey, timestamp: event.timestamp) },
            reset: { [weak self] in self?.trigger.reset() }))
        watch = system.watch(
            { [weak self] in self?.launched($0) }, { [weak self] in self?.heard($0, state: $1) })
    }

    func stop(reason: TinykastStopReason) {
        guard let tapToken else { return }
        context.unsubscribe(tapToken)
        self.tapToken = nil
        watch = nil
        resuming?.cancel()
        resuming = nil
        trigger = MusicLaunchTrigger()
    }

    func heard(_ announcement: String, state: String?) {
        guard let player = LastPlayer.playing(announcement: announcement, state: state) else { return }
        context.values.set(player.bundleID, for: MusicBlockAddon.lastPlayerKey)
    }

    func noted(_ key: TinykastMediaKey?, timestamp: UInt64) {
        guard let key, MusicLaunchPolicy.arms(key),
            let keyAt = MusicLaunchPolicy.uptime(eventTimestamp: timestamp)
        else { return }
        armedKey = key.key
        trigger.arm(at: keyAt, musicRunning: system.isMusicRunning())
    }

    func launched(_ launch: MusicBlockLaunch) {
        guard
            trigger.judge(
                bundleID: launch.bundleID, processID: launch.processID, now: system.uptime(),
                gestureAge: system.gestureAge(), tapLive: context.isTapLive)
        else { return }
        if launch.quit() {
            resumeLastPlayer()
        } else {
            context.feedback.message(String(localized: "Couldn't stop Apple Music opening", table: "Tinykast"), .danger)
        }
    }

    private func resumeLastPlayer() {
        guard context.isEnabled(MusicBlockAddon.resumeSwitchID),
            let player = LastPlayer.resume(context.values.string(MusicBlockAddon.lastPlayerKey), after: armedKey),
            let pid = system.processID(player.bundleID)
        else { return }
        resuming?.cancel()
        resuming = Task { [weak self, play = system.play] in
            let outcome = await play(player, pid)
            guard outcome != .played, !Task.isCancelled, let self else { return }
            let text =
                outcome == .refused
                ? String(localized: "Allow Automation access for \(player.name).", table: "Tinykast")
                : String(localized: "Couldn't resume \(player.name).", table: "Tinykast")
            context.feedback.message(text, .danger)
        }
    }
}
