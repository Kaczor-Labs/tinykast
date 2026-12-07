import Foundation

/// Runs noise control presses one after another, and says in the HUD what each one did.
@MainActor
final class NoiseControlCoordinator {
    private let backend: NoiseControlBackend
    private let feedback: TinykastFeedback
    private var generation = 0
    private(set) var work: Task<Void, Never>?

    init(backend: NoiseControlBackend, feedback: TinykastFeedback) {
        self.backend = backend
        self.feedback = feedback
    }

    func run(_ request: NoiseControlRequest) {
        work = Task { [weak self, backend, generation, previous = work] in
            await previous?.value
            guard self?.generation == generation else { return }
            do {
                let outcome = try await NoiseControlSwitcher.run(request, backend: backend)
                guard let self, self.generation == generation else { return }
                self.feedback.message(outcome.mode.title, .success)
            } catch let error as NoiseControlError {
                guard let self, self.generation == generation else { return }
                self.feedback.message(error.message, .danger)
            } catch is CancellationError {
            } catch {
                guard let self, self.generation == generation else { return }
                self.feedback.message(String(localized: "Unavailable", table: "Tinykast"), .danger)
            }
        }
    }

    /// A press still queued or mid-switch reports nothing once its switch is off.
    func stop() {
        generation += 1
        work?.cancel()
        work = nil
    }
}

extension NoiseControlMode {
    var title: String {
        switch self {
        case .off: String(localized: "Off", table: "Tinykast")
        case .noiseCancellation: String(localized: "Noise Cancellation", table: "Tinykast")
        case .transparency: String(localized: "Transparency", table: "Tinykast")
        case .adaptive: String(localized: "Adaptive", table: "Tinykast")
        }
    }
}

extension NoiseControlError {
    var message: String {
        switch self {
        case .bluetoothPermissionDenied:
            String(localized: "Allow Bluetooth for Tinykast in System Settings", table: "Tinykast")
        case .noCapableHeadset:
            String(localized: "No AirPods or Beats with noise control are connected", table: "Tinykast")
        case .modeUnsupported(let mode):
            String(localized: "\(mode.title) is not available on these headphones", table: "Tinykast")
        case .requiresBothEars(let mode):
            String(localized: "Put your headphones on to use \(mode.title)", table: "Tinykast")
        case .channelUnavailable:
            String(localized: "Couldn’t switch the noise control mode", table: "Tinykast")
        case .verificationTimedOut(let mode, _):
            String(localized: "Couldn’t switch to \(mode.title)", table: "Tinykast")
        }
    }
}
