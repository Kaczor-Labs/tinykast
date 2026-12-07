import Foundation

/// One run at a time: a new run cancels the last, and every result is one HUD message.
@MainActor
final class CopyPathModule: TinykastModule {
    private let context: TinykastContext
    private let system: CopyPathSystem
    private(set) var runTask: Task<Void, Never>?
    private var operation = UUID()
    private var isRunning = false

    init(context: TinykastContext, system: CopyPathSystem) {
        self.context = context
        self.system = system
    }

    func start() { isRunning = true }

    func stop(reason: TinykastStopReason) {
        isRunning = false
        runTask?.cancel()
        runTask = nil
        operation = UUID()
    }

    func run(_ format: CopyPathFormat) {
        guard isRunning else { return }
        runTask?.cancel()
        let operation = UUID()
        self.operation = operation
        guard system.finderIsFront() else {
            return context.feedback.message(String(localized: "Select files in Finder first.", table: "Tinykast"), .danger)
        }
        runTask = Task { [weak self, system] in
            let result: Result<[URL], any Error>
            do {
                result = .success(try await system.files())
            } catch {
                result = .failure(error)
            }
            guard let self, !Task.isCancelled, isRunning, self.operation == operation else { return }
            runTask = nil
            finish(result, format: format)
        }
    }

    private func finish(_ result: Result<[URL], any Error>, format: CopyPathFormat) {
        switch result {
        case .success(let urls):
            guard let text = format.text(for: urls) else {
                return context.feedback.message(
                    String(localized: "Select files in Finder first.", table: "Tinykast"), .danger)
            }
            context.services.prepareClipboardWrite()
            guard system.copy(text) else {
                return context.feedback.message(
                    String(localized: "Could not copy to the clipboard.", table: "Tinykast"), .danger)
            }
            let count = urls.count(where: \.isFileURL)
            context.feedback.message(
                count == 1
                    ? String(localized: "Copied path", table: "Tinykast")
                    : String(localized: "Copied paths: \(count)", table: "Tinykast"), .success)
        case .failure(let error):
            TinykastFinder.reportFailure(error, feedback: context.feedback, openSettings: system.openAutomationSettings)
        }
    }
}
