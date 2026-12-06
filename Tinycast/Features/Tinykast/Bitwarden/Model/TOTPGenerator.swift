import CryptoKit
import Foundation

/// RFC 6238 codes and Steam Guard's five letters, from a seed and a wall-clock time.
enum TOTPGenerator {
    static let steamAlphabet = Array("23456789BCDFGHJKMNPQRTVWXY")

    static func code(_ uri: OTPAuthURI, at date: Date) -> String {
        code(secret: uri.secret, algorithm: uri.algorithm, digits: uri.digits, steam: uri.steam,
             counter: UInt64(max(0, date.timeIntervalSince1970)) / UInt64(uri.period))
    }

    /// Whole seconds until the code changes, `1...period`.
    static func remaining(period: Int, at date: Date) -> Int {
        let seconds = Int(max(0, date.timeIntervalSince1970).rounded(.down))
        return period - seconds % period
    }

    static func code(secret: [UInt8], algorithm: OTPAuthURI.Algorithm, digits: Int, steam: Bool, counter: UInt64) -> String {
        let key = SymmetricKey(data: secret)
        let message = withUnsafeBytes(of: counter.bigEndian) { Data($0) }
        let mac: [UInt8] = switch algorithm {
        case .sha1: Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
        case .sha256: Array(HMAC<SHA256>.authenticationCode(for: message, using: key))
        case .sha512: Array(HMAC<SHA512>.authenticationCode(for: message, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0F)
        var value = UInt64(mac[offset] & 0x7F) << 24 | UInt64(mac[offset + 1]) << 16
            | UInt64(mac[offset + 2]) << 8 | UInt64(mac[offset + 3])
        guard !steam else {
            var letters = ""
            for _ in 0..<OTPAuthURI.steamDigits {
                letters.append(steamAlphabet[Int(value % UInt64(steamAlphabet.count))])
                value /= UInt64(steamAlphabet.count)
            }
            return letters
        }
        var modulus: UInt64 = 1
        for _ in 0..<digits { modulus *= 10 }
        let number = String(value % modulus)
        return String(repeating: "0", count: max(0, digits - number.count)) + number
    }
}
