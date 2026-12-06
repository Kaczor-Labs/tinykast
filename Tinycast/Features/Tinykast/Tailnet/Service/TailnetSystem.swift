import Foundation

/// A file opened for one send, with what `fstat` says about that very descriptor.
struct TailnetOpenFile: Sendable {
    let descriptor: Int32
    let facts: TailnetFileFacts
}

/// The system side of Tailnet, injected so a suite can fake the CLI, the clock and the selection.
struct TailnetSystem: Sendable {
    /// One progress read while a transfer runs.
    static let tick: Duration = .milliseconds(250)
    /// Far above a real answer, and a bound on what a broken CLI can make the app hold.
    static let statusLimit = 4 << 20

    /// The user's own `tailscale`; nil when none is installed.
    var tailscale: @Sendable () async -> URL?
    var capture: @Sendable (_ cli: URL, _ arguments: [String]) async throws -> (status: Int32, data: Data)
    /// A child that takes `standardInput` as its own; it runs with no limit of `ChildProcess`'s.
    var child: @Sendable (_ cli: URL, _ arguments: [String], _ standardInput: Int32) -> ChildProcess
    /// `bsdtar` writing its archive to `standardOutput`; it runs with no limit of `ChildProcess`'s.
    var archiver: @Sendable (_ arguments: [String], _ standardOutput: Int32) -> ChildProcess
    /// A pipe whose ends close on exec; nil when the process has no descriptors left.
    var pipe: @Sendable () -> (read: Int32, write: Int32)?
    /// Ends every child this system started, before it returns.
    var terminateAll: @Sendable () -> Void
    var lstat: @Sendable (String) -> TailnetFileFacts?
    /// The names in a folder, for the plan's walk; nil when it cannot be read.
    var list: @Sendable (String) -> [String]?
    /// Opens without following a link; nil for anything that cannot be opened for reading.
    var open: @Sendable (String) -> TailnetOpenFile?
    /// How far the descriptor's shared offset has moved.
    var offset: @Sendable (Int32) -> Int64
    var close: @Sendable (Int32) -> Void
    /// Returns after one `tick`; throws when its task is cancelled.
    var pause: @Sendable () async throws -> Void
    var uptime: @Sendable () -> TimeInterval
    var selection: @Sendable () async throws -> [URL]
    var clipboardFiles: @MainActor @Sendable () -> [URL]
    var chooseFiles: @MainActor @Sendable () async -> [URL]
    var openAutomationSettings: @MainActor @Sendable () -> Void
}

extension TailnetSystem {
    /// The daemon's answer about its devices, or the one reason there is none to use.
    @concurrent
    func peers() async -> Result<(cli: URL, list: TailnetPeerList), TailnetFailure> {
        guard let cli = await tailscale() else { return .failure(.toolMissing) }
        guard let answer = try? await capture(cli, TailnetArguments.status), !Task.isCancelled else {
            return .failure(.noAnswer)
        }
        guard let list = try? TailnetPeerList(status: answer.data) else {
            // The CLI prints no status when it reaches no daemon, and says so by its exit status.
            return .failure(answer.status == 0 ? .noAnswer : .notRunning)
        }
        guard list.isRunning else { return .failure(.notRunning) }
        return list.peers.isEmpty ? .failure(.noDevices) : .success((cli, list))
    }
}
