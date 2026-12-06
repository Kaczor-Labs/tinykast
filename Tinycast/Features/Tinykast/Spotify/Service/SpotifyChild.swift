import Foundation
import Synchronization

/// A child process in a process group of its own, so one signal reaches everything it started.
final class SpotifyChild: Sendable {
    struct Exit: Sendable, Equatable {
        /// The exit code, or -1 when a signal ended it.
        let code: Int32
        let signal: Int32?
    }

    enum SpawnError: Error {
        case pipe(Int32)
        case spawn(Int32)
    }

    private struct State {
        var input: Int32?
        var exit: Exit?
        var isTerminating = false
    }

    /// Whether the output descriptor is still this child's; held by the reader, which may outlive the child.
    private final class Gate: Sendable {
        let isOpen = Mutex(true)
    }

    let processID: pid_t
    private let state: Mutex<State>
    /// Held for a whole `terminate`, so a second caller waits for the first one's reap.
    private let termination = Mutex(())
    private let queue: DispatchQueue
    private let output: Int32
    private let gate = Gate()
    private let onOutput: @Sendable (Data) -> Void
    private let onExit: @Sendable (Exit) -> Void
    private let signal: @Sendable (pid_t, Int32) -> Void

    /// `onOutput` gets standard output in order, then `onExit` runs once; both on a queue of the child's own.
    static func spawn(
        _ executable: URL, arguments: [String], onOutput: @escaping @Sendable (Data) -> Void = { _ in },
        onExit: @escaping @Sendable (Exit) -> Void,
        signal: @escaping @Sendable (pid_t, Int32) -> Void = { _ = killpg($0, $1) }
    ) throws -> SpotifyChild {
        var inputPipe: [Int32] = [-1, -1]
        var outputPipe: [Int32] = [-1, -1]
        guard pipe(&inputPipe) == 0 else { throw SpawnError.pipe(errno) }
        guard pipe(&outputPipe) == 0 else {
            let code = errno
            inputPipe.forEach { close($0) }
            throw SpawnError.pipe(code)
        }
        let (childInput, input, output, childOutput) = (inputPipe[0], inputPipe[1], outputPipe[0], outputPipe[1])
        for descriptor in [input, output] {
            _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
            close(childInput)
            close(childOutput)
        }
        posix_spawn_file_actions_adddup2(&actions, childInput, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, childOutput, STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var everySignal = sigset_t()
        var noSignal = sigset_t()
        sigfillset(&everySignal)
        sigemptyset(&noSignal)
        posix_spawnattr_setsigdefault(&attributes, &everySignal)
        posix_spawnattr_setsigmask(&attributes, &noSignal)
        posix_spawnattr_setpgroup(&attributes, 0)
        // Only the three descriptors above cross over: a pipe another child holds open would never see EOF.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var pid: pid_t = 0
        let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
        let envp = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        let status = posix_spawn(&pid, executable.path, &actions, &attributes, argv, envp)
        guard status == 0 else {
            close(input)
            close(output)
            throw SpawnError.spawn(status)
        }
        return SpotifyChild(
            processID: pid, input: input, output: output, onOutput: onOutput, onExit: onExit, signal: signal)
    }

    private init(
        processID: pid_t, input: Int32, output: Int32, onOutput: @escaping @Sendable (Data) -> Void,
        onExit: @escaping @Sendable (Exit) -> Void, signal: @escaping @Sendable (pid_t, Int32) -> Void
    ) {
        self.processID = processID
        self.signal = signal
        self.output = output
        self.onOutput = onOutput
        self.onExit = onExit
        state = Mutex(State(input: input))
        queue = DispatchQueue(label: "tinykast.spotify.child.\(processID)")
        let reader = DispatchSource.makeReadSource(fileDescriptor: output, queue: queue)
        reader.setEventHandler { [weak self] in
            if self?.drain() != false { reader.cancel() }
        }
        reader.setCancelHandler { [gate] in
            gate.isOpen.withLock { $0 = false }
            close(output)
        }
        let watcher = DispatchSource.makeProcessSource(identifier: processID, eventMask: .exit, queue: queue)
        watcher.setEventHandler { [weak self] in
            watcher.cancel()
            self?.reap(wait: false)
        }
        reader.resume()
        watcher.resume()
    }

    deinit { closeInput() }

    var isRunning: Bool { state.withLock { $0.exit == nil } }

    /// False when the child no longer reads, or would not take the bytes without blocking.
    @discardableResult
    func write(_ data: Data) -> Bool {
        state.withLock { state in
            guard let input = state.input else { return false }
            return data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let count = Darwin.write(input, bytes.baseAddress.map { $0 + sent }, bytes.count - sent)
                    if count > 0 {
                        sent += count
                    } else if errno != EINTR {
                        return false
                    }
                }
                return true
            }
        }
    }

    func closeInput() {
        state.withLock { state in
            if let input = state.input { close(input) }
            state.input = nil
        }
    }

    /// Ends the whole group and returns once the child is gone; a group that ignores SIGTERM is killed
    /// after `grace`, so the caller's thread waits that long at most.
    func terminate(grace: TimeInterval = 0.25) {
        closeInput()
        termination.withLock { _ in
            // Only the first caller signals: a reaped child's id may already be someone else's.
            let isFirst = state.withLock { state in
                guard !state.isTerminating, state.exit == nil else { return false }
                state.isTerminating = true
                return true
            }
            guard isFirst else { return }
            signal(processID, SIGTERM)
            let deadline = Date().addingTimeInterval(grace)
            while !hasExited(), Date() < deadline { usleep(2000) }
            signal(processID, SIGKILL)
            reap(wait: true)
        }
    }

    /// Runs to exit with `input` on standard input; returns at most `limit` bytes of what it printed.
    static func run(
        _ executable: URL, arguments: [String], input: Data? = nil, limit: Int = 65_536, timeout: Duration
    ) async throws -> (exit: Exit, output: Data) {
        let collected = Mutex(Data())
        let (exits, continuation) = AsyncStream<Exit>.makeStream()
        let child = try spawn(
            executable, arguments: arguments,
            onOutput: { chunk in collected.withLock { if $0.count < limit { $0.append(chunk.prefix(limit - $0.count)) } } },
            onExit: {
                continuation.yield($0)
                continuation.finish()
            })
        if let input { child.write(input) }
        child.closeInput()
        let deadline = Task {
            try await Task.sleep(for: timeout)
            child.terminate()
        }
        defer { deadline.cancel() }
        let exit = await withTaskCancellationHandler {
            await exits.first { _ in true }
        } onCancel: {
            child.terminate()
        }
        try Task.checkCancellation()
        return (exit ?? Exit(code: -1, signal: nil), collected.withLock { $0 })
    }

    /// True once the descriptor reached its end; a closed one is never read, since its number may be reused.
    private func drain() -> Bool {
        guard gate.isOpen.withLock({ $0 }) else { return true }
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while true {
            let count = read(output, &buffer, buffer.count)
            if count > 0 {
                onOutput(Data(buffer[0..<count]))
            } else if count == 0 {
                return true
            } else if errno != EINTR {
                return errno != EAGAIN
            }
        }
    }

    private func hasExited() -> Bool {
        var info = siginfo_t()
        let result = waitid(P_PID, id_t(processID), &info, WEXITED | WNOHANG | WNOWAIT)
        return result != 0 || info.si_pid == processID
    }

    private func reap(wait: Bool) {
        let exit: Exit? = state.withLock { state in
            guard state.exit == nil, wait || !state.isTerminating else { return nil }
            var status: Int32 = 0
            var result = waitpid(processID, &status, wait ? 0 : WNOHANG)
            while result == -1, errno == EINTR { result = waitpid(processID, &status, wait ? 0 : WNOHANG) }
            guard result == processID else { return nil }
            let signal = status & 0x7f
            let exit = signal == 0 ? Exit(code: (status >> 8) & 0xff, signal: nil) : Exit(code: -1, signal: signal)
            state.exit = exit
            return exit
        }
        guard let exit else { return }
        queue.async { [self] in
            _ = drain()
            onExit(exit)
        }
    }
}
