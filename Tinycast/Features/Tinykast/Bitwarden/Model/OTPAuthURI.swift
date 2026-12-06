import Foundation

/// A seed's bytes in one place, so a wipe zeroes the only copy rather than a copy-on-write twin.
final class OTPSecret: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var bytes: [UInt8]

    init(_ bytes: consuming [UInt8]) { self.bytes = bytes }

    var isWiped: Bool { withBytes { $0.isEmpty } }

    func withBytes<R>(_ body: ([UInt8]) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(bytes)
    }

    func wipe() {
        lock.lock()
        defer { lock.unlock() }
        Self.zero(&bytes)
    }

    /// `memset_s`, so an optimiser cannot drop the zeroing as a dead store.
    static func zero(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = memset_s(base, buffer.count, 0, buffer.count)
        }
        bytes.removeAll()
    }

    static func == (lhs: OTPSecret, rhs: OTPSecret) -> Bool {
        lhs === rhs || lhs.withBytes { left in rhs.withBytes { left == $0 } }
    }

    deinit { Self.zero(&bytes) }
}

/// A TOTP seed as Bitwarden stores it: `otpauth://totp/…`, `steam://…` or a bare base32 secret.
struct OTPAuthURI: Sendable, Equatable {
    enum Algorithm: String, Sendable, Equatable {
        case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512"
    }

    static let digitRange = 6...10
    static let periodRange = 1...3600
    static let steamDigits = 5

    let secret: OTPSecret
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
        let encoder = query["encoder"]?.lowercased()
        guard encoder == nil || encoder == "steam" else { return nil }
        let steam = encoder == "steam"
        let algorithm = query["algorithm"].map { Algorithm(rawValue: $0.uppercased()) } ?? .sha1
        let digits = query["digits"].map { Int($0) } ?? (steam ? steamDigits : 6)
        let period = query["period"].map { Int($0) } ?? 30
        guard let algorithm, let digits, let period, periodRange.contains(period),
              steam ? digits == steamDigits || digitRange.contains(digits) : digitRange.contains(digits),
              let rawSecret = query["secret"], let secret = base32(rawSecret)
        else { return nil }
        return OTPAuthURI(
            secret: secret, algorithm: algorithm, digits: steam ? steamDigits : digits, period: period, steam: steam)
    }

    /// RFC 4648 base32, case-insensitive; spaces are ignored and `=` may only pad the end.
    static func base32(_ text: String) -> OTPSecret? {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count * 5 / 8 + 1)
        var buffer: UInt32 = 0
        var bits = 0
        var padded = false
        for scalar in text.unicodeScalars where scalar != " " {
            if scalar == "=" {
                padded = true
                continue
            }
            let value: UInt32
            switch scalar.value {
            case 65...90 where !padded: value = scalar.value - 65
            case 97...122 where !padded: value = scalar.value - 97
            case 50...55 where !padded: value = scalar.value - 24
            default:
                OTPSecret.zero(&bytes)
                buffer = 0
                return nil
            }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
            }
        }
        buffer = 0
        return bytes.isEmpty ? nil : OTPSecret(bytes)
    }
}
