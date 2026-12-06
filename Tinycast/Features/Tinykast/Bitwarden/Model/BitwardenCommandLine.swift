import Foundation

/// One `bw` call: its argv and its environment, built from scratch so nothing inherited leaks in.
enum BitwardenCommand: Sendable, Equatable {
    case version
    case status
    case unlock
    case lock
    case sync
    case listItems
    case getItem(id: String)
    case getTotp(id: String)

    /// The fixed `PATH` every child gets, also the one an `env` shebang is resolved against.
    static let searchPath = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    static let environmentKeys: Set = [
        "PATH", "HOME", "LANG", "BITWARDENCLI_APPDATA_DIR", "BW_NOINTERACTION", "BW_SESSION"
    ]

    /// The password arrives on standard input; `--passwordenv` would put it in the child's environment.
    var arguments: [String] {
        switch self {
        case .version: ["--version"]
        case .status: ["status"]
        case .unlock: ["unlock", "--raw", "--nointeraction", "--passwordfile", "/dev/fd/0"]
        case .lock: ["lock"]
        case .sync: ["sync"]
        case .listItems: ["list", "items"]
        case .getItem(let id): ["get", "item", id]
        case .getTotp(let id): ["get", "totp", id]
        }
    }

    /// `lock` needs no session: it clears the protected key without reading `BW_SESSION`.
    var needsSession: Bool {
        switch self {
        case .sync, .listItems, .getItem, .getTotp: true
        case .version, .status, .unlock, .lock: false
        }
    }

    /// Nil for anything but a UUID, so a query or a name can never reach argv.
    static func getItem(_ raw: String) -> BitwardenCommand? {
        guard let uuid = UUID(uuidString: raw) else { return nil }
        return .getItem(id: uuid.uuidString.lowercased())
    }

    static func getTotp(_ raw: String) -> BitwardenCommand? {
        guard let uuid = UUID(uuidString: raw) else { return nil }
        return .getTotp(id: uuid.uuidString.lowercased())
    }

    /// The Terminal line that logs `bw` in against the add-on's own folder, quoted for a POSIX shell.
    static func loginLine(appData: String) -> String {
        "BITWARDENCLI_APPDATA_DIR='" + appData.replacingOccurrences(of: "'", with: "'\\''") + "' bw login"
    }

    func environment(appData: String, home: String, session: String?) -> [String: String] {
        var environment = [
            "PATH": Self.searchPath.joined(separator: ":"),
            "HOME": home,
            "LANG": "en_US.UTF-8",
            "BITWARDENCLI_APPDATA_DIR": appData,
            "BW_NOINTERACTION": "true"
        ]
        if needsSession, let session { environment["BW_SESSION"] = session }
        return environment
    }
}

/// The master password as the bytes `bw` reads from its standard input.
enum BitwardenPassword {
    enum Rejected: Error, Equatable {
        case empty, lineBreak, tooLong
    }

    static let maximumBytes = 1024

    /// `bw` reads one line: an empty one hangs it and a line break would cut the password short.
    static func line(_ password: String) throws(Rejected) -> [UInt8] {
        var bytes: [UInt8] = []
        // Room for the line break up front, so appending it leaves no unwiped smaller buffer behind.
        bytes.reserveCapacity(password.utf8.count + 1)
        bytes.append(contentsOf: password.utf8)
        guard !bytes.isEmpty else { throw .empty }
        guard !bytes.contains(where: { $0 == 0x0A || $0 == 0x0D || $0 == 0x00 }) else {
            wipe(&bytes)
            throw .lineBreak
        }
        guard bytes.count <= maximumBytes else {
            wipe(&bytes)
            throw .tooLong
        }
        bytes.append(0x0A)
        return bytes
    }

    /// `memset_s`, so an optimiser cannot drop the zeroing as a dead store.
    static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            _ = memset_s(base, buffer.count, 0, buffer.count)
        }
        bytes.removeAll()
    }
}

/// `bw`'s standard error made fit for a log: capped, the session key and long base64 runs removed.
enum BitwardenRedactor {
    static let limit = 4096
    static let mask = "[redacted]"

    static func redact(_ text: String, secrets: [String] = []) -> String {
        var result = text
        for secret in secrets where !secret.isEmpty {
            for form in forms(of: secret) where !form.isEmpty {
                result = result.replacingOccurrences(of: form, with: mask)
            }
        }
        result = result.replacing(/[A-Za-z0-9+\/_=-]{40,}/, with: mask)
        guard result.utf8.count > limit else { return result }
        return String(decoding: result.utf8.prefix(limit), as: UTF8.self)
    }

    private static func forms(of secret: String) -> [String] {
        let base64 = Data(secret.utf8).base64EncodedString()
        let url = base64.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let escaped = secret.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? secret
        return [secret, escaped, base64, url, url.trimmingCharacters(in: ["="])]
    }
}
