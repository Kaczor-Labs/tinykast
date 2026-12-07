import Foundation

/// The add-on's running half: device priority while a priority switch is on, and the noise control presses.
@MainActor
final class AudioModule: TinykastModule {
    let priority: AudioPriorityManager
    let noiseControl: NoiseControlCoordinator
    private let context: TinykastContext
    private var lifetime: UUID?
    private var valuesToken: UUID?

    init(
        _ context: TinykastContext, hal: any AudioPriorityHAL = CoreAudioPriorityHAL(),
        backend: NoiseControlBackend = .live,
        sleep: @escaping @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.context = context
        priority = AudioPriorityManager(
            transport: AudioPriorityTransport(hal: hal), store: AudioPriorityStore(values: context.values),
            now: context.now, sleep: sleep,
            report: { [feedback = context.feedback] in
                feedback.message(String(localized: "Couldn’t change the audio device", table: "Tinykast"), .danger)
            })
        noiseControl = NoiseControlCoordinator(backend: backend, feedback: context.feedback)
    }

    func start() {
        let identity = UUID()
        lifetime = identity
        valuesToken = context.values.observe { [weak self] in self?.reread(identity) }
        sync(identity, atLaunch: true)
    }

    func stop(reason: TinykastStopReason) {
        lifetime = nil
        if let valuesToken { context.values.removeObserver(valuesToken) }
        valuesToken = nil
        priority.stop()
        noiseControl.stop()
    }

    private var enabled: Set<AudioPriorityDevice.Direction> {
        Set(AudioPriorityDevice.Direction.allCases.filter { context.isEnabled(AudioAddon.switchID(for: $0)) })
    }

    func switchesChanged() {
        guard let lifetime else { return }
        sync(lifetime)
    }

    private func sync(_ identity: UUID, atLaunch: Bool = false) {
        guard lifetime == identity else { return }
        priority.update(enabled: enabled, atLaunch: atLaunch)
    }

    /// Hops first, so the several values one change writes are all stored before the lists are read back.
    private func reread(_ identity: UUID) {
        Task { @MainActor [weak self] in
            guard let self, self.lifetime == identity else { return }
            self.priority.update(enabled: self.enabled)
        }
    }
}
