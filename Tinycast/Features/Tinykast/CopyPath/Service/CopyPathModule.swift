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

    func stop() {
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
        case .failure(is CancellationError):
            return
        case .failure(let failure as TinykastFinderStatus.Failure) where failure == .refused:
            let open = String(localized: "Open System Settings", table: "Tinykast")
            let title = String(localized: "Allow Automation access for Finder.", table: "Tinykast")
            Task { [context, system] in
                if await context.feedback.confirm(title, nil, open) { system.openAutomationSettings() }
            }
        case .failure(let failure as TinykastFinderStatus.Failure) where failure == .timedOut:
            context.feedback.message(String(localized: "Finder did not answer.", table: "Tinykast"), .danger)
        case .failure:
            context.feedback.message(String(localized: "Unavailable", table: "Tinykast"), .danger)
        }
    }
}
