import Foundation

/// The line terminator a file uses on disk; the buffer itself only ever holds LF.
enum EditorLineEnding: Sendable, Equatable {
    case lf
    case crlf
    case cr
    indirect case mixed(dominant: EditorLineEnding)

    /// A file with no terminator at all saves new lines as LF; ties go to LF, then CRLF.
    static func census(lf: Int, crlf: Int, cr: Int) -> EditorLineEnding {
        let counts: [(EditorLineEnding, Int)] = [(.lf, lf), (.crlf, crlf), (.cr, cr)]
        let used = counts.filter { $0.1 > 0 }
        guard let first = used.first else { return .lf }
        guard used.count > 1 else { return first.0 }
        return .mixed(dominant: used.reduce(first) { $1.1 > $0.1 ? $1 : $0 }.0)
    }

    var isMixed: Bool {
        if case .mixed = self { true } else { false }
    }

    /// What a save writes: a mixed file is normalized to its dominant ending.
    var written: EditorLineEnding {
        if case .mixed(let dominant) = self { dominant.written } else { self }
    }

    var bytes: [UInt8] {
        switch written {
        case .crlf: [0x0D, 0x0A]
        case .cr: [0x0D]
        default: [0x0A]
        }
    }

    var label: String {
        switch self {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: "Mixed"
        }
    }
}
