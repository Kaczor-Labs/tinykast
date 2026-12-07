import Darwin
import Foundation
import Synchronization

/// One tool run in its own process group, so a cancel also ends the helpers the tool spawned.
final class ChildProcess: Sendable {
    struct OutputLimitExceeded: Error {}

    /// How long a run may take; past either bound its group is ended and the run throws `TimedOut`.
    struct Limits: Sendable, Equatable {
        /// From spawn to exit.
        var deadline: Duration?
        /// With no output on either pipe.
        var quiet: Duration?

        static let none = Limits()
        /// A metadata or listing call that prints once and exits.
        static let query = Limits(deadline: .seconds(120))
        /// A transfer that reports progress as it goes.
        static let transfer = Limits(quiet: .seconds(600))
        /// A local conversion that prints nothing while it works.
        static let conversion = Limits(deadline: .seconds(3600))
    }

    struct TimedOut: LocalizedError {
        var errorDescription: String? { String(localized: "The tool stopped responding.", table: "Tinykast") }
    }

    /// What the child reads: nothing, a descriptor the caller keeps, bytes written once, or `write` calls.
    enum Input: Sendable {
        case null
        case descriptor(Int32)
        case data(Data)
        case pipe
    }

    private struct State {
        var started = false
        var cancelled = false
        var timedOut = false
        var terminating = false
        /// Set from spawn until reaped, so a signal never reaches a recycled pid.
        var pid: pid_t?
        /// The parent's end of an `.pipe` input, until `closeInput`.
        var input: Int32?
    }

    private let executable: URL
    private let arguments: [String]
    private let environment: [String: String]
    private let workingDirectory: URL?
    private let grace: Duration
    private let limits: Limits
    private let input: Input
    private let standardOutput: Int32?
    private let reaper: ChildProcessReaper?
    private let signal: @Sendable (_ group: pid_t, _ signal: Int32) -> Void
    private let state = Mutex(State())
    /// Entered at spawn and left once reaped, so a synchronous wait needs no polling.
    private let reaped = DispatchGroup()

    init(
        executable: URL, arguments: [String], environment: [String: String],
        workingDirectory: URL? = nil, grace: Duration = .milliseconds(250), limits: Limits = .none,
        input: Input = .null, standardOutput: Int32? = nil, reaper: ChildProcessReaper? = nil,
        signal: @escaping @Sendable (_ group: pid_t, _ signal: Int32) -> Void = { _ = killpg($0, $1) }
    ) {
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.grace = grace
        self.limits = limits
        self.input = input
        self.standardOutput = standardOutput
        self.reaper = reaper
        self.signal = signal
    }

    var pid: pid_t? { state.withLock { $0.pid } }

    var isRunning: Bool { pid != nil }

    func run(onLine: (@Sendable (String) -> Void)? = nil) async throws -> ToolProcessResult {
        try await run(onLine: onLine, onOutput: nil)
    }

    func capture(limit: Int) async throws -> (status: Int32, data: Data) {
        let answer = try await captureWithErrors(limit: limit)
        return (answer.status, answer.data)
    }

    /// `capture`, with the last 64 KB the tool wrote to standard error.
    func captureWithErrors(limit: Int) async throws -> (status: Int32, data: Data, errors: String) {
        let capture = Capture()
        do {
            let result = try await run(onLine: nil) { chunk in
                let fits = capture.state.withLock {
                    guard chunk.count <= limit - $0.data.count else {
                        $0.overflow = true
                        return false
                    }
                    $0.data.append(chunk)
                    return true
                }
                if !fits { self.cancel() }
                return fits
            }
            return (result.status, capture.state.withLock { $0.data }, result.errors)
        } catch is CancellationError {
            try Task.checkCancellation()
            if capture.state.withLock({ $0.overflow }) { throw OutputLimitExceeded() }
            throw CancellationError()
        }
    }

    /// Spawns now and returns: standard output reaches `onOutput` in order, then `onExit` runs once.
    @discardableResult
    func start(
        onOutput: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (ToolProcessResult) -> Void
    ) throws -> pid_t {
        try launch(onLine: nil, onOutput: { onOutput($0); return true }, done: onExit)
    }

    /// False when the child no longer reads, or would not take the bytes without blocking.
    @discardableResult
    func write(_ data: Data) -> Bool {
        state.withLock { state in
            guard let fd = state.input else { return false }
            return Self.write(data, to: fd)
        }
    }

    func closeInput() {
        state.withLock { state in
            if let fd = state.input { close(fd) }
            state.input = nil
        }
    }

    /// Ends the whole group and returns once the child is reaped; a group that ignores SIGTERM is killed
    /// after `grace`, so the calling thread waits that long at most before the kill.
    func terminate(grace: Duration? = nil) {
        closeInput()
        let first = state.withLock { state -> Bool in
            state.cancelled = true
            guard let pid = state.pid, !state.terminating else { return false }
            state.terminating = true
            signal(pid, SIGTERM)
            return true
        }
        if first, reaped.wait(timeout: .now() + (grace ?? self.grace).timeInterval) == .timedOut {
            state.withLock { if let pid = $0.pid { signal(pid, SIGKILL) } }
        }
        reaped.wait()
    }

    private func run(
        onLine: (@Sendable (String) -> Void)?, onOutput: (@Sendable (Data) -> Bool)?
    ) async throws -> ToolProcessResult {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result = try await withCheckedThrowingContinuation { continuation in
                do {
                    _ = try launch(onLine: onLine, onOutput: onOutput) { continuation.resume(returning: $0) }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            let ended = state.withLock { (cancelled: $0.cancelled, timedOut: $0.timedOut) }
            if ended.timedOut {
                try Task.checkCancellation()
                throw TimedOut()
            }
            if ended.cancelled { throw CancellationError() }
            return result
        } onCancel: { cancel() }
    }

    /// Spawns with every pipe in place; `done` gets the result once the pipes and the process have ended.
    private func launch(
        onLine: (@Sendable (String) -> Void)?, onOutput: (@Sendable (Data) -> Bool)?,
        done: @escaping @Sendable (ToolProcessResult) -> Void
    ) throws -> pid_t {
        let errors = try Self.pipe()
        var owned = [errors.read, errors.write]
        let pid: pid_t
        // A passed descriptor takes the output whole: no pipe is made and nothing is split into lines.
        var output: (read: Int32, write: Int32)?
        var feed: (read: Int32, write: Int32)?
        do {
            let target: Int32
            if let standardOutput {
                target = standardOutput
            } else {
                let pipe = try Self.pipe()
                owned += [pipe.read, pipe.write]
                output = pipe
                target = pipe.write
            }
            switch input {
            case .pipe, .data:
                let pipe = try Self.pipe()
                owned += [pipe.read, pipe.write]
                feed = pipe
                _ = fcntl(pipe.write, F_SETNOSIGPIPE, 1)
            case .null, .descriptor: break
            }
            pid = try state.withLock { state in
                guard !state.cancelled else { throw CancellationError() }
                guard !state.started else { throw POSIXError(.EINVAL) }
                state.started = true
                let pid = try spawn(output: target, errors: errors.write, input: feed?.read)
                state.pid = pid
                reaped.enter()
                reaper?.track(self)
                if case .pipe = input, let feed {
                    _ = fcntl(feed.write, F_SETFL, fcntl(feed.write, F_GETFL) | O_NONBLOCK)
                    state.input = feed.write
                }
                return pid
            }
        } catch {
            for fd in owned { close(fd) }
            throw error
        }
        if let output { close(output.write) }
        close(errors.write)
        if let feed {
            close(feed.read)
            if case .data(let bytes) = input {
                _ = Self.write(bytes, to: feed.write)
                close(feed.write)
            }
        }
        collect(pid: pid, output: output?.read, errors: errors.read, onLine: onLine, onOutput: onOutput) { [self] in
            reaper?.forget(self)
            closeInput()
            done($0)
        }
        return pid
    }

    func cancel() {
        let pid = state.withLock { state -> pid_t? in
            state.cancelled = true
            guard let pid = state.pid else { return nil }
            signal(pid, SIGTERM)
            return pid
        }
        guard let pid else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + grace.timeInterval) { [self] in
            state.withLock { if $0.pid == pid { signal(pid, SIGKILL) } }
        }
    }

    /// A bound in `limits` passed: the group ends as a cancel ends it, and the run reports why.
    private func expire() {
        state.withLock { $0.timedOut = true }
        cancel()
    }

    /// The group's SIGKILL now, for a shutdown that cannot wait for the grace period.
    fileprivate func killGroup() {
        state.withLock { if let pid = $0.pid { signal(pid, SIGKILL) } }
    }

    /// Waits for the reap until `deadline`; true once the child is gone.
    fileprivate func waitReaped(until deadline: DispatchTime) -> Bool { reaped.wait(timeout: deadline) == .success }

    private func spawn(output: Int32, errors: Int32, input: Int32?) throws -> pid_t {
        var actions = posix_spawn_file_actions_t(bitPattern: 0)
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // A passed descriptor stays the caller's to close; one it reads shares its offset with the child.
        switch (self.input, input) {
        case (.descriptor(let fd), _): posix_spawn_file_actions_adddup2(&actions, fd, 0)
        case (_, let fd?): posix_spawn_file_actions_adddup2(&actions, fd, 0)
        default: posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        }
        posix_spawn_file_actions_adddup2(&actions, output, 1)
        posix_spawn_file_actions_adddup2(&actions, errors, 2)
        if let workingDirectory { posix_spawn_file_actions_addchdir(&actions, workingDirectory.path) }
        var attributes = posix_spawnattr_t(bitPattern: 0)
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var everySignal = sigset_t()
        sigfillset(&everySignal)
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF))
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in argv + envp { free(pointer) } }
        var pid: pid_t = 0
        let code = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
        return pid
    }

    /// Reads both pipes and reaps the child from dispatch sources, so no thread waits for the run's whole life.
    private func collect(
        pid: pid_t, output: Int32?, errors: Int32,
        onLine: (@Sendable (String) -> Void)?, onOutput: (@Sendable (Data) -> Bool)?,
        done: @escaping @Sendable (ToolProcessResult) -> Void
    ) {
        let queue = DispatchQueue(label: "tinykast.child", qos: .utility)
        let collected = Collected(done, open: output == nil ? 2 : 3)
        let quiet = limits.quiet.map { limit -> DispatchSourceTimer in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + limit.timeInterval)
            timer.setEventHandler { [self] in expire() }
            return timer
        }
        let deadline = limits.deadline.map { limit -> DispatchWorkItem in
            let work = DispatchWorkItem { [self] in expire() }
            queue.asyncAfter(deadline: .now() + limit.timeInterval, execute: work)
            return work
        }
        let heard = { [limit = limits.quiet] in
            if let limit { quiet?.schedule(deadline: .now() + limit.timeInterval) }
        }
        let ended = {
            guard collected.close() else { return }
            quiet?.cancel()
            deadline?.cancel()
        }
        let lines = output.map { output in
            Self.reader(output, queue: queue, ended: {
                if let rest = collected.rest() { onLine?(rest) }
                ended()
            }, body: { chunk in
                heard()
                if let onOutput { return onOutput(chunk) }
                for line in collected.append(chunk, splitting: onLine != nil) { onLine?(line) }
                return true
            })
        }
        let diagnostics = Self.reader(errors, queue: queue, ended: ended) { chunk in
            heard()
            collected.appendErrors(chunk)
            return true
        }
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
        let reap: @Sendable () -> Void = { [self] in
            guard collected.markReaped() else { return }
            // Helpers left behind would hold the pipes open; the group dies with its leader.
            let raw = state.withLock { state -> Int32 in
                signal(pid, SIGKILL)
                var raw: Int32 = 0
                while waitpid(pid, &raw, 0) == -1, errno == EINTR {}
                state.pid = nil
                return raw
            }
            reaped.leave()
            let ended = raw & 0x7F
            collected.exit(ended == 0 ? (raw >> 8) & 0xFF : 128 + ended, signal: ended == 0 ? nil : ended)
            exit.cancel()
            // A helper that left the group keeps a pipe open; what it holds is not waited for.
            queue.asyncAfter(deadline: .now() + .seconds(1)) {
                lines?.cancel()
                diagnostics.cancel()
            }
        }
        exit.setEventHandler(handler: reap)
        exit.setCancelHandler(handler: ended)
        quiet?.activate()
        lines?.activate()
        diagnostics.activate()
        exit.activate()
        // A child gone before its source was armed is still seen: the wait leaves it to `reap`.
        queue.async {
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { reap() }
        }
    }

    /// A read source that drains `fd` without blocking and closes it when the pipe ends or `body` refuses more.
    private static func reader(
        _ fd: Int32, queue: DispatchQueue, ended: @escaping () -> Void, body: @escaping (Data) -> Bool
    ) -> DispatchSourceRead {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 16_384)
            // A bounded turn, so a tool that floods one pipe cannot starve the other, the exit or a limit.
            for _ in 0..<16 {
                let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if count > 0 {
                    if !body(Data(buffer[..<count])) { return source.cancel() }
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    return source.cancel()
                } else if errno == EAGAIN {
                    return
                }
            }
        }
        source.setCancelHandler {
            close(fd)
            ended()
        }
        return source
    }

    /// Every byte, retrying an interrupted write; a full non-blocking pipe stops it with false.
    private static func write(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress.map { $0 + sent }, bytes.count - sent)
                if count > 0 {
                    sent += count
                } else if errno != EINTR {
                    return false
                }
            }
            return true
        }
    }

    /// Invalid UTF-8 from a tool becomes replacement characters rather than a dropped line.
    fileprivate static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    private static func pipe() throws -> (read: Int32, write: Int32) {
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        return (fds[0], fds[1])
    }
}

/// How a tool ended: `status` is its exit code, or 128 plus the signal that ended it.
struct ToolProcessResult: Sendable, Equatable {
    let status: Int32
    let output: String
    let errors: String
    var signal: Int32?
}

/// A tool that exited non-zero; it reads as the last line the tool wrote to standard error.
struct ToolProcessFailure: LocalizedError {
    let result: ToolProcessResult

    var errorDescription: String? {
        result.errors.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
            ?? String(localized: "Tool exited with status \(result.status).", table: "Tinykast")
    }
}

/// The children one tool lookup started, so a shutdown can end every group before it returns.
final class ChildProcessReaper: Sendable {
    private let live = Mutex<[ObjectIdentifier: ChildProcess]>([:])

    func track(_ child: ChildProcess) { live.withLock { $0[ObjectIdentifier(child)] = child } }

    func forget(_ child: ChildProcess) { live.withLock { $0[ObjectIdentifier(child)] = nil } }

    /// SIGTERM, up to `grace` for the groups to exit, then SIGKILL for the rest, all before it returns.
    func terminateAll(grace: Duration = .milliseconds(100)) {
        let children = live.withLock { Array($0.values) }
        guard !children.isEmpty else { return }
        for child in children { child.cancel() }
        let deadline = DispatchTime.now() + grace.timeInterval
        for child in children where !child.waitReaped(until: deadline) { child.killGroup() }
    }
}

private final class Capture: Sendable {
    let state = Mutex((data: Data(), overflow: false))
}

/// One run's output and exit; every caller is on the run's own serial queue.
private final class Collected: Sendable {
    private struct State {
        var output = OutputTail()
        var errors = OutputTail()
        var pending = Data()
        var status: Int32 = 0
        var signal: Int32?
        var reaped = false
        /// The pipes that are read and the process: the run is over when each has ended.
        var open: Int
        var done: (@Sendable (ToolProcessResult) -> Void)?
    }

    private let state: Mutex<State>

    init(_ done: @escaping @Sendable (ToolProcessResult) -> Void, open: Int) {
        state = Mutex(State(open: open, done: done))
    }

    /// The whole lines `chunk` completes; yt-dlp redraws its progress with a bare CR, so CR ends one too.
    func append(_ chunk: Data, splitting: Bool) -> [String] {
        state.withLock { state in
            state.output.append(chunk)
            guard splitting else { return [] }
            state.pending.append(chunk)
            var lines: [String] = []
            while let end = state.pending.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                if end > state.pending.startIndex { lines.append(ChildProcess.text(state.pending[..<end])) }
                state.pending.removeSubrange(...end)
            }
            return lines
        }
    }

    func appendErrors(_ chunk: Data) { state.withLock { $0.errors.append(chunk) } }

    /// The last line when the tool ended without a newline.
    func rest() -> String? {
        state.withLock { state in
            defer { state.pending = Data() }
            return state.pending.isEmpty ? nil : ChildProcess.text(state.pending)
        }
    }

    func markReaped() -> Bool {
        state.withLock { state in
            defer { state.reaped = true }
            return !state.reaped
        }
    }

    func exit(_ code: Int32, signal: Int32?) {
        state.withLock {
            $0.status = code
            $0.signal = signal
        }
    }

    /// True when this was the last one, after the run's result went to its caller.
    func close() -> Bool {
        let finished = state.withLock { state -> (@Sendable (ToolProcessResult) -> Void, ToolProcessResult)? in
            state.open -= 1
            guard state.open == 0, let done = state.done else { return nil }
            state.done = nil
            return (done, ToolProcessResult(
                status: state.status, output: state.output.text, errors: state.errors.text, signal: state.signal))
        }
        guard let finished else { return false }
        finished.0(finished.1)
        return true
    }
}

/// The last 64 KB a tool printed; earlier lines only ever matter as progress.
private struct OutputTail: Sendable {
    private var data = Data()
    private let limit = 65_536

    mutating func append(_ chunk: Data) {
        data.append(chunk)
        if data.count > limit { data.removeFirst(data.count - limit) }
    }

    var text: String { ChildProcess.text(data) }
}

private extension Duration {
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
