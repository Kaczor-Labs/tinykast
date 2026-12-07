import Darwin
import Dispatch
import Synchronization

/// One process's exit, heard from the kernel rather than polled; any process, not only a child.
final class ProcessExitWatch: Sendable {
    private struct State {
        var outcome: Bool?
        var waiters: [CheckedContinuation<Bool, Never>] = []
    }

    private let state = Mutex(State())
    private let source: DispatchSourceProcess

    init(_ pid: pid_t) {
        source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in self?.settle(true) }
        source.activate()
        // Armed after a process that already left: the source never fires for it.
        if kill(pid, 0) != 0, errno == ESRCH { settle(true) }
    }

    deinit { source.cancel() }

    /// True once the process exited; false once `expire` came first.
    func wait() async -> Bool {
        await withCheckedContinuation { continuation in
            let outcome = state.withLock { state -> Bool? in
                if state.outcome == nil { state.waiters.append(continuation) }
                return state.outcome
            }
            if let outcome { continuation.resume(returning: outcome) }
        }
    }

    func expire() { settle(false) }

    private func settle(_ outcome: Bool) {
        let waiters = state.withLock { state -> [CheckedContinuation<Bool, Never>] in
            guard state.outcome == nil else { return [] }
            state.outcome = outcome
            defer { state.waiters = [] }
            return state.waiters
        }
        for waiter in waiters { waiter.resume(returning: outcome) }
    }
}
