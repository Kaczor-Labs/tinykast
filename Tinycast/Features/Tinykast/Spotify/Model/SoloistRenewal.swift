import Foundation

/// How long a Soloist build has left: Spotify lets one run for 90 days from its build date.
enum SoloistRenewal: Equatable, Sendable {
    case fresh(daysLeft: Int)
    /// In its last 30 days, when the helper fetches the next build.
    case due(daysLeft: Int)
    case expired

    static let day: TimeInterval = 86_400
    static let lifetime: TimeInterval = 90 * day
    static let window: TimeInterval = 30 * day

    init(builtAt: TimeInterval, now: Date) {
        let left = builtAt + Self.lifetime - now.timeIntervalSince1970
        let daysLeft = Int((left / Self.day).rounded(.down))
        if left <= 0 {
            self = .expired
        } else if left <= Self.window {
            self = .due(daysLeft: daysLeft)
        } else {
            self = .fresh(daysLeft: daysLeft)
        }
    }
}

/// Decides when a build's age is worth a warning: once a day while renewal is due, once when it expired.
struct SoloistRenewalPolicy: Sendable {
    struct Decision: Equatable, Sendable {
        let state: SoloistRenewal
        let warns: Bool
        /// Seconds until the build should be looked at again; nil once nothing more can change.
        let nextCheck: TimeInterval?
    }

    private var lastWarning: Date?
    private var warnedExpired = false

    mutating func evaluate(builtAt: TimeInterval, now: Date) -> Decision {
        let state = SoloistRenewal(builtAt: builtAt, now: now)
        switch state {
        case .fresh:
            warnedExpired = false
            let opens = builtAt + SoloistRenewal.lifetime - SoloistRenewal.window - now.timeIntervalSince1970
            return Decision(state: state, warns: false, nextCheck: max(opens, 60))
        case .due:
            warnedExpired = false
            let warns = lastWarning.map { now.timeIntervalSince($0) >= SoloistRenewal.day } ?? true
            if warns { lastWarning = now }
            return Decision(state: state, warns: warns, nextCheck: SoloistRenewal.day)
        case .expired:
            let warns = !warnedExpired
            warnedExpired = true
            if warns { lastWarning = now }
            return Decision(state: state, warns: warns, nextCheck: nil)
        }
    }
}

/// How long to wait before the next try; each failure doubles it up to a cap.
struct SoloistBackoff: Sendable, Equatable {
    let base: Duration
    let cap: Duration
    private(set) var attempts = 0

    init(base: Duration, cap: Duration) {
        self.base = base
        self.cap = cap
    }

    mutating func next() -> Duration {
        let delay = min(base * (1 << min(attempts, 16)), cap)
        attempts += 1
        return delay
    }

    mutating func reset() { attempts = 0 }
}

/// The helper's `soloist ensure --json` report, as far as the app reads it.
struct SoloistInstall: Decodable, Sendable, Equatable {
    struct Build: Decodable, Sendable, Equatable {
        let version: String
        /// Unix seconds.
        let builtAt: TimeInterval

        enum CodingKeys: String, CodingKey {
            case version
            case builtAt = "built_at"
        }
    }

    /// `ok`, `renewal_due`, `expired`, `missing` or `invalid`.
    let status: String
    let usable: Bool
    /// `none`, `installed`, `renewed` or `rolled_back`.
    let action: String
    let binary: String?
    let build: Build?
    let detail: String?

    static func decode(_ data: Data) throws -> SoloistInstall {
        try JSONDecoder().decode(SoloistInstall.self, from: data)
    }
}
