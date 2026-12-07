import Foundation

/// What the picker asked for one item; the item's UUID is the only handle `bw` is given.
struct BitwardenRequest: Sendable, Equatable {
    enum Action: Sendable, Equatable {
        case copy(BitwardenField)
        case showCode
    }

    let itemID: String
    let action: Action

    var field: BitwardenField {
        switch action {
        case .copy(let field): field
        case .showCode: .totp
        }
    }
}

/// A code as the picker shows it: never the seed it came from.
struct BitwardenCodeReading: Sendable, Equatable {
    let code: String
    let remaining: Int
}

/// Where the shown code comes from: the seed in RAM, or one code `bw get totp` made.
enum BitwardenCodeSource {
    case seed(OTPAuthURI)
    case fetched(code: String, until: Date)

    func reading(at date: Date) -> BitwardenCodeReading? {
        switch self {
        case .seed(let uri):
            return BitwardenCodeReading(
                code: TOTPGenerator.code(uri, at: date), remaining: TOTPGenerator.remaining(period: uri.period, at: date))
        case .fetched(let code, let until):
            let left = until.timeIntervalSince(date)
            return left > 0 ? BitwardenCodeReading(code: code, remaining: Int(left.rounded(.up))) : nil
        }
    }

    func wipe() {
        if case .seed(let uri) = self { uri.secret.wipe() }
    }
}
