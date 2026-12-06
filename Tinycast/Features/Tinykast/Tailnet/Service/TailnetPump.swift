import Darwin
import Foundation
import Synchronization

/// Copies one pipe into another: the next block is read only when the last one was written.
final class TailnetPump: Sendable {
    enum End: Sendable, Equatable {
        case endOfInput
        case failed(Int32)
        case cancelled
    }

    private enum Step {
        case wait, read
        case end(End)
    }

    private struct State {
        var written: Int64 = 0
        var held = 0
        var peak = 0
        /// What the read in flight has given so far; a read that gives nothing is the end of the input.
        var block = 0
        var reading = false
        var end: End?
        var open = 0
        var channels: (input: DispatchIO, output: DispatchIO)?
        var continuation: CheckedContinuation<End, Never>?
    }

    /// One read's worth, which is the most the pump ever holds.
    static let highWater = 65_536

    private let source: Int32
    private let target: Int32
    private let queue = DispatchQueue(label: "tinykast.tailnet.pump", qos: .utility)
    private let state = Mutex(State())

    /// Both descriptors stay the caller's, to close once `run` has returned.
    init(from source: Int32, to target: Int32) {
        self.source = source
        self.target = target
    }

    /// Bytes the target has taken.
    var written: Int64 { state.withLock { $0.written } }

    /// The most that was ever read and not yet written.
    var peakHeld: Int { state.withLock { $0.peak } }

    /// Returns when the copy has ended and no channel holds either descriptor any more.
    func run() async -> End {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // A reader that died ends a write with EPIPE, never the app with a signal.
                _ = fcntl(target, F_SETNOSIGPIPE, 1)
                state.withLock {
                    $0.continuation = continuation
                    $0.open = 2
                }
                let input = DispatchIO(type: .stream, fileDescriptor: source, queue: queue) { [self] _ in released() }
                let output = DispatchIO(type: .stream, fileDescriptor: target, queue: queue) { [self] _ in released() }
                input.setLimit(lowWater: 1)
                input.setLimit(highWater: Self.highWater)
                let ended = state.withLock { state -> Bool in
                    state.channels = (input, output)
                    return state.end != nil
                }
                guard ended else { return queue.async { [self] in read() } }
                input.close(flags: .stop)
                output.close(flags: .stop)
            }
        } onCancel: { cancel() }
    }

    /// Interrupts a read or write in flight; `run` then returns `.cancelled`.
    func cancel() { finish(.cancelled) }

    private func read() {
        let input = state.withLock { state -> DispatchIO? in
            guard state.end == nil else { return nil }
            state.reading = true
            state.block = 0
            return state.channels?.input
        }
        input?.read(offset: 0, length: Self.highWater, queue: queue) { [self] done, data, error in
            if let data, !data.isEmpty { write(data) }
            guard done else { return }
            state.withLock { $0.reading = false }
            if error == 0 { advance() } else { finish(.failed(error)) }
        }
    }

    private func write(_ data: DispatchData) {
        let count = data.count
        let output = state.withLock { state -> DispatchIO? in
            state.block += count
            state.held += count
            state.peak = max(state.peak, state.held)
            return state.channels?.output
        }
        output?.write(offset: 0, data: data, queue: queue) { [self] done, rest, error in
            guard done else { return }
            state.withLock {
                $0.held -= count
                $0.written += Int64(count - (rest?.count ?? 0))
            }
            if error == 0 { advance() } else { finish(.failed(error)) }
        }
    }

    /// Runs after each read and each write: the next block is asked for only when nothing is held.
    private func advance() {
        let step = state.withLock { state -> Step in
            guard state.end == nil, !state.reading, state.held == 0 else { return .wait }
            return state.block == 0 ? .end(.endOfInput) : .read
        }
        switch step {
        case .wait: break
        case .read: read()
        case .end(let end): finish(end)
        }
    }

    /// The first end wins; closing the channels interrupts whatever the other side still waits for.
    private func finish(_ end: End) {
        let channels = state.withLock { state -> (input: DispatchIO, output: DispatchIO)? in
            guard state.end == nil else { return nil }
            state.end = end
            return state.channels
        }
        channels?.input.close(flags: .stop)
        channels?.output.close(flags: .stop)
    }

    /// A channel let go of its descriptor; after both, the caller may close them.
    private func released() {
        let ended = state.withLock { state -> (CheckedContinuation<End, Never>, End)? in
            state.open -= 1
            guard state.open == 0, let continuation = state.continuation else { return nil }
            state.continuation = nil
            state.channels = nil
            return (continuation, state.end ?? .cancelled)
        }
        if let ended { ended.0.resume(returning: ended.1) }
    }
}
