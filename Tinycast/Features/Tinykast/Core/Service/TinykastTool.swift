import Foundation

/// Runs one system tool to its end and says whether it exited cleanly.
typealias TinykastToolRunner = @Sendable (_ executable: String, _ arguments: [String]) async -> Bool

enum TinykastTool {
    /// What a host built without a runner gets: nothing starts, and nothing counts as done.
    static let none: TinykastToolRunner = { _, _ in false }

    static let live: TinykastToolRunner = { executable, arguments in
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus == 0) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(returning: false)
            }
        }
    }
}
