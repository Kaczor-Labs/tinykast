import Foundation

/// One command at a time: a new run cancels the last, and every result is one HUD message.
@MainActor
final class SmallCommandsModule: TinykastModule {
    enum Action: Sendable { case password, airDrop }

    private let context: TinykastContext
    private let system: SmallCommandsSystem
    private var airDrop: AirDropService?
    private(set) var commandTask: Task<Void, Never>?
    private var operation = UUID()
    private(set) var isRunning = false

    init(context: TinykastContext, system: SmallCommandsSystem) {
        self.context = context
        self.system = system
    }

    func start() { isRunning = true }

    func stop(reason: TinykastStopReason) {
        guard isRunning else { return }
        isRunning = false
        cancelRun()
        airDrop = nil
    }

    func run(_ action: Action) {
        guard isRunning else { return }
        cancelRun()
        switch action {
        case .password:
            show(Result { try copyPassword() })
        case .airDrop:
            if airDrop == nil { airDrop = system.makeAirDrop() }
            let operation = operation
            commandTask = Task { [weak self] in
                let result: Result<String, any Error>
                do {
                    result = .success(try await self?.shareSelection() ?? "")
                } catch {
                    result = .failure(error)
                }
                guard let self, !Task.isCancelled, isRunning, self.operation == operation else { return }
                commandTask = nil
                show(result)
            }
        }
    }

    private func cancelRun() {
        commandTask?.cancel()
        commandTask = nil
        airDrop?.stop()
        operation = UUID()
    }

    /// The password itself is never shown: the message only says it was copied.
    private func copyPassword() throws -> String {
        let password = try RandomPasswordEngine.make(randomBytes: system.randomBytes)
        context.services.prepareClipboardWrite()
        guard let changeCount = system.copySecret(password) else { throw SmallCommandsFailure.copyFailed }
        context.services.didWriteClipboard(changeCount)
        return String(localized: "Password Copied", table: "Tinykast")
    }

    private func shareSelection() async throws -> String {
        guard let airDrop else { throw CancellationError() }
        switch try await airDrop.shareSelection() {
        case .sent(let count): return String(localized: "Files sent: \(count)", table: "Tinykast")
        case .cancelled: throw SmallCommandsFailure.airDropCancelled
        case .noSelection: throw SmallCommandsFailure.nothingSelected
        case .unavailable: throw SmallCommandsFailure.airDropUnavailable
        }
    }

    private func show(_ result: Result<String, any Error>) {
        switch result {
        case .success(let text):
            context.feedback.message(text, .success)
        case .failure(is CancellationError):
            return
        case .failure(let error):
            let text = (error as? SmallCommandsFailure)?.errorDescription
                ?? String(localized: "Unavailable", table: "Tinykast")
            context.feedback.message(text, .danger)
        }
    }
}
