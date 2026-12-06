import Darwin
import Foundation

/// The pinned `bw`: what is spawned, after every file and folder on the way was checked.
struct BitwardenBinary: Sendable, Equatable {
    static let candidates = ["/opt/homebrew/bin/bw", "/usr/local/bin/bw"]

    /// The program spawned: `bw` itself, or the interpreter its `#!` line names.
    let executable: URL
    /// The interpreter's own arguments and the script, when `bw` is a script.
    let leadingArguments: [String]

    /// The first candidate that exists, resolved with `realpath`; its interpreter is pinned the same way.
    static func resolve(
        candidates: [String] = candidates, owner: uid_t, searchPath: [String] = BitwardenCommand.searchPath
    ) throws(BitwardenErrorCode) -> BitwardenBinary {
        guard let found = candidates.first(where: { access($0, F_OK) == 0 }) else { throw .binaryMissing }
        let script = try trusted(found, owner: owner)
        guard var words = shebang(script) else {
            return BitwardenBinary(executable: URL(filePath: script), leadingArguments: [])
        }
        var interpreter = words.removeFirst()
        if interpreter == "/usr/bin/env" {
            words.removeAll { $0.hasPrefix("-") }
            guard !words.isEmpty else { throw .binaryUnsafe }
            let name = words.removeFirst()
            guard !name.contains("/"),
                  let match = searchPath.map({ $0 + "/" + name }).first(where: { access($0, X_OK) == 0 })
            else { throw .binaryUnsafe }
            interpreter = match
        }
        guard interpreter.hasPrefix("/") else { throw .binaryUnsafe }
        let pinned = try trusted(interpreter, owner: owner)
        return BitwardenBinary(executable: URL(filePath: pinned), leadingArguments: words + [script])
    }

    /// The real path of an executable only the user or root can change, nor any folder above it.
    static func trusted(_ path: String, owner: uid_t) throws(BitwardenErrorCode) -> String {
        guard let resolved = realpath(path, nil) else { throw .binaryMissing }
        let real = String(cString: resolved)
        free(resolved)
        var info = stat()
        guard lstat(real, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o111 != 0,
              safe(info, owner: owner)
        else { throw .binaryUnsafe }
        var folder = (real as NSString).deletingLastPathComponent
        while true {
            guard lstat(folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, safe(info, owner: owner) else {
                throw .binaryUnsafe
            }
            guard folder != "/" else { break }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return real
    }

    private static func safe(_ info: stat, owner: uid_t) -> Bool {
        (info.st_uid == owner || info.st_uid == 0) && info.st_mode & 0o022 == 0
    }

    /// The words of a `#!` line; nil for a binary.
    private static func shebang(_ path: String) -> [String]? {
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var buffer = [UInt8](repeating: 0, count: 512)
        let count = buffer.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard count > 2, buffer[0] == 0x23, buffer[1] == 0x21 else { return nil }
        let line = buffer[2..<count].prefix { $0 != 0x0A }
        let words = String(decoding: line, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init)
        return words.isEmpty ? nil : words
    }
}
