import Foundation
import Observation

/// Owns the torrent jobs and the one aria2c session they share while any of them is active.
@MainActor
@Observable
final class TorrentManager {
    /// Everything the manager takes from the Mac; the suites pass fakes and drive `poll` themselves.
    struct Environment {
        /// Read at each session start, so a folder chosen in Settings serves the next session.
        var downloads: @MainActor () -> URL
        var startSession: @MainActor (_ downloads: URL, _ extra: [String]) async throws -> any TorrentSession = { _, _ in
            throw TorrentEngineMissing()
        }
        /// False drops web seeds: aria2c would fetch one itself, redirects too, outside the address guard.
        var keepsWebSeeds = false
        /// A `.torrent` file's bytes, never more than `TorrentMetainfo.maxBytes`.
        var read: @Sendable (TorrentInput) async throws -> Data = { _ in throw CocoaError(.fileReadUnknown) }
        var quarantine: @Sendable ([URL]) -> Void = { _ in }
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// Extra aria2c flags read at each session start; Wi-Fi and iPhone bonding plugs in here.
        var extraArguments: @MainActor () -> [String] = { [] }
        var pick: @MainActor () async -> [URL] = { [] }
        var reveal: @MainActor @Sendable ([URL]) -> Void = { _ in }
        /// The inputs of the jobs still active when the app last ran, started again at `start`.
        var load: @MainActor () -> [TorrentInput] = { [] }
        var save: @MainActor ([TorrentInput]) -> Void = { _ in }
        /// Ends the engine's process group before it returns, for a quit that cannot wait.
        var halt: @MainActor () -> Void = {}
    }

    enum Outcome: Equatable {
        case queued, nothingUsable, notRunning
    }

    private struct Checked {
        let input: TorrentInput
        let source: TorrentSource
        let infoHash: String
        let name: String
    }

    private(set) var jobs: [TorrentJob] = []
    private(set) var isRunning = false
    /// The folder of the running session, or of the last one.
    private(set) var downloads: URL
    @ObservationIgnored let reveal: @MainActor @Sendable ([URL]) -> Void
    @ObservationIgnored let pick: @MainActor () async -> [URL]
    /// The last session stop, so a suite can wait for aria2c to be gone.
    @ObservationIgnored private(set) var stopping: Task<Void, Never>?
    @ObservationIgnored private let environment: Environment
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let keepSharing: @MainActor () -> Bool
    @ObservationIgnored private var session: (any TorrentSession)?
    @ObservationIgnored private var starting: Task<any TorrentSession, any Error>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    /// Bumped at every stop, so work that awaited across one never lands on the next run.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var saved: [TorrentInput] = []

    init(environment: Environment, now: @escaping @MainActor () -> Date, keepSharing: @escaping @MainActor () -> Bool) {
        self.environment = environment
        downloads = environment.downloads()
        reveal = environment.reveal
        pick = environment.pick
        self.now = now
        self.keepSharing = keepSharing
    }

    var hasActiveJobs: Bool { jobs.contains { $0.state.isActive } }

    /// Starts again whatever was still active at the last stop; aria2c continues its partial files.
    func start() {
        guard !isRunning else { return }
        isRunning = true
        saved = environment.load()
        guard !saved.isEmpty else { return }
        Task { [inputs = saved] in await submit(inputs) }
    }

    /// Inputs are refused at once; aria2c is stopped after, or before this returns when `immediately`.
    /// The saved inputs stay, so the next start resumes what this stop cut short.
    func stop(immediately: Bool = false) {
        guard isRunning else { return }
        isRunning = false
        generation += 1
        for index in jobs.indices where jobs[index].state.isActive { finish(index, as: .cancelled) }
        settle()
        if immediately { environment.halt() }
    }

    /// Checks every input first, then queues the usable ones; a running info hash fails the copy.
    @discardableResult
    func submit(_ inputs: [TorrentInput]) async -> Outcome {
        guard isRunning else { return .notRunning }
        let generation = generation
        var checked: [Checked] = []
        for input in inputs {
            if let item = await check(input) { checked.append(item) }
        }
        guard isRunning, generation == self.generation else { return .notRunning }
        guard !checked.isEmpty else { return .nothingUsable }
        var launches: [(UUID, TorrentSource)] = []
        for item in checked {
            var job = TorrentJob(input: item.input, infoHash: item.infoHash, name: item.name, started: now())
            if jobs.contains(where: { $0.infoHash == item.infoHash && $0.state.isActive }) {
                job.state = .failed(String(localized: "This torrent is already running.", table: "Tinykast"))
            } else {
                launches.append((job.id, item.source))
            }
            jobs.append(job)
        }
        persist()
        for (id, source) in launches { await launch(id, source) }
        return .queued
    }

    func cancel(_ id: UUID) {
        guard let index = jobs.firstIndex(where: { $0.id == id }), jobs[index].state.isActive else { return }
        let gid = jobs[index].gid
        finish(index, as: .cancelled)
        if let gid, hasActiveJobs, let session { Task { await session.remove(gid) } }
        persist()
        settle()
    }

    func cancelAll() {
        for index in jobs.indices where jobs[index].state.isActive { finish(index, as: .cancelled) }
        persist()
        settle()
    }

    /// Replaces a failed or cancelled row with a fresh job for the same input.
    func retry(_ id: UUID) async -> Outcome {
        guard let job = jobs.first(where: { $0.id == id }), !job.state.isActive else { return .nothingUsable }
        jobs.removeAll { $0.id == id }
        return await submit([job.input])
    }

    func dismiss(_ id: UUID) {
        jobs.removeAll { $0.id == id && !$0.state.isActive }
    }

    /// One look at every active job; the poll loop calls it each second, a harness calls it directly.
    func poll() async {
        guard let session else { return }
        let generation = generation
        guard session.isAlive else {
            let stopped = String(localized: "aria2c stopped.", table: "Tinykast")
            for index in jobs.indices where jobs[index].state.isActive { finish(index, as: .failed(stopped)) }
            persist()
            return settle()
        }
        for job in jobs where job.state.isActive {
            guard let gid = job.gid else { continue }
            let status: TorrentStatus
            do {
                status = try await session.status(gid)
            } catch let failure as Aria2Failure {
                guard generation == self.generation, let index = active(job.id, gid: gid) else { continue }
                finish(index, as: .failed(failure.message))
                continue
            } catch {
                continue
            }
            guard generation == self.generation, let index = active(job.id, gid: gid) else { continue }
            let next = TorrentJobPolicy.advance(jobs[index], with: status, now: now(), keepSharing: keepSharing(),
                                                destination: downloads)
            if jobs[index].files.isEmpty, !next.files.isEmpty { environment.quarantine(next.files) }
            jobs[index] = next
            if next.gid != gid || !next.state.isActive { Task { await session.remove(gid) } }
        }
        persist()
        settle()
    }

    private func check(_ input: TorrentInput) async -> Checked? {
        if case .magnet(let link) = input {
            guard let magnet = TorrentMagnet(link) else { return nil }
            let kept = magnet.source(
                keepingWebSources: environment.keepsWebSeeds, tracker: PublicWebAddress.allowsTracker)
            return Checked(input: input, source: .magnet(kept), infoHash: magnet.infoHash,
                           name: magnet.name ?? magnet.infoHash)
        }
        guard let data = try? await environment.read(input), let metainfo = TorrentMetainfo(data: data) else {
            return nil
        }
        let kept = metainfo.source(
            keepingWebSeeds: environment.keepsWebSeeds, tracker: PublicWebAddress.allowsTracker)
        return Checked(input: input, source: .torrent(kept), infoHash: metainfo.infoHash, name: metainfo.name)
    }

    private func launch(_ id: UUID, _ source: TorrentSource) async {
        let generation = generation
        do {
            let session = try await engine()
            guard generation == self.generation, let job = jobs.first(where: { $0.id == id }), job.state.isActive
            else { return }
            var options = Aria2Arguments.options(keepSharing: keepSharing())
            options["dir"] = Aria2Arguments.folder(in: downloads, infoHash: job.infoHash).path
            let gid = try await session.add(source, options: options)
            guard generation == self.generation, let index = active(id, gid: nil) else {
                return await session.remove(gid)
            }
            jobs[index].gid = gid
            startPolling()
        } catch {
            guard generation == self.generation, let index = active(id, gid: nil) else { return }
            finish(index, as: .failed(error.localizedDescription))
            persist()
            settle()
        }
    }

    /// One write per change of the active set, never one per poll.
    private func persist() {
        guard isRunning else { return }
        let active = jobs.filter(\.state.isActive).map(\.input)
        guard active != saved else { return }
        saved = active
        environment.save(active)
    }

    /// The running session, else the one starting, else a new one; a superseded start is stopped.
    private func engine() async throws -> any TorrentSession {
        if let session { return session }
        let task: Task<any TorrentSession, any Error>
        if let starting {
            task = starting
        } else {
            let folder = environment.downloads()
            downloads = folder
            let fresh = Task { [environment] in try await environment.startSession(folder, environment.extraArguments()) }
            task = fresh
        }
        starting = task
        let started = try await task.value
        if session === started { return started }
        if starting == task {
            starting = nil
            session = started
            return started
        }
        stopping = Task { await started.stop() }
        throw CancellationError()
    }

    private func startPolling() {
        guard polling == nil else { return }
        polling = Task { [weak self, environment] in
            while !Task.isCancelled {
                do { try await environment.sleep(.seconds(1)) } catch { return }
                guard let self else { return }
                await poll()
            }
        }
    }

    /// With no active job left, aria2c goes: Cancel All therefore always ends the process.
    private func settle() {
        guard !hasActiveJobs else { return }
        polling?.cancel()
        polling = nil
        starting?.cancel()
        starting = nil
        guard let session else { return }
        self.session = nil
        let previous = stopping
        stopping = Task {
            await previous?.value
            await session.stop()
        }
    }

    private func finish(_ index: Int, as state: TorrentJob.State) {
        jobs[index].state = state
        jobs[index].speed = 0
    }

    private func active(_ id: UUID, gid: String?) -> Int? {
        jobs.firstIndex { $0.id == id && $0.state.isActive && (gid == nil || $0.gid == gid) }
    }
}
