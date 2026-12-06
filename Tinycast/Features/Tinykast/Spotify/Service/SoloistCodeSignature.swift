import Foundation
import Security

/// Checks that a Soloist binary is the one Spotify signed, before the app hands it a key or runs it.
enum SoloistCodeSignature {
    enum Failure: Error, Equatable {
        case unreadable(OSStatus)
        case badRequirement(OSStatus)
        case rejected(OSStatus)
    }

    /// A Developer ID signature of Spotify's team, chained to Apple.
    static let requirement =
        "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        + " and certificate leaf[subject.OU] = \"2FNC3A47ZF\""

    /// Reads and hashes the whole binary, so it runs off the caller's actor.
    @concurrent
    static func verify(_ binary: URL, requirement: String = requirement) async throws {
        var code: SecStaticCode?
        let created = SecStaticCodeCreateWithPath(binary as CFURL, [], &code)
        guard created == errSecSuccess, let code else { throw Failure.unreadable(created) }
        var parsed: SecRequirement?
        let compiled = SecRequirementCreateWithString(requirement as CFString, [], &parsed)
        guard compiled == errSecSuccess, let parsed else { throw Failure.badRequirement(compiled) }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        let checked = SecStaticCodeCheckValidity(code, flags, parsed)
        guard checked == errSecSuccess else { throw Failure.rejected(checked) }
    }
}
