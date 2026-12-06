import Foundation

/// When our secret leaves the clipboard: at its deadline or a lock, and only while it is still ours.
struct ClipboardClearPolicy: Sendable, Equatable {
    typealias Instant = ContinuousClock.Instant

    static let settingKey = "bitwarden.clipboardClearSeconds"
    static let never = "never"
    static let defaultSeconds = 20
    static let secondsRange = 10...120

    struct Armed: Sendable, Equatable {
        let changeCount: Int
        /// Nil when the user chose never; a lock or quit still clears it.
        let deadline: Instant?
    }

    private(set) var armed: Armed?

    /// The stored choice: nil for never, the default when unset, clamped into range otherwise.
    static func seconds(stored: String?) -> Int? {
        guard let stored else { return defaultSeconds }
        guard stored != never else { return nil }
        guard let value = Int(stored) else { return defaultSeconds }
        return min(max(value, secondsRange.lowerBound), secondsRange.upperBound)
    }

    /// Our copy landed at `changeCount`; returns the deadline the module's timer waits for.
    mutating func arm(changeCount: Int, now: Instant, seconds: Int?) -> Instant? {
        let deadline = seconds.map { now + .seconds($0) }
        armed = Armed(changeCount: changeCount, deadline: deadline)
        return deadline
    }

    /// True when the board still holds our copy and is due; a newer copy by anyone only disarms.
    mutating func shouldClear(changeCount: Int, now: Instant, force: Bool) -> Bool {
        guard let armed else { return false }
        if !force {
            guard let deadline = armed.deadline, now >= deadline else { return false }
        }
        self.armed = nil
        return changeCount == armed.changeCount
    }
}
