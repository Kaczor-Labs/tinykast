import Darwin
import Foundation
import os

nonisolated enum PublicWebAddress {
    typealias Lookup = @Sendable (String, UInt16) throws -> [String]

    static let localNames = ["localhost"]
    /// Also the source of WebKit's local-name content rules, so the two lists cannot drift.
    static let localSuffixes = [".localhost", ".local"]

    enum Refusal: LocalizedError {
        case invalidURL, privateAddress, resolutionFailed

        var errorDescription: String? {
            switch self {
            case .invalidURL:
                String(
                    localized: "Enter a public HTTP or HTTPS webpage URL without credentials, using port 80 or 443.",
                    table: "Tinykast")
            case .privateAddress:
                String(localized: "Private and loopback addresses cannot be saved as webpages.", table: "Tinykast")
            case .resolutionFailed:
                String(localized: "The webpage host could not be resolved to a public address.", table: "Tinykast")
            }
        }
    }

    /// `anyPort` is for a torrent's tracker, which listens where it likes; a webpage keeps 80 and 443.
    static func validate(_ url: URL, anyPort: Bool = false) throws {
        guard DownloadsWebRules.isWebScheme(url.scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              anyPort ? url.port != 0 : url.port == nil || url.port == 80 || url.port == 443
        else { throw Refusal.invalidURL }
        guard isPublicName(host) else { throw Refusal.privateAddress }
    }

    /// False for a local or bare name and for an address literal that is private or oddly written.
    static func isPublicName(_ host: String) -> Bool {
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !name.isEmpty, !localNames.contains(name), !localSuffixes.contains(where: name.hasSuffix),
              name.contains(".") || name.contains(":"), !name.contains("%") else { return false }
        guard isNumeric(name) else { return true }
        return isPublicIP(name) && !name.split(separator: ".").contains { $0.count > 1 && $0.hasPrefix("0") }
    }

    /// True for a tracker an engine may be handed: `http`, `https` or `udp` at a public name.
    static func allowsTracker(_ address: String) -> Bool {
        TorrentTracker.host(of: address).map(isPublicName) ?? false
    }

    static func isPublicIP(_ text: String) -> Bool {
        var ipv4 = in_addr()
        if inet_pton(AF_INET, text, &ipv4) == 1 {
            let value = UInt32(bigEndian: ipv4.s_addr)
            let excluded: [(UInt32, UInt32)] = [
                (0x00000000, 8), (0x0a000000, 8), (0x64400000, 10), (0x7f000000, 8),
                (0xa9fe0000, 16), (0xac100000, 12), (0xc0000000, 24), (0xc0000200, 24),
                (0xc0586300, 24), (0xc0a80000, 16), (0xc6120000, 15), (0xc6336400, 24),
                (0xcb007100, 24), (0xe0000000, 3)
            ]
            return !excluded.contains { network, bits in value >> (32 - bits) == network >> (32 - bits) }
        }
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET6, text, &ipv6) == 1 else { return false }
        let bytes = withUnsafeBytes(of: ipv6) { Array($0) }
        // Only global unicast; transition mechanisms can conceal a non-public IPv4 endpoint.
        guard bytes[0] & 0xe0 == 0x20, !(bytes[0] == 0x20 && bytes[1] == 0x02) else { return false }
        if bytes[0] == 0x3f && bytes[1] == 0xff && bytes[2] & 0xf0 == 0 { return false }
        if bytes[0] == 0x20 && bytes[1] == 0x01 {
            if bytes[2] < 2 || (bytes[2] == 0x0d && bytes[3] == 0xb8) { return false }
        }
        return true
    }

    static func resolve(
        _ host: String, port: UInt16, anyPort: Bool = false, lookup: @escaping Lookup = lookup
    ) async throws -> [String] {
        try Task.checkCancellation()
        let name = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let url = URL(string: "http://\(name.contains(":") ? "[\(name)]" : name):\(port)/") ?? URL(filePath: "/")
        try validate(url, anyPort: anyPort)
        let resolution = Resolution()
        let addresses = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard resolution.install(continuation) else { return }
                DispatchQueue.global(qos: .utility).async {
                    resolution.finish(Result { try lookup(name, port) })
                }
            }
        } onCancel: {
            resolution.finish(.failure(CancellationError()))
        }
        guard !addresses.isEmpty else { throw Refusal.resolutionFailed }
        guard addresses.allSatisfy(isPublicIP) else { throw Refusal.privateAddress }
        return addresses
    }

    static func lookup(_ name: String, _ port: UInt16) throws -> [String] {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        hints.ai_protocol = IPPROTO_TCP
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, String(port), &hints, &result) == 0, let first = result else { throw Refusal.resolutionFailed }
        defer { freeaddrinfo(first) }
        var addresses: [String] = []
        var current: UnsafeMutablePointer<addrinfo>? = first
        while let entry = current {
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen,
                              &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 else {
                throw Refusal.resolutionFailed
            }
            guard let address = String(bytes: buffer.prefix(while: { $0 != 0 }).map({ UInt8(bitPattern: $0) }),
                                       encoding: .utf8) else { throw Refusal.resolutionFailed }
            if !addresses.contains(address) { addresses.append(address) }
            current = entry.pointee.ai_next
        }
        return addresses
    }

    nonisolated private final class Resolution: Sendable {
        enum State {
            case idle
            case waiting(CheckedContinuation<[String], any Error>)
            case finished
        }

        let state = OSAllocatedUnfairLock(initialState: State.idle)

        func install(_ continuation: CheckedContinuation<[String], any Error>) -> Bool {
            let installed = state.withLock { state in
                guard case .idle = state else { return false }
                state = .waiting(continuation)
                return true
            }
            if !installed { continuation.resume(throwing: CancellationError()) }
            return installed
        }

        func finish(_ result: Result<[String], any Error>) {
            let continuation = state.withLock { state -> CheckedContinuation<[String], any Error>? in
                defer { state = .finished }
                if case .waiting(let continuation) = state { return continuation }
                return nil
            }
            continuation?.resume(with: result)
        }
    }

    private static func isNumeric(_ host: String) -> Bool {
        host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }
            || host.hasPrefix("0x") || host.split(separator: ".").contains(where: { $0.hasPrefix("0x") })
    }
}
