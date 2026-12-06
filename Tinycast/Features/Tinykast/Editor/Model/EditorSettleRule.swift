import Foundation

/// Decides when a file a writer is still touching has stopped changing: two equal samples in a row.
struct EditorSettleRule: Sendable {
    enum Step: Sendable, Equatable {
        case wait(ms: Int)
        case settled(EditorDiskIdentity)
        /// The path stayed missing; a size of zero is a real, empty file and never means this.
        case gone
    }

    static let intervalMs = 150
    static let capMs = 2000

    private var previous: EditorDiskIdentity??
    private var waitedMs = 0

    /// A sample is what `stat` returned, or nil when the path does not exist.
    mutating func observe(_ sample: EditorDiskIdentity?) -> Step {
        let last = previous
        previous = .some(sample)
        let wait = min(Self.intervalMs, Self.capMs - waitedMs)
        if let last, last == sample { return Self.verdict(sample) }
        guard wait > 0 else { return Self.verdict(sample) }
        waitedMs += wait
        return .wait(ms: wait)
    }

    private static func verdict(_ sample: EditorDiskIdentity?) -> Step {
        sample.map(Step.settled) ?? .gone
    }
}
