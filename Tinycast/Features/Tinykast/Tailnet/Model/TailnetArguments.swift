import Foundation

/// The argument list of every child; nothing here ever reaches a shell.
enum TailnetArguments {
    static let status = ["status", "--json"]

    /// One file from standard input, named by `--name=value` so a name can never be read as a flag.
    static func send(name: String, address: String) -> [String]? {
        guard let target = target(address) else { return nil }
        return ["file", "cp", "--name=" + TailnetFileName.sanitize(name), "-", target]
    }

    /// Takes the `./` back off every member name; `S` leaves the text of a link as it is.
    private static let memberName = "|^\\./||S"

    /// One stored zip of the folder at `path`, on standard output; nil when `path` names no folder.
    static func archive(path: String) -> [String]? {
        let name = (path as NSString).lastPathComponent
        let parent = (path as NSString).deletingLastPathComponent
        guard path.hasPrefix("/"), !parent.isEmpty, !name.isEmpty, !["/", ".", ".."].contains(name) else { return nil }
        // `--` ends the options; `./` keeps a name such as `-Cx` or `@x` from being read as a directive.
        return ["--format", "zip", "--options", "zip:compression=store", "--no-mac-metadata", "-s", memberName,
                "-cf", "-", "-C", parent, "--", "./" + name]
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
