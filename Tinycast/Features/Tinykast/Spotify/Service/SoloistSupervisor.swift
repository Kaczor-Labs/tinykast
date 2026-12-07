import Foundation

/// Runs the Soloist player: asks the helper for a verified build, checks its signature, hands it the API
/// key on standard input, starts it, and starts it again with backoff when it ends on its own.
@MainActor
final class SoloistSupervisor {
    enum Failure: Equatable, Sendable {
        case needsKey
        case helperMissing
        case expired
        /// The helper has no build it can vouch for.
        case unusable
        case signature
        case keyRejected
        case crashing
    }

    enum Phase: Equatable, Sendable {
        case stopped
        case preparing
        case running(pid_t)
        /// Between a run that ended and the next try.
        case waiting
        case failed(Failure)
    }

    struct Environment {
        var engine: @MainActor () -> URL?
        var apiKey: @MainActor () -> String?
        var verify: @Sendable (URL) async throws -> Void
        var sleep: @MainActor (Duration) async throws -> Void
        var now: @MainActor () -> Date
        /// Where the helper keeps the Soloist builds.
        var storeDirectory: URL
        /// Soloist's own state: its session, its device id and its runtime files.
        var dataDirectory: URL
        var cacheDirectory: URL
        var deviceName: String
        /// The executable a process runs, which says whether a leftover process is a Soloist build.
        var processPath: @MainActor (pid_t) -> String? = SoloistSupervisor.executablePath
    }

    static let maximumRestarts = 5
    /// A run shorter than this did not prove the build works, so the backoff keeps growing.
    static let provenRun: TimeInterval = 60
    static let cacheMegabytes = 1024
    /// How long a Soloist left by a crashed app gets to leave before it is killed.
    static let leftoverGrace = Duration.milliseconds(500)

    private(set) var phase = Phase.stopped {
        didSet { if phase != oldValue { onChange?() } }
    }
    private(set) var install: SoloistInstall?
    private(set) var renewal: SoloistRenewal?
    /// The helper's own words for a failure; never anything the app handed to a child.
    private(set) var detail: String?
    /// A newer build is installed; the owner restarts once nothing is playing.
    private(set) var wantsRestart = false
    var onChange: (@MainActor () -> Void)?
    var onRenewalWarning: (@MainActor (SoloistRenewal) -> Void)?
    private let environment: Environment
    private var child: ChildProcess?
    private var work: Task<Void, Never>?
    private var check: Task<Void, Never>?
    /// Names the current start, so a result that belongs to an earlier one is dropped.
    private var generation = 0
    private var backoff = ExponentialBackoff(base: .seconds(1), cap: .seconds(60))
    private var policy = SoloistRenewalPolicy()
    private var startedAt: Date?
    private var nextCheck: Date?

    init(_ environment: Environment) {
        self.environment = environment
    }

    var processID: pid_t? { child?.pid }

    func start() {
        switch phase {
        case .stopped, .failed: break
        case .preparing, .running, .waiting: return
        }
        guard environment.apiKey() != nil else { return phase = .failed(.needsKey) }
        guard let engine = environment.engine() else { return phase = .failed(.helperMissing) }
        generation += 1
        backoff.reset()
        detail = nil
        wantsRestart = false
        phase = .preparing
        work = Task { [generation] in await prepare(engine, generation) }
    }

    func stop() {
        generation += 1
        wantsRestart = false
        work?.cancel()
        check?.cancel()
        (work, check) = (nil, nil)
        let child = child
        self.child = nil
        child?.terminate()
        phase = .stopped
    }

    func restart() {
        stop()
        start()
    }

    /// The user is using the player: looks at the build's age again once that is due. No timer runs for it.
    func noteActivity() {
        guard case .running = phase, check == nil, let nextCheck, environment.now() >= nextCheck,
            let engine = environment.engine()
        else { return }
        check = Task { [generation] in
            let install = try? await ensure(engine, launching: false)
            guard generation == self.generation else { return }
            check = nil
            guard let install else { return }
            adopt(install)
            guard install.action == "renewed" else { return }
            wantsRestart = true
            onChange?()
        }
    }

    private func prepare(_ engine: URL, _ generation: Int) async {
        do {
            let install = try await ensure(engine, launching: true)
            guard generation == self.generation else { return }
            adopt(install)
            guard install.usable, let path = install.binary else {
                return fail(install.status == "expired" || renewal == .expired ? .expired : .unusable, install.detail)
            }
            let binary = URL(filePath: path)
            do { try await environment.verify(binary) } catch { return fail(.signature) }
            guard generation == self.generation else { return }
            try PrivateStorage.directory(environment.dataDirectory)
            try PrivateStorage.directory(environment.cacheDirectory)
            try await endStalePlayer()
            guard generation == self.generation else { return }
            guard let key = environment.apiKey() else { return fail(.needsKey) }
            // Standard input only: an argument or an environment variable shows in the process list.
            let setup = try await Self.run(
                binary, ["setup-api-key", "--data-dir", environment.dataDirectory.path],
                input: Data(key.utf8), timeout: .seconds(20))
            guard generation == self.generation else { return }
            guard setup.status == 0 else { return fail(.keyRejected) }
            run(binary, engine, generation)
        } catch is CancellationError {
            return
        } catch {
            if generation == self.generation { fail(.unusable) }
        }
    }

    private func ensure(_ engine: URL, launching: Bool) async throws -> SoloistInstall {
        let report = try await Self.run(
            engine,
            ["soloist", "ensure", "--json"] + (launching ? ["--launch"] : []) + ["--data-dir", environment.storeDirectory.path],
            timeout: .seconds(600))
        return try SoloistInstall.decode(report.data)
    }

    private func adopt(_ install: SoloistInstall) {
        self.install = install
        guard let build = install.build else { return }
        let now = environment.now()
        let decision = policy.evaluate(builtAt: build.builtAt, now: now)
        renewal = decision.state
        nextCheck = decision.nextCheck.map(now.addingTimeInterval)
        if decision.warns, case .due = decision.state { onRenewalWarning?(decision.state) }
    }

    private func run(_ binary: URL, _ engine: URL, _ generation: Int) {
        let arguments = [
            "--device-name", environment.deviceName, "--data-dir", environment.dataDirectory.path, "--cache-dir",
            environment.cacheDirectory.path, "--cache-size", String(Self.cacheMegabytes), "--ws",
            "\(SoloistEndpoint.host):0"
        ]
        // An earlier run's port would send the socket to whatever listens there now.
        for file in SoloistEndpoint.runtimeFiles {
            try? FileManager.default.removeItem(at: environment.dataDirectory.appending(path: file))
        }
        do {
            let child = ChildProcess(
                executable: binary, arguments: arguments, environment: ProcessInfo.processInfo.environment)
            let pid = try child.start(
                onOutput: { _ in },
                onExit: { [weak self] exit in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(exit, engine, generation) } }
                })
            self.child = child
            startedAt = environment.now()
            phase = .running(pid)
        } catch {
            fail(.unusable)
        }
    }

    private func ended(_ exit: ToolProcessResult, _ engine: URL, _ generation: Int) {
        guard generation == self.generation else { return }
        child = nil
        if let startedAt, environment.now().timeIntervalSince(startedAt) >= Self.provenRun { backoff.reset() }
        phase = .waiting
        work = Task { await recover(exit, engine, generation) }
    }

    /// Tells the helper how the run ended, which is what lets it roll a bad build back, then tries again.
    private func recover(_ exit: ToolProcessResult, _ engine: URL, _ generation: Int) async {
        _ = try? await Self.run(
            engine, ["soloist", "exited", "--data-dir", environment.storeDirectory.path, "--code", Self.status(exit)],
            timeout: .seconds(20))
        guard generation == self.generation, !Task.isCancelled else { return }
        guard backoff.attempts < Self.maximumRestarts else { return fail(.crashing) }
        do { try await environment.sleep(backoff.next()) } catch { return }
        guard generation == self.generation else { return }
        phase = .preparing
        await prepare(engine, generation)
    }

    private func fail(_ failure: Failure, _ detail: String? = nil) {
        self.detail = detail
        phase = .failed(failure)
    }

    /// A Soloist that outlived a crashed app holds the data directory and may still be playing.
    private func endStalePlayer() async throws {
        let record = environment.dataDirectory.appending(path: "soloist.pid")
        guard let text = try? String(contentsOf: record, encoding: .utf8),
            let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1, isStoredPlayer(pid)
        else { return }
        let exit = ProcessExitWatch(pid)
        kill(pid, SIGTERM)
        guard try await !hasLeft(exit), isStoredPlayer(pid) else { return }
        let killed = ProcessExitWatch(pid)
        kill(pid, SIGKILL)
        _ = try await hasLeft(killed)
    }

    /// True only for a process running one of the helper's Soloist builds, so nothing else is ever signalled.
    private func isStoredPlayer(_ pid: pid_t) -> Bool {
        guard let path = environment.processPath(pid), let store = realpath(environment.storeDirectory.path, nil)
        else { return false }
        defer { free(store) }
        return path.hasPrefix(String(cString: store) + "/")
    }

    /// The exit, or the grace running out first; a cancelled caller stops waiting.
    private func hasLeft(_ exit: ProcessExitWatch) async throws -> Bool {
        let deadline = Task { [environment] in
            try? await environment.sleep(Self.leftoverGrace)
            exit.expire()
        }
        defer { deadline.cancel() }
        let left = await withTaskCancellationHandler { await exit.wait() } onCancel: { exit.expire() }
        try Task.checkCancellation()
        return left
    }

    /// The helper's output, or no output and a failed status when it outran `timeout`.
    private static func run(
        _ executable: URL, _ arguments: [String], input: Data? = nil, timeout: Duration
    ) async throws -> (status: Int32, data: Data) {
        let child = ChildProcess(
            executable: executable, arguments: arguments, environment: ProcessInfo.processInfo.environment,
            limits: .init(deadline: timeout), input: input.map { .data($0) } ?? .null)
        do {
            return try await child.capture(limit: 65_536)
        } catch is ChildProcess.TimedOut {
            return (-1, Data())
        }
    }

    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }

    /// The exit code, or the signal's name as the helper reads it.
    private static func status(_ exit: ToolProcessResult) -> String {
        switch exit.signal {
        case nil: String(exit.status)
        case SIGHUP: "HUP"
        case SIGINT: "INT"
        case SIGKILL: "KILL"
        case SIGTERM: "TERM"
        case let signal?: String(128 + signal)
        }
    }
}
