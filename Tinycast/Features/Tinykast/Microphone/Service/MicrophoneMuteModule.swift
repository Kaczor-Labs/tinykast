import CoreGraphics
import Foundation
import Observation

@MainActor
final class MicrophoneMuteModule: TinykastModule {
    nonisolated static let mutedKey = "microphone.muted"
    nonisolated static let restoreKey = "microphone.muted.restore"

    private(set) var isMuted = false
    private let context: TinykastContext
    private let worker: MicrophoneMuteWorker
    private let remap: @MainActor (Bool) -> Void
    private var wanted: Bool
    private var subscription: UUID?
    private var lastRequest: UInt64 = 0
    private var isRemapped = false

    init(
        context: TinykastContext, audio: any MicrophoneAudioAccess, remap: @escaping @MainActor (Bool) -> Void,
        environment: (MicrophoneMuteWorker.Environment) -> MicrophoneMuteWorker.Environment = { $0 }
    ) {
        self.context = context
        self.remap = remap
        let values = context.values.writer()
        wanted = context.values.bool(Self.mutedKey)
        let feedback = context.feedback
        let relay = Relay()
        worker = MicrophoneMuteWorker(
            audio: audio, wanted: wanted, saved: context.values.data(Self.restoreKey),
            environment: environment(.init(
                save: { wanted, records in
                    values.update {
                        $0.set(wanted, for: Self.mutedKey)
                        $0.set(records, for: Self.restoreKey)
                    }
                },
                report: { report in
                    Task { @MainActor in
                        if let module = relay.module {
                            module.received(report)
                        } else if report.request != nil, !report.outcome.failures.isEmpty {
                            feedback.message(Self.restoreFailed, .danger)
                        }
                    }
                })))
        relay.module = self
    }

    /// The worker outlives a stopped module by one report, which then has nobody to find.
    @MainActor
    private final class Relay {
        weak var module: MicrophoneMuteModule?
    }

    func start() {
        guard subscription == nil else { return }
        subscription = context.subscribe(TinykastTap(
            switchID: MicrophoneAddon.switchID,
            mask: TinykastTapPolicy.mask(for: [.keyDown, .keyUp]),
            handler: .synchronous { [weak self] type, event in
                let action = MicrophoneKeyPolicy.action(
                    keyCode: event.getIntegerValueField(.keyboardEventKeycode), flags: event.flags,
                    isDown: type == .keyDown, isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0)
                if action == .toggle { Task { @MainActor [weak self] in self?.toggle() } }
                return action == .pass ? .pass : .swallow
            }))
        worker.start()
        followTap()
    }

    func stop(reason: TinykastStopReason) {
        guard let subscription else { return }
        context.unsubscribe(subscription)
        self.subscription = nil
        setRemapped(false)
        wanted = false
        lastRequest += 1
        worker.stop(id: lastRequest)
    }

    func toggle() { setMuted(!wanted) }

    func setMuted(_ muted: Bool) {
        guard subscription != nil else { return }
        wanted = muted
        lastRequest += 1
        worker.request(muted: muted, unmuteUntracked: !muted, id: lastRequest)
    }

    /// The 🎤 key is taken only while the tap can catch its F20; otherwise Dictation keeps it.
    private func followTap() {
        guard subscription != nil else { return }
        let isLive = withObservationTracking {
            context.isTapLive
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.followTap() }
        }
        setRemapped(isLive)
    }

    private func setRemapped(_ wanted: Bool) {
        guard wanted != isRemapped else { return }
        isRemapped = wanted
        remap(wanted)
    }

    private func received(_ report: MicrophoneMuteWorker.Report) {
        guard subscription != nil else {
            if report.request != nil, !report.outcome.failures.isEmpty {
                context.feedback.message(Self.restoreFailed, .danger)
            }
            return
        }
        isMuted = report.outcome.isMuted
        // Only the newest request speaks: a notice's sweep and a superseded press stay quiet.
        guard report.request == lastRequest else { return }
        if let failure = report.outcome.failures.first {
            context.feedback.message(Self.message(for: failure, muting: wanted), .danger)
        } else {
            let text =
                isMuted
                ? String(localized: "Microphone Muted", table: "Tinykast")
                : String(localized: "Microphone Unmuted", table: "Tinykast")
            context.feedback.message(text, .success)
        }
    }

    private static var restoreFailed: String {
        String(localized: "Couldn't restore every microphone", table: "Tinykast")
    }

    private static func message(for failure: MicrophoneInput.Failure, muting: Bool) -> String {
        if failure == .noInputs { return String(localized: "No microphone to mute", table: "Tinykast") }
        return muting ? String(localized: "Couldn't mute every microphone", table: "Tinykast") : restoreFailed
    }
}
