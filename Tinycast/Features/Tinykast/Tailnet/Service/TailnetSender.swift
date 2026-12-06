import Foundation

/// The Tailnet pill as the sender sees it; a suite records what would be shown.
@MainActor
protocol TailnetPillPresenting: AnyObject {
    func show(_ content: TailnetPillContent)
    func dismiss()
}

/// Sends a plan's items in turn: a file as its child's standard input, a folder streamed as a zip.
@MainActor
final class TailnetSender {
    private enum Outcome {
        case sent
        case failed(TailnetFailure)
    }

    /// One item's place in the queue.
    private struct Job {
        let item: TailnetSendPlan.Item
        let position: Int
        let count: Int
        let peer: TailnetPeer
    }

    /// One item's turn: where its progress is read, how it is ended, and the CLI's exit status.
    private struct Turn {
        let offset: @Sendable () -> Int64
        let cancel: @Sendable () -> Void
        let run: @Sendable () async throws -> Int32
    }

    /// Runs when a send starts or ends.
    var onChange: @MainActor () -> Void = {}
    private let system: TailnetSystem
    private let pill: (any TailnetPillPresenting)?
    private var run: Task<Void, Never>?
    private var operation = UUID()
    private var shown: TailnetPillContent?
    private var watch = TailnetStallWatch(now: 0)
    private var stalled = false

    init(system: TailnetSystem, pill: (any TailnetPillPresenting)?) {
        self.system = system
        self.pill = pill
    }

    var isSending: Bool { run != nil }

    func send(_ plan: TailnetSendPlan, to peer: TailnetPeer, cli: URL) {
        guard run == nil else { return }
        let operation = UUID()
        self.operation = operation
        run = Task { [weak self] in
            let ended = await self?.deliver(plan, to: peer, cli: cli)
            guard let self, self.operation == operation else { return }
            run = nil
            if let ended { show(ended) }
            onChange()
        }
        onChange()
    }

    /// The user's cancel: the child's group ends, the rest of the queue is dropped, the pill says so.
    func cancel() {
        guard halt() else { return }
        show(.result(String(localized: "Transfer cancelled", table: "Tinykast"), .neutral))
    }

    /// The module is going away, so nothing it ends here is reported.
    func stop() {
        halt()
        shown = nil
        pill?.dismiss()
    }

    @discardableResult
    private func halt() -> Bool {
        guard let run else { return false }
        run.cancel()
        self.run = nil
        operation = UUID()
        onChange()
        return true
    }

    /// Nil when the run was cancelled, which `cancel` or `stop` already reported.
    private func deliver(_ plan: TailnetSendPlan, to peer: TailnetPeer, cli: URL) async -> TailnetPillContent? {
        var sent = 0
        var skipped = plan.skipped.count
        var lastName = ""
        for (index, item) in plan.items.enumerated() {
            guard !Task.isCancelled else { return nil }
            // Opened only now, so a queue of thousands holds one descriptor at a time.
            guard let file = await Self.open(item.path, with: system) else {
                skipped += 1
                continue
            }
            defer { system.close(file.descriptor) }
            guard item.matches(file.facts),
                  let arguments = TailnetArguments.send(name: item.name, address: peer.address),
                  let turn = turn(for: item, descriptor: file.descriptor, cli: cli, arguments: arguments)
            else {
                skipped += 1
                continue
            }
            let job = Job(item: item, position: index + 1, count: plan.items.count, peer: peer)
            do {
                let outcome = try await transfer(job, turn)
                guard case .failed(let failure) = outcome else {
                    sent += 1
                    lastName = item.name
                    continue
                }
                return .result(failure.text, .danger)
            } catch {
                guard !(error is CancellationError), !Task.isCancelled else { return nil }
                return .result(TailnetFailure.childFailed(error, device: peer.name).text, .danger)
            }
        }
        guard !Task.isCancelled else { return nil }
        let summary = TailnetProgress.summary(sent: sent, skipped: skipped, lastName: lastName, device: peer.name)
        return .result(summary.text, summary.tone)
    }

    /// Off the main actor: a file on a slow or dead volume must not hold the app.
    @concurrent
    private static func open(_ path: String, with system: TailnetSystem) async -> TailnetOpenFile? {
        system.open(path)
    }

    /// Nil when a folder's name cannot be archived, or no descriptors are left for its pipes.
    private func turn(for item: TailnetSendPlan.Item, descriptor: Int32, cli: URL, arguments: [String]) -> Turn? {
        guard item.kind == .folder else {
            let child = system.child(cli, arguments, descriptor)
            return Turn(
                offset: { [system] in system.offset(descriptor) }, cancel: { child.cancel() },
                run: { try await child.run().status })
        }
        guard let archive = TailnetArguments.archive(path: item.path),
              let stream = TailnetFolderStream(system: system, archive: archive, cli: cli, send: arguments, name: item.name)
        else { return nil }
        return Turn(offset: { stream.written }, cancel: { stream.cancel() }, run: { try await stream.run() })
    }

    private func transfer(_ job: Job, _ turn: Turn) async throws -> Outcome {
        do {
            guard try await watched(job, turn) != 0 else { return .sent }
        } catch is CancellationError {
            guard stalled, !Task.isCancelled else { throw CancellationError() }
            return .failed(.stalled(job.peer.name))
        } catch let failure as TailnetFailure {
            try Task.checkCancellation()
            return .failed(failure)
        }
        // The exit status says only that it failed; a fresh look at the device says why.
        let answer = await system.peers()
        try Task.checkCancellation()
        switch answer {
        case .failure(.notRunning): return .failed(.notRunning)
        case .success(let found) where found.list.peers.contains(where: { $0.id == job.peer.id }):
            return .failed(.sendFailed(job.peer.name))
        default: return .failed(.deviceUnavailable(job.peer.name))
        }
    }

    /// Runs the turn while a timer reads how far it got; the timer ends with the turn.
    private func watched(_ job: Job, _ turn: Turn) async throws -> Int32 {
        watch = TailnetStallWatch(now: system.uptime())
        stalled = false
        report(job, .moving, at: turn.offset())
        let operation = operation
        let poll = Task { [weak self, system] in
            while (try? await system.pause()) != nil, !Task.isCancelled {
                // A cancelled send's timer may still fire once; it must not touch the next send's pill.
                guard let self, self.operation == operation else { return }
                let offset = turn.offset()
                let verdict = watch.note(offset: offset, now: system.uptime())
                guard verdict != .stalled else {
                    stalled = true
                    return turn.cancel()
                }
                report(job, verdict, at: offset)
            }
        }
        defer { poll.cancel() }
        return try await turn.run()
    }

    private func report(_ job: Job, _ verdict: TailnetStallWatch.Verdict, at offset: Int64) {
        let phase = TailnetProgress.phase(offset: offset, size: job.item.size, quiet: verdict, device: job.peer.name)
        show(.sending(TailnetProgress(name: job.item.name, position: job.position, count: job.count, phase: phase)))
    }

    private func show(_ content: TailnetPillContent) {
        guard content != shown else { return }
        shown = content
        pill?.show(content)
    }
}
