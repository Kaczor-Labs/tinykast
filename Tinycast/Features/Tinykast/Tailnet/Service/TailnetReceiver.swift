import Foundation
import OSLog
import Synchronization

/// Waits for the daemon's inbox, then moves each batch through private staging and publishes it.
@MainActor
final class TailnetReceiver {
    private static let logger = Logger(subsystem: TinykastIdentity.bundleID, category: "Tailnet")
    private enum Step {
        /// The cycle ended well: wait again, with a clean count.
        case again
        /// Try again after a backoff; `proven` says the waiter had run long enough to clear the count.
        case retry(proven: Bool)
        case pause(TailnetReceiveStatus.Reason)
    }

    static let maximumRetries = 5
    /// A waiter that ran this long proved the daemon answers, so the next failure counts from one.
    static let provenWait: TimeInterval = 30
    /// A mover whose batch did not grow for this long is ended; its files are still in the inbox.
    static let stallLimit: TimeInterval = 120

    var onStatus: @MainActor (TailnetReceiveStatus?) -> Void = { _ in }
    /// Runs when there is a newly received file to reveal.
    var onReceived: @MainActor () -> Void = {}
    /// True while the Send half shows its transfer on the shared pill.
    var isPillBusy: @MainActor () -> Bool = { false }
    private(set) var status: TailnetReceiveStatus? {
        didSet { if status != oldValue { onStatus(status) } }
    }
    private(set) var lastReceived: [URL] = []
    private let system: TailnetReceiveSystem
    private let staging: TailnetStaging
    private let pill: (any TinykastPillPresenting<TailnetPillContent>)?
    private let feedback: TinykastFeedback
    private let folder: @MainActor () -> URL
    private var run: Task<Void, Never>?
    private var readerCheck: Task<Void, Never>?
    /// Names the current run, so what an earlier one learns late is dropped.
    private var generation = 0
    private var isStarted = false
    private var wake: AnyObject?
    private var socketWatch: AnyObject?
    private var compatibility = false
    private var otherReader = false
    private var unmarked = false
    private var unconfirmed = 0
    private var stalled = false
    /// The CLI's `wrote` lines for a batch that is still staged, so a later try can confirm it.
    private var confirmations: [String] = []
    private var showsPill = false

    init(
        system: TailnetReceiveSystem, pill: (any TinykastPillPresenting<TailnetPillContent>)?, feedback: TinykastFeedback,
        folder: @escaping @MainActor () -> URL
    ) {
        self.system = system
        staging = system.staging
        self.pill = pill
        self.feedback = feedback
        self.folder = folder
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        wake = system.onWake { [weak self] in self?.nudge() }
        readerCheck = Task { [weak self, system] in
            let found = await system.hasOtherReader()
            guard let self, !Task.isCancelled else { return }
            otherReader = found
            status?.otherReader = found
        }
        begin()
    }

    /// Ends the waiter or mover with its group before it returns; the next start resolves a cut batch.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        generation += 1
        run?.cancel()
        readerCheck?.cancel()
        (run, readerCheck, wake, socketWatch) = (nil, nil, nil, nil)
        system.terminateAll()
        hideProgress()
        (otherReader, unmarked) = (false, false)
        status = nil
    }

    /// Leaves a stopped state through a fresh probe; a receiver that waits or moves is left alone.
    func nudge() {
        guard isStarted, run == nil else { return }
        begin()
    }

    /// The receive folder changed: the old volume's note goes and a stopped receiver tries again.
    func folderChanged() {
        guard isStarted else { return }
        unmarked = false
        status?.unmarked = false
        nudge()
    }

    private func begin() {
        generation += 1
        socketWatch = nil
        run = Task { [weak self, generation] in await self?.loop(generation) }
    }

    private func isCurrent(_ generation: Int) -> Bool { !Task.isCancelled && generation == self.generation }

    private func loop(_ generation: Int) async {
        var failures = 0
        compatibility = false
        unconfirmed = await staging.unconfirmedCount()
        while isCurrent(generation) {
            let probe = await system.probe()
            guard isCurrent(generation) else { return }
            guard probe.state == .inbox, let cli = probe.cli else { return settle(Self.stopped(probe.state), nil) }
            publish(.waiting, nil)
            guard let step = try? await cycle(cli), isCurrent(generation) else { return }
            switch step {
            case .again:
                failures = 0
            case .pause(let reason):
                return settle(.paused, reason)
            case .retry(let proven):
                if proven { failures = 0 }
                guard failures < Self.maximumRetries else { return settle(.paused, .failing) }
                failures += 1
                guard (try? await system.sleep(.seconds(1 << (failures - 1)))) != nil else { return }
            }
        }
    }

    private static func stopped(_ probe: TailnetProbe) -> TailnetReceiveStatus.State {
        switch probe {
        case .unavailable: .unavailable
        case .inert: .inert
        case .inbox, .notRunning: .notRunning
        }
    }

    /// One trip through the state machine; throws only when the run was cancelled.
    private func cycle(_ cli: URL) async throws -> Step {
        let leftovers = await staging.leftovers()
        if !leftovers.isEmpty, let step = try await recover(leftovers, wrote: confirmations) { return step }
        confirmations = []
        return compatibility ? try await waitWithCLI(cli) : try await wait(cli)
    }

    private func wait(_ cli: URL) async throws -> Step {
        let started = system.uptime()
        let outcome = try await system.inbox(waits: true)
        let proven = system.uptime() - started >= Self.provenWait
        switch outcome {
        // An answer that came at once is a daemon that does not hold the poll; it must not spin.
        case .empty: return proven ? .again : .retry(proven: false)
        case .unknownEndpoint:
            compatibility = true
            publish(.waiting, nil)
            return .again
        case .noAccess: return .pause(.permission)
        case .unreachable, .failed: return .retry(proven: proven)
        case .files(let files): return try await move(files, cli)
        }
    }

    /// Nothing leaves the inbox for a folder that is gone or a disk that is full.
    private func move(_ files: [TailnetInboxFile], _ cli: URL) async throws -> Step {
        let folder = folder()
        guard await TailnetStaging.isUsable(folder) else { return .pause(.folder) }
        let total = TailnetInbox.total(files)
        let batch: URL
        do { batch = try await staging.open(files) } catch { return Self.unopened(error) }
        guard system.hasSpace(for: total, in: folder) else {
            TailnetStaging.discard(batch)
            return .pause(.noSpace)
        }
        let arguments = TailnetArguments.mover(into: batch.path, waits: false)
        guard try await runMover(system.mover(cli, arguments), batch, count: files.count, total: total) else {
            return try await recover([batch], wrote: []) ?? .retry(proven: false)
        }
        let result = await staging.publish(batch, into: folder)
        return await deliver(result) ?? (result.isEmpty ? .retry(proven: false) : .again)
    }

    /// The fallback for a daemon without the endpoint: the CLI waits and moves in one child.
    private func waitWithCLI(_ cli: URL) async throws -> Step {
        let folder = folder()
        guard await TailnetStaging.isUsable(folder) else { return .pause(.folder) }
        let batch: URL
        do { batch = try await staging.open(nil) } catch { return Self.unopened(error) }
        guard system.hasSpace(for: 0, in: folder) else {
            TailnetStaging.discard(batch)
            return .pause(.noSpace)
        }
        let lines = TailnetMoverLines()
        let started = system.uptime()
        let finished: Bool
        do {
            let child = system.mover(cli, TailnetArguments.mover(into: batch.path, waits: true))
            finished = try await runMover(child, batch, count: 0, total: nil) { lines.note($0) }
        } catch {
            TailnetStaging.discard(batch)
            throw error
        }
        let proven = system.uptime() - started >= Self.provenWait
        guard finished else {
            confirmations = lines.all
            return try await recover([batch], wrote: confirmations) ?? .retry(proven: proven)
        }
        let result = await staging.publish(batch, into: folder)
        return await deliver(result) ?? (result.isEmpty && !proven ? .retry(proven: false) : .again)
    }

    /// No batch folder could be made: a full disk pauses, anything else is tried again.
    private static func unopened(_ error: any Error) -> Step {
        TailnetStaging.isOutOfSpace(error) ? .pause(.noSpace) : .retry(proven: false)
    }

    /// True for exit status 0. With a `total`, a watchdog sums the batch and ends a mover that stalls.
    private func runMover(
        _ child: ChildProcess, _ batch: URL, count: Int, total: Int64?,
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> Bool {
        stalled = false
        let watch = total.map { total in
            Task { [weak self, system, staging] in
                var last: Int64 = -1
                var movedAt = system.uptime()
                while (try? await system.sleep(TailnetReceiveSystem.watchdogTick)) != nil, !Task.isCancelled {
                    let bytes = await staging.bytes(in: batch)
                    let now = system.uptime()
                    guard let self, !Task.isCancelled else { return }
                    if bytes != last {
                        (last, movedAt) = (bytes, now)
                    } else if now - movedAt >= Self.stallLimit {
                        stalled = true
                        return child.cancel()
                    }
                    let percent = total > 0 ? min(TailnetProgress.cap, Int(bytes * 100 / total)) : nil
                    show(.receiving(count: count, percent: percent))
                }
            }
        }
        defer { watch?.cancel() }
        do {
            if try await child.run(onLine: onLine).status == 0 { return true }
        } catch is CancellationError {
            guard stalled, !Task.isCancelled else { throw CancellationError() }
        } catch {
            Self.logger.error("A receive step failed: \(error.localizedDescription, privacy: .public)")
        }
        hideProgress()
        return false
    }

    /// Resolves batches a mover did not finish, by the recovery table; nil when every one is settled.
    private func recover(_ batches: [URL], wrote: [String]) async throws -> Step? {
        var inbox: [TailnetInboxFile]?
        if !compatibility {
            switch try await system.inbox(waits: false) {
            case .files(let files): inbox = files
            case .empty: inbox = []
            case .unknownEndpoint:
                compatibility = true
                publish(.waiting, nil)
            case .noAccess: return .pause(.permission)
            case .unreachable, .failed: return .retry(proven: false)
            }
        }
        var result = TailnetStaging.Result()
        let folder = folder()
        for batch in batches {
            result.merge(await staging.resolve(batch, inbox: inbox, wrote: wrote, into: folder))
        }
        try Task.checkCancellation()
        return await deliver(result)
    }

    /// Reports what a batch brought; a step only when publishing could not go on.
    private func deliver(_ result: TailnetStaging.Result) async -> Step? {
        if result.files.isEmpty {
            hideProgress()
        } else {
            lastReceived = result.files
            onReceived()
            let content = TailnetPillContent.received(result.files)
            if isPillBusy() { feedback.message(content.text, .success) } else { show(content) }
        }
        unconfirmed = await staging.unconfirmedCount()
        if result.unmarked { unmarked = true }
        status?.unconfirmed = unconfirmed
        status?.unmarked = unmarked
        return result.failure.map(Step.pause)
    }

    private func hideProgress() {
        if showsPill { pill?.dismiss() }
        showsPill = false
    }

    private func show(_ content: TailnetPillContent) {
        guard !isPillBusy() else { return }
        showsPill = content.isRunning
        pill?.show(content)
    }

    /// The run ends: no process, no timer, and for a stopped daemon one watch on its socket's folder.
    private func settle(_ state: TailnetReceiveStatus.State, _ reason: TailnetReceiveStatus.Reason?) {
        run = nil
        hideProgress()
        publish(state, reason)
        if state == .notRunning {
            socketWatch = system.onSocketFolderChange { [weak self] in self?.socketFolderChanged() }
        }
        if state == .paused, let status { feedback.message(status.text, .danger) }
    }

    private func socketFolderChanged() {
        guard status?.state == .notRunning, system.socketConnects() else { return }
        nudge()
    }

    private func publish(_ state: TailnetReceiveStatus.State, _ reason: TailnetReceiveStatus.Reason?) {
        status = TailnetReceiveStatus(
            state: state, reason: reason, compatibility: compatibility && state == .waiting,
            unconfirmed: unconfirmed, otherReader: otherReader, unmarked: unmarked)
    }
}

/// The `wrote` lines of one mover, which are the only confirmation compatibility mode has.
private final class TailnetMoverLines: Sendable {
    private static let limit = 4_096
    private let kept = Mutex<[String]>([])

    var all: [String] { kept.withLock { $0 } }

    func note(_ line: String) {
        kept.withLock { if $0.count < Self.limit { $0.append(line) } }
    }
}
