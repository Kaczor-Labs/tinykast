import Foundation

/// A TOTP seed as Bitwarden stores it: `otpauth://totp/…`, `steam://…` or a bare base32 secret.
struct OTPAuthURI: Sendable, Equatable {
    enum Algorithm: String, Sendable, Equatable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    static let digitRange = 6...10
    static let periodRange = 1...3600
    static let steamDigits = 5

    let secret: [UInt8]
    let algorithm: Algorithm
    let digits: Int
    let period: Int
    let steam: Bool

    /// Nil for anything it cannot read in full, so the caller falls back to `bw get totp`.
    static func parse(_ raw: String) -> OTPAuthURI? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = text.lowercased()
        if lowered.hasPrefix("steam://") {
            guard let secret = base32(String(text.dropFirst("steam://".count))) else { return nil }
            return OTPAuthURI(secret: secret, algorithm: .sha1, digits: steamDigits, period: 30, steam: true)
        }
        guard lowered.hasPrefix("otpauth://") else {
            guard !lowered.contains(":"), let secret = base32(text) else { return nil }
            return OTPAuthURI(secret: secret, algorithm: .sha1, digits: 6, period: 30, steam: false)
        }
        guard let components = URLComponents(string: text), components.host?.lowercased() == "totp" else { return nil }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            let name = item.name.lowercased()
            guard query[name] == nil, let value = item.value else { return nil }
            query[name] = value
        }
        guard let rawSecret = query["secret"], let secret = base32(rawSecret) else { return nil }
        let algorithm = query["algorithm"].map { Algorithm(rawValue: $0.uppercased()) } ?? .sha1
        let digits = query["digits"].map { Int($0) } ?? 6
        let period = query["period"].map { Int($0) } ?? 30
        guard let algorithm, let digits, let period, digitRange.contains(digits), periodRange.contains(period)
        else { return nil }
        let steam = query["encoder"]?.lowercased() == "steam"
        return OTPAuthURI(
            secret: secret, algorithm: algorithm, digits: steam ? steamDigits : digits, period: period, steam: steam)
    }

    /// RFC 4648 base32, case-insensitive; spaces and `=` padding are ignored, anything else fails.
    static func base32(_ text: String) -> [UInt8]? {
        var bytes: [UInt8] = []
        var buffer: UInt32 = 0
        var bits = 0
        for scalar in text.unicodeScalars where scalar != " " && scalar != "=" {
            let value: UInt32
            switch scalar.value {
            case 65...90: value = scalar.value - 65
            case 97...122: value = scalar.value - 97
            case 50...55: value = scalar.value - 24
            default: return nil
            }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        return bytes.isEmpty ? nil : bytes
    }
}
