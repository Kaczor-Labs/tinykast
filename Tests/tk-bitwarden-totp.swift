import Foundation
import Testing

@testable import Tinycast

/// RFC 6238 Appendix B, a published Steam Guard vector, and what the seed parser refuses.
@Suite(.timeLimit(.minutes(1)))
struct BitwardenTOTPTests {
    private static let seeds: [OTPAuthURI.Algorithm: [UInt8]] = [
        .sha1: Array("12345678901234567890".utf8),
        .sha256: Array("12345678901234567890123456789012".utf8),
        .sha512: Array("1234567890123456789012345678901234567890123456789012345678901234".utf8)
    ]

    private static func seed(_ algorithm: OTPAuthURI.Algorithm, digits: Int = 8, period: Int = 30) -> OTPAuthURI {
        OTPAuthURI(
            secret: OTPSecret(seeds[algorithm]!), algorithm: algorithm, digits: digits, period: period, steam: false)
    }

    @Test(arguments: [
        (59.0, "94287082", "46119246", "90693936"),
        (1_111_111_109, "07081804", "68084774", "25091201"),
        (1_111_111_111, "14050471", "67062674", "99943326"),
        (1_234_567_890, "89005924", "91819424", "93441116"),
        (2_000_000_000, "69279037", "90698825", "38618901"),
        (20_000_000_000, "65353130", "77737706", "47863826")
    ])
    func rfc6238AppendixB(_ vector: (TimeInterval, String, String, String)) {
        let date = Date(timeIntervalSince1970: vector.0)
        #expect(TOTPGenerator.code(Self.seed(.sha1), at: date) == vector.1)
        #expect(TOTPGenerator.code(Self.seed(.sha256), at: date) == vector.2)
        #expect(TOTPGenerator.code(Self.seed(.sha512), at: date) == vector.3)
    }

    @Test func tenDigitsAndACustomPeriodUseTheSameTruncation() {
        #expect(TOTPGenerator.code(Self.seed(.sha1, digits: 10), at: Date(timeIntervalSince1970: 59)) == "1094287082")
        let minute = Self.seed(.sha1, period: 60)
        #expect(TOTPGenerator.code(minute, at: Date(timeIntervalSince1970: 119)) == TOTPGenerator.code(
            Self.seed(.sha1), at: Date(timeIntervalSince1970: 59)))
        #expect(TOTPGenerator.remaining(period: 30, at: Date(timeIntervalSince1970: 59)) == 1)
        #expect(TOTPGenerator.remaining(period: 30, at: Date(timeIntervalSince1970: 60)) == 30)
        #expect(TOTPGenerator.remaining(period: 60, at: Date(timeIntervalSince1970: 61.9)) == 59)
    }

    @Test func steamGuardMatchesThePublishedVector() throws {
        let uri = try #require(OTPAuthURI.parse("steam://ON2XAZLSMR2XAZLSONSWG4TFOQ"))
        #expect(uri.steam && uri.digits == 5 && uri.secret == OTPSecret(Array("superdupersecret".utf8)))
        #expect(TOTPGenerator.code(uri, at: Date(timeIntervalSince1970: 3_000_030)) == "YRGQJ")
        #expect(TOTPGenerator.code(uri, at: Date(timeIntervalSince1970: 3_000_029)) == "94R9D")
    }

    @Test func otpauthCarriesAlgorithmDigitsAndPeriod() throws {
        let uri = try #require(OTPAuthURI.parse(
            "otpauth://totp/Example:fixture?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQGEZA&algorithm=sha256&digits=8&period=30&issuer=Example"))
        #expect(uri == Self.seed(.sha256))
        #expect(TOTPGenerator.code(uri, at: Date(timeIntervalSince1970: 59)) == "46119246")

        let defaults = try #require(OTPAuthURI.parse("otpauth://totp/x?secret=gezd%20gnbv%20gy3t%20qojq%20gezd%20gnbv%20gy3t%20qojq"))
        #expect(defaults == Self.seed(.sha1, digits: 6))
        #expect(OTPAuthURI.parse("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ") == Self.seed(.sha1, digits: 6))
        #expect(OTPAuthURI.parse("otpauth://totp/x?secret=ON2XAZLSMR2XAZLSONSWG4TFOQ&encoder=steam")?.steam == true)
    }

    @Test(arguments: [
        "otpauth://hotp/x?secret=GEZDGNBV&counter=1",
        "otpauth://totp/x?secret=GEZDGNBV&algorithm=MD5",
        "otpauth://totp/x?secret=",
        "otpauth://totp/x",
        "otpauth://totp/x?secret=GEZDGNBV&digits=5",
        "otpauth://totp/x?secret=GEZDGNBV&digits=11",
        "otpauth://totp/x?secret=GEZDGNBV&digits=six",
        "otpauth://totp/x?secret=GEZDGNBV&period=0",
        "otpauth://totp/x?secret=GEZDGNBV&period=3601",
        "otpauth://totp/x?secret=GEZD1NBV",
        "otpauth://totp/x?secret=GEZDGNBV&secret=GEZDGNBV",
        "otpauth://totp/x?secret=GEZDGNBV&encoder=other",
        "otpauth://totp/x?secret=GEZD%3DGNBV",
        "GEZD=GNBV",
        "steam://",
        "https://example.com/?secret=GEZDGNBV",
        "",
        "not base32!"
    ])
    func theParserRefusesWhatItCannotReadInFull(_ raw: String) {
        #expect(OTPAuthURI.parse(raw) == nil)
    }

    @Test func aSteamOtpauthMayCarryFiveDigits() throws {
        let uri = try #require(OTPAuthURI.parse(
            "otpauth://totp/Steam:fixture?secret=ON2XAZLSMR2XAZLSONSWG4TFOQ&digits=5&encoder=steam"))
        #expect(uri.steam && uri.digits == 5)
        #expect(TOTPGenerator.code(uri, at: Date(timeIntervalSince1970: 3_000_030)) == "YRGQJ")
        #expect(OTPAuthURI.parse("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ====") != nil)
    }

    @Test func aWipedSeedHoldsNoBytesAndAnotherSeedStaysIntact() {
        let seed = OTPSecret(Array("12345678901234567890".utf8))
        let other = OTPSecret(Array("12345678901234567890".utf8))
        #expect(seed == other && !seed.isWiped)
        seed.wipe()
        #expect(seed.isWiped && seed.withBytes { $0.isEmpty } && !other.isWiped && seed != other)
    }
}
