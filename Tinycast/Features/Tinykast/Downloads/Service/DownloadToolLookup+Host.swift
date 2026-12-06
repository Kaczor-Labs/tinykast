import Foundation

extension DownloadToolLookup: DownloadToolHost {
    func capture(_ executable: URL, arguments: [String], limit: Int) async throws -> (status: Int32, data: Data) {
        try await ChildProcess(
            executable: executable, arguments: arguments, environment: environment(running: executable),
            limits: .query, reaper: children
        ).capture(limit: limit)
    }

    func run(
        _ executable: URL, arguments: [String], workingDirectory: URL?, limits: ChildProcess.Limits,
        onLine: @escaping @Sendable (String) -> Void
    ) async throws -> DownloadProcessResult {
        try await ChildProcess(
            executable: executable, arguments: arguments, environment: environment(running: executable),
            workingDirectory: workingDirectory, limits: limits, reaper: children
        ).run(onLine: onLine)
    }
}
