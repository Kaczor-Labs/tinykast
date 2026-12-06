import Foundation

/// The system side of receiving, injected so a suite can fake the daemon, the CLI and the clock.
struct TailnetReceiveSystem: Sendable {
    /// How often the bytes of a batch on its way are summed, while a mover runs and never otherwise.
    static let watchdogTick: Duration = .seconds(2)

    /// The user's own `tailscale`; nil when none is installed.
    var tailscale: @Sendable () async -> URL?
    /// One `connect()` to the daemon's Unix socket.
    var socketConnects: @Sendable () -> Bool
    /// One of Tailscale's own apps is installed.
    var hasApp: @Sendable () async -> Bool
    var capture: @Sendable (_ cli: URL, _ arguments: [String]) async throws -> (status: Int32, data: Data)
    /// `curl` on the daemon's socket: the long-poll, which runs with no limit, or the list at once.
    var waiter: @Sendable (_ waits: Bool) -> ChildProcess
    /// `tailscale file get`, with no limit: one large file prints nothing for minutes.
    var mover: @Sendable (_ cli: URL, _ arguments: [String]) -> ChildProcess
    /// One look for another `tailscale file get` on this Mac; never a poll.
    var hasOtherReader: @Sendable () async -> Bool
    /// Ends every child this system started, before it returns.
    var terminateAll: @Sendable () -> Void
    /// The app's own state folder for Tailnet, on the home volume and outside any synced folder.
    var root: URL
    var downloads: URL
    /// Zero for a volume that cannot be asked, so nothing is moved on a guess.
    var freeSpace: @Sendable (URL) -> Int64
    /// The volume a folder is on; nil when it cannot be read.
    var volume: @Sendable (URL) -> Int64?
    var publisher: TailnetPublisher
    var writeManifest: @Sendable (Data, URL) throws -> Void
    /// Throws when its task is cancelled.
    var sleep: @Sendable (Duration) async throws -> Void
    var uptime: @Sendable () -> TimeInterval
    /// Calls back after the Mac woke, for as long as the returned token is held.
    var onWake: @MainActor @Sendable (@escaping @MainActor () -> Void) -> AnyObject?
    /// Calls back when the folder of the daemon's socket changes, for as long as the token is held.
    var onSocketFolderChange: @MainActor @Sendable (@escaping @MainActor () -> Void) -> AnyObject?
    var reveal: @MainActor @Sendable ([URL]) -> Void
    var open: @MainActor @Sendable (URL) -> Void
}

extension TailnetReceiveSystem {
    var staging: TailnetStaging { TailnetStaging(root: root, publisher: publisher, write: writeManifest) }

    /// Which Tailscale is there right now, with the CLI to drive it.
    @concurrent
    func probe() async -> (state: TailnetProbe, cli: URL?) {
        let cli = await tailscale()
        let state = await TailnetProbe.resolve(hasCLI: cli != nil, socketConnects: socketConnects, hasApp: hasApp) {
            guard let cli, let answer = try? await capture(cli, TailnetArguments.status) else { return false }
            return (try? TailnetPeerList(status: answer.data))?.backendState.isEmpty == false
        }
        return (state, cli)
    }

    /// One answer of the daemon's inbox endpoint; throws only when its task is cancelled.
    @concurrent
    func inbox(waits: Bool) async throws -> TailnetWaiterOutcome {
        do {
            let answer = try await waiter(waits).capture(limit: TailnetInbox.answerLimit)
            return TailnetInbox.outcome(exit: answer.status, output: answer.data)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed
        }
    }

    /// Room for `bytes` and the floor in staging, and in `folder` when that is another volume.
    func hasSpace(for bytes: Int64, in folder: URL) -> Bool {
        let other = volume(folder) != volume(root)
        return TailnetInbox.hasSpace(for: bytes, staging: freeSpace(root), destination: other ? freeSpace(folder) : nil)
    }
}
