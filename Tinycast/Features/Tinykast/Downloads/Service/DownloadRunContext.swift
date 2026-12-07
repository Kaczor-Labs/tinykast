import Foundation

struct DownloadRunContext: Sendable {
    let destination: URL
    let tools: ToolLocator
    private let progress: @MainActor @Sendable (DownloadProgress) -> Void
    private let detail: @MainActor @Sendable (String) -> Void
    private let title: @MainActor @Sendable (String) -> Void

    init(
        destination: URL, tools: ToolLocator,
        report: @escaping @MainActor @Sendable (DownloadProgress) -> Void = { _ in },
        detail: @escaping @MainActor @Sendable (String) -> Void = { _ in },
        title: @escaping @MainActor @Sendable (String) -> Void = { _ in }
    ) {
        self.destination = destination
        self.tools = tools
        progress = report
        self.detail = detail
        self.title = title
    }

    /// The media's own name, once the tool knows it, in place of the link the job was queued with.
    @MainActor
    func name(_ value: String) {
        guard !Task.isCancelled, !value.isEmpty else { return }
        title(value)
    }

    @MainActor
    func report(_ value: DownloadProgress) {
        guard !Task.isCancelled else { return }
        progress(value)
    }

    func spawn(
        executable: URL, arguments: [String], workingDirectory: URL? = nil,
        limits: ChildProcess.Limits = .query, onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ToolProcessResult {
        let result = try await tools.run(
            executable, arguments: arguments, workingDirectory: workingDirectory, limits: limits, onLine: onLine)
        try Task.checkCancellation()
        if let line = result.errors.split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) }).last(where: { !$0.isEmpty }) {
            await detail(line)
        }
        guard result.status == 0 else { throw ToolProcessFailure(result: result) }
        return result
    }
}
