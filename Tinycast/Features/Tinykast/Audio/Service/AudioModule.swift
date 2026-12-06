import Foundation
import Observation

/// The add-on's running half: device priority while a priority switch is on, and the noise control presses.
@MainActor
final class AudioModule: TinykastModule {
    let priority: AudioPriorityManager
    let noiseControl: NoiseControlCoordinator
    private let context: TinykastContext
    private var lifetime: UUID?

    init(
        _ context: TinykastContext, hal: any AudioPriorityHAL = CoreAudioPriorityHAL(),
        backend: NoiseControlBackend = .live
    ) {
        self.context = context
        priority = AudioPriorityManager(
            transport: AudioPriorityTransport(hal: hal), store: AudioPriorityStore(preferences: context.preferences),
            now: context.now,
            report: { [feedback = context.feedback] in
                feedback.message(String(localized: "Couldn’t change the audio device", table: "Tinykast"), .danger)
            })
        noiseControl = NoiseControlCoordinator(backend: backend, feedback: context.feedback)
    }

    func start() {
        let identity = UUID()
        lifetime = identity
        sync(identity, atLaunch: true)
    }

    func stop() {
        lifetime = nil
        priority.stop()
        noiseControl.stop()
    }

    /// Tracks the two priority switches and the stored lists, which Settings edits from its own process.
    private func sync(_ identity: UUID, atLaunch: Bool = false) {
        let enabled = withObservationTracking {
            _ = context.preferences.revision
            return Set(AudioPriorityDevice.Direction.allCases.filter { context.isEnabled(AudioAddon.switchID(for: $0)) })
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.lifetime == identity else { return }
                self.sync(identity)
            }
        }
        priority.update(enabled: enabled, atLaunch: atLaunch)
    }
}
