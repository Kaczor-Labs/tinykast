import Foundation

/// One `bw` child at a time, in order; a lock drops the line and runs only after the reap.
struct BitwardenCallQueue: Sendable, Equatable {
    struct Ticket: Hashable, Sendable {
        let id: Int
        let generation: Int
    }

    /// What a lock asks of the runner, in order.
    struct LockPlan: Equatable, Sendable {
        /// Running now: its process group is killed and reaped before `lockTicket` may start.
        let kill: Ticket?
        let dropped: [Ticket]
        let lockTicket: Ticket
        let startsNow: Bool
    }

    private(set) var active: Ticket?
    private(set) var pending: [Ticket] = []
    private(set) var generation = 0
    private var nextID = 0

    /// Starts at once when nothing runs, else waits behind every call already in.
    mutating func submit() -> (ticket: Ticket, startsNow: Bool) {
        let ticket = issue()
        guard active == nil else {
            pending.append(ticket)
            return (ticket, false)
        }
        active = ticket
        return (ticket, true)
    }

    /// The running call ended and its child was reaped; returns the call that starts next.
    mutating func finish(_ ticket: Ticket) -> Ticket? {
        guard active == ticket else { return nil }
        active = nil
        guard !pending.isEmpty else { return nil }
        let next = pending.removeFirst()
        active = next
        return next
    }

    /// A waiting call whose caller gave up leaves the line.
    mutating func withdraw(_ ticket: Ticket) {
        pending.removeAll { $0 == ticket }
    }

    mutating func lock() -> LockPlan {
        generation += 1
        let dropped = pending
        let lockTicket = issue()
        guard let running = active else {
            pending = []
            active = lockTicket
            return LockPlan(kill: nil, dropped: dropped, lockTicket: lockTicket, startsNow: true)
        }
        pending = [lockTicket]
        return LockPlan(kill: running, dropped: dropped, lockTicket: lockTicket, startsNow: false)
    }

    func isCurrent(_ ticket: Ticket) -> Bool { ticket.generation == generation }

    private mutating func issue() -> Ticket {
        nextID += 1
        return Ticket(id: nextID, generation: generation)
    }
}
