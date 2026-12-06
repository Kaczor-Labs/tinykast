import Foundation

/// The argument list of every `tailscale` child; nothing here ever reaches a shell.
enum TailnetArguments {
    static let status = ["status", "--json"]

    /// One file from standard input, named by `--name=value` so a name can never be read as a flag.
    static func send(name: String, address: String) -> [String]? {
        guard let target = target(address) else { return nil }
        return ["file", "cp", "--name=" + TailnetFileName.sanitize(name), "-", target]
    }

    /// `<ip>:`, with an IPv6 address in brackets; nil for anything that is not a bare address.
    static func target(_ address: String) -> String? {
        let allowed = address.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (scalar.properties.isASCIIHexDigit || scalar == ":" || scalar == ".")
        }
        guard !address.isEmpty, allowed else { return nil }
        return address.contains(":") ? "[\(address)]:" : address + ":"
    }
}
