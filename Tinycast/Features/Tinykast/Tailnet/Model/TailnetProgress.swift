import Foundation

/// What the Tailnet pill shows: one running file, or how the whole send ended.
enum TailnetPillContent: Sendable, Equatable {
    enum Tone: Sendable, Equatable {
        case success, neutral, danger
    }

    case sending(TailnetProgress)
    case result(String, Tone)
    /// A batch on its way out of the inbox; the percentage is known only when the daemon listed sizes.
    case receiving(count: Int, percent: Int?)
    case received([URL])

    /// A pill with a button; any other lets clicks through to what it covers.
    var takesClicks: Bool {
        switch self {
        case .sending, .received: true
        case .result, .receiving: false
        }
    }

    /// Stays up until its work ends, where a result leaves by itself.
    var isRunning: Bool {
        switch self {
        case .sending, .receiving: true
        case .result, .received: false
        }
    }

    var text: String {
        switch self {
        case .sending(let progress): progress.text
        case .result(let text, _): text
        case .receiving(let count, _): String(localized: "Receiving files: \(count)", table: "Tinykast")
        case .received(let files) where files.count == 1:
            String(localized: "Received \(files[0].lastPathComponent)", table: "Tinykast")
        case .received(let files): String(localized: "Files received: \(files.count)", table: "Tinykast")
        }
    }

    var percent: Int? {
        switch self {
        case .sending(let progress): progress.percent
        case .receiving(_, let percent): percent
        case .result, .received: nil
        }
    }
}

/// One file's place in the queue and how far the local CLI has read it.
struct TailnetProgress: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        /// Bytes handed to the local daemon, never 100: the peer may still be behind.
        case percent(Int)
        /// Every byte was read; the child has not exited yet.
        case finishing
        /// Nothing moved for a while.
        case waiting(device: String)
    }

    static let cap = 99

    let name: String
    let position: Int
    let count: Int
    let phase: Phase

    var percent: Int? {
        if case .percent(let value) = phase { value } else { nil }
    }

    var text: String {
        let subject: String
        switch phase {
        case .percent: subject = name
        case .finishing: subject = String(localized: "Finishing…", table: "Tinykast")
        case .waiting(let device): subject = String(localized: "Waiting for \(device)…", table: "Tinykast")
        }
        guard count > 1 else { return subject }
        return subject + " · " + String(localized: "\(position) of \(count)", table: "Tinykast")
    }

    static func phase(offset: Int64, size: Int64, quiet: TailnetStallWatch.Verdict, device: String) -> Phase {
        guard size > 0, offset < size else { return .finishing }
        if quiet != .moving { return .waiting(device: device) }
        return .percent(min(cap, Int(max(0, offset) * 100 / size)))
    }

    /// The pill's last line for a queue that ran to its end.
    static func summary(
        sent: Int, skipped: Int, lastName: String, device: String
    ) -> (text: String, tone: TailnetPillContent.Tone) {
        let skippedText = String(localized: "Skipped: \(skipped)", table: "Tinykast")
        guard sent > 0 else { return (skippedText, .danger) }
        let sentText = sent == 1
            ? String(localized: "Sent \(lastName) to \(device)", table: "Tinykast")
            : String(localized: "Files sent to \(device): \(sent)", table: "Tinykast")
        return (skipped > 0 ? sentText + " · " + skippedText : sentText, .success)
    }
}

/// Tells a slow transfer from a dead one by whether the shared file offset still moves.
struct TailnetStallWatch: Sendable, Equatable {
    enum Verdict: Sendable, Equatable {
        case moving, waiting, stalled
    }

    /// Past this with no byte moved the pill says it waits.
    static let notice: TimeInterval = 3
    /// Past this with no byte moved and the child alive, the transfer is ended.
    static let limit: TimeInterval = 300

    private var offset: Int64
    private var movedAt: TimeInterval

    init(offset: Int64 = 0, now: TimeInterval) {
        self.offset = offset
        movedAt = now
    }

    mutating func note(offset: Int64, now: TimeInterval) -> Verdict {
        if offset != self.offset {
            self.offset = offset
            movedAt = now
            return .moving
        }
        let quiet = now - movedAt
        return quiet >= Self.limit ? .stalled : quiet >= Self.notice ? .waiting : .moving
    }
}
