import Darwin
import Foundation
import Synchronization

/// A `bw` call that failed: a fixed code, and standard error already capped and redacted.
struct BitwardenFailure: Error, Equatable {
    let code: BitwardenErrorCode
    var detail = ""
}

/// The narrow seam between the module and `bw`; a suite swaps in a fake.
protocol BitwardenBackend: Sendable {
    /// Standard output of one call; `input` is written to its standard input and nowhere else.
    func run(_ command: BitwardenCommand, session: String?, input: BitwardenPasswordLine?) async throws -> Data
}

/// The master password's bytes in one place, so a wipe zeroes the only copy rather than a CoW twin.
final class BitwardenPasswordLine: Sendable {
    private let bytes: Mutex<[UInt8]>

    init(_ bytes: consuming [UInt8]) { self.bytes = Mutex(bytes) }

    func withBytes<R>(_ body: ([UInt8]) throws -> R) throws -> R {
        try bytes.withLock { bytes in try body(bytes) }
    }

    func wipe() { bytes.withLock { BitwardenPassword.wipe(&$0) } }

    deinit { wipe() }
}

/// The real `bw`, one short-lived child per call, in its own process group.
struct BitwardenCLI: BitwardenBackend {
    let binary: BitwardenBinary
    let appData: String
    let home: String
    /// From SIGTERM to SIGKILL when a call is ended.
    var grace: Duration = .seconds(1)

    func run(_ command: BitwardenCommand, session: String?, input: BitwardenPasswordLine?) async throws -> Data {
        var standardInput: Int32?
        if command == .unlock {
            guard let input else { throw BitwardenFailure(code: .invalidPassword) }
            defer { input.wipe() }
            standardInput = try input.withBytes(Self.feed)
        }
        defer { if let standardInput { close(standardInput) } }
        let child = ChildProcess(
            executable: binary.executable, arguments: binary.leadingArguments + command.arguments,
            environment: command.environment(appData: appData, home: home, session: session),
            grace: grace, limits: ChildProcess.Limits(deadline: Self.deadline(command)),
            input: standardInput.map { .descriptor($0) } ?? .null)
        let answer: (status: Int32, data: Data, errors: String)
        do {
            answer = try await child.captureWithErrors(limit: Self.outputLimit(command))
        } catch is CancellationError {
            throw CancellationError()
        } catch is ChildProcess.TimedOut {
            throw BitwardenFailure(code: .timedOut)
        } catch {
            throw BitwardenFailure(code: .cliFailed)
        }
        guard answer.status == 0 else {
            let detail = BitwardenRedactor.redact(answer.errors, secrets: session.map { [$0] } ?? [])
            throw BitwardenFailure(code: Self.classify(answer.errors), detail: detail)
        }
        return answer.data
    }

    static func classify(_ errors: String) -> BitwardenErrorCode {
        if errors.localizedCaseInsensitiveContains("invalid master password") { return .wrongPassword }
        if errors.localizedCaseInsensitiveContains("not logged in") { return .notLoggedIn }
        return .cliFailed
    }

    static func deadline(_ command: BitwardenCommand) -> Duration {
        switch command {
        case .lock: .seconds(5)
        case .version, .status: .seconds(30)
        case .unlock, .getItem, .getTotp: .seconds(60)
        case .sync, .listItems: .seconds(120)
        }
    }

    static func outputLimit(_ command: BitwardenCommand) -> Int {
        switch command {
        case .listItems: 64 << 20
        case .getItem: 4 << 20
        case .version, .status, .unlock, .lock, .sync, .getTotp: 64 << 10
        }
    }

    /// The whole line goes into a pipe before the spawn, so the child only ever reads; fails closed.
    static func feed(_ bytes: [UInt8]) throws -> Int32 {
        guard !bytes.isEmpty else { throw BitwardenFailure(code: .invalidPassword) }
        var fds: [Int32] = [0, 0]
        guard Darwin.pipe(&fds) == 0 else { throw BitwardenFailure(code: .cliFailed) }
        for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(fds[1], F_SETNOSIGPIPE, 1)
        var written = 0
        let complete = bytes.withUnsafeBytes { buffer -> Bool in
            while written < buffer.count {
                let count = write(fds[1], buffer.baseAddress! + written, buffer.count - written)
                if count > 0 {
                    written += count
                } else if count < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
        close(fds[1])
        guard complete else {
            close(fds[0])
            throw BitwardenFailure(code: .cliFailed)
        }
        return fds[0]
    }
}
