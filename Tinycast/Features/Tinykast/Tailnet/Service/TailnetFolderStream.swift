import Foundation

/// One folder's turn: `bsdtar` piped into `tailscale file cp` through the pump.
struct TailnetFolderStream: Sendable {
    private typealias Ended = Result<DownloadProcessResult, any Error>

    private let archiver: ChildProcess
    private let child: ChildProcess
    private let pump: TailnetPump
    /// `bsdtar` writes one end and the pump reads the other.
    private let archive: (read: Int32, write: Int32)
    /// The pump writes one end and the CLI reads the other.
    private let delivery: (read: Int32, write: Int32)
    private let close: @Sendable (Int32) -> Void
    private let name: String

    /// Nil when the process has no descriptors left for the two pipes.
    init?(system: TailnetSystem, archive arguments: [String], cli: URL, send: [String], name: String) {
        guard let archive = system.pipe() else { return nil }
        guard let delivery = system.pipe() else {
            system.close(archive.read)
            system.close(archive.write)
            return nil
        }
        self.archive = archive
        self.delivery = delivery
        archiver = system.archiver(arguments, archive.write)
        child = system.child(cli, send, delivery.read)
        pump = TailnetPump(from: archive.read, to: delivery.write)
        close = system.close
        self.name = name
    }

    /// Bytes of the archive the CLI's pipe has taken.
    var written: Int64 { pump.written }

    /// Ends both process groups; the pump ends with them.
    func cancel() {
        archiver.cancel()
        child.cancel()
    }

    /// The CLI's exit status; throws on a cancel, a CLI that cannot start, or an archive cut short.
    func run() async throws -> Int32 {
        let ended = await joined()
        switch ended.delivery {
        case .failure(let error) where !(error is CancellationError): throw error
        case .success(let sent) where sent.status != 0: return sent.status
        default: break
        }
        switch ended.archive {
        case .success(let made) where made.status == 0:
            guard case .success = ended.delivery else { throw CancellationError() }
            // A CLI that left with status 0 before it had the whole archive did not send it.
            return ended.complete ? 0 : EPIPE
        case .failure(let error) where error is CancellationError: throw CancellationError()
        default: throw TailnetFailure.archiveFailed(name)
        }
    }

    /// Runs the three to their ends and closes all four descriptors, each once its user is done.
    private func joined() async -> (archive: Ended, delivery: Ended, complete: Bool) {
        async let delivered = Self.ended(child, closing: delivery.read, with: close)
        async let copied = Self.copied(pump, closing: archive.read, with: close)
        // The pump sees the end of its input only here, after `bsdtar` has exited.
        let made = await Self.ended(archiver, closing: archive.write, with: close)
        let archived = (try? made.get().status) == 0
        if !archived { pump.cancel() }
        let complete = await copied == .endOfInput && archived
        if !complete {
            child.cancel()
            _ = await delivered
        }
        // To the CLI the end of its input is a whole file: after a cut-short archive it must be gone first.
        close(delivery.write)
        return (made, await delivered, complete)
    }

    private static func ended(
        _ child: ChildProcess, closing descriptor: Int32, with close: @Sendable (Int32) -> Void
    ) async -> Ended {
        defer { close(descriptor) }
        do { return .success(try await child.run()) } catch { return .failure(error) }
    }

    private static func copied(
        _ pump: TailnetPump, closing descriptor: Int32, with close: @Sendable (Int32) -> Void
    ) async -> TailnetPump.End {
        defer { close(descriptor) }
        return await pump.run()
    }
}
