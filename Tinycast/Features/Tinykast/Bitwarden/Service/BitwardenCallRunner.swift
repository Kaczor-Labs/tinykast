import Foundation

/// Runs `bw` calls by `BitwardenCallQueue`'s rules; each call's place is taken before it returns.
@MainActor
final class BitwardenCallRunner {
    typealias Ticket = BitwardenCallQueue.Ticket

    private enum Gate { case open, dropped }

    private var queue = BitwardenCallQueue()
    private var gates: [Int: Gate] = [:]
    private var waiters: [Int: CheckedContinuation<Void, any Error>] = [:]
    private var cancels: [Int: () -> Void] = [:]

    var isIdle: Bool { queue.active == nil }

    /// Queued now, in order; the task throws `CancellationError` when a lock drops or kills it.
    func enqueue<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) -> Task<T, any Error> {
        let (ticket, startsNow) = queue.submit()
        let task = Task { try await self.execute(ticket, startsNow: startsNow, work) }
        cancels[ticket.id] = { task.cancel() }
        return task
    }

    /// Drops every waiting call and ends the running one; `work` starts only after its child is reaped.
    func lock(_ work: @escaping @Sendable () async throws -> Void) -> Task<Void, any Error> {
        let plan = queue.lock()
        for ticket in plan.dropped {
            cancels[ticket.id] = nil
            settle(ticket.id, .dropped)
        }
        if let kill = plan.kill { cancels[kill.id]?() }
        let task = Task { try await self.execute(plan.lockTicket, startsNow: plan.startsNow, work) }
        cancels[plan.lockTicket.id] = { task.cancel() }
        return task
    }

    private func execute<T: Sendable>(
        _ ticket: Ticket, startsNow: Bool, _ work: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        if !startsNow { try await wait(ticket) }
        defer { advance(ticket) }
        try Task.checkCancellation()
        return try await work()
    }

    private func wait(_ ticket: Ticket) async throws {
        switch gates.removeValue(forKey: ticket.id) {
        case .open: return
        case .dropped: throw CancellationError()
        case nil: break
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiters[ticket.id] = $0 }
        } onCancel: {
            Task { @MainActor in self.withdraw(ticket) }
        }
    }

    private func withdraw(_ ticket: Ticket) {
        guard let waiter = waiters.removeValue(forKey: ticket.id) else { return }
        queue.withdraw(ticket)
        cancels[ticket.id] = nil
        waiter.resume(throwing: CancellationError())
    }

    private func advance(_ ticket: Ticket) {
        cancels[ticket.id] = nil
        guard let next = queue.finish(ticket) else { return }
        settle(next.id, .open)
    }

    private func settle(_ id: Int, _ gate: Gate) {
        guard let waiter = waiters.removeValue(forKey: id) else {
            gates[id] = gate
            return
        }
        switch gate {
        case .open: waiter.resume()
        case .dropped: waiter.resume(throwing: CancellationError())
        }
    }
}
