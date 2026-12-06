import Foundation

/// Why the add-on cannot go on; a fixed code, never `bw`'s own text, so it is safe to publish.
enum BitwardenErrorCode: String, Sendable, Equatable, CaseIterable {
    case binaryMissing
    case binaryUnsafe
    case dataDirectoryUnsafe
    case alreadyRunning
    case notLoggedIn
    case invalidPassword
    case wrongPassword
    case timedOut
    case cliFailed
    case decodeFailed
}

/// What the main app publishes for the Settings process: no email, server, item name or count.
struct BitwardenStatus: Sendable, Equatable {
    enum State: String, Sendable, Equatable {
        case unconfigured, locked, unlocked
    }

    static let stateKey = "bitwarden.status.state"
    static let versionKey = "bitwarden.status.bwVersion"
    static let lastErrorKey = "bitwarden.status.lastError"
    static let updatedAtKey = "bitwarden.status.updatedAt"

    var state: State
    var bwVersion: String?
    var lastError: BitwardenErrorCode?
    var updatedAt: Date

    /// Every key paired with its value, ready for `TinykastValueStore`.
    var published: [(key: String, value: String?)] {
        [
            (Self.stateKey, state.rawValue),
            (Self.versionKey, bwVersion),
            (Self.lastErrorKey, lastError?.rawValue),
            (Self.updatedAtKey, String(Int(updatedAt.timeIntervalSince1970)))
        ]
    }

    /// A version line is published only when it looks like one, so stray output never leaks.
    static func version(from output: String) -> String? {
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...32).contains(line.count),
              line.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { return nil }
        return line
    }
}

extension BitwardenStatus {
    /// What the Settings process reads back: the four published keys and nothing else.
    init?(reading value: (String) -> String?) {
        guard let raw = value(Self.stateKey), let state = State(rawValue: raw) else { return nil }
        self.init(
            state: state, bwVersion: value(Self.versionKey).flatMap(Self.version(from:)),
            lastError: value(Self.lastErrorKey).flatMap(BitwardenErrorCode.init(rawValue:)),
            updatedAt: Date(timeIntervalSince1970: value(Self.updatedAtKey).flatMap(TimeInterval.init) ?? 0))
    }
}
