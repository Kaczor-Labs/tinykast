import Darwin
import Foundation

/// The pinned `bw`: what is spawned, after every file, link and folder on the way was checked.
struct BitwardenBinary: Sendable, Equatable {
    static let candidates = ["/opt/homebrew/bin/bw", "/usr/local/bin/bw"]
    /// Bounds a link loop, as the kernel's own `MAXSYMLINKS` does.
    private static let maximumLinks = 32

    /// The program spawned: `bw` itself, or the interpreter its `#!` line names.
    let executable: URL
    /// The interpreter's own arguments and the script, when `bw` is a script.
    let leadingArguments: [String]

    /// `wheel` and `admin`: Homebrew leaves its prefix folders `0775` for `admin`, whose members can sudo.
    static func trustedFolderGroups() -> Set<gid_t> {
        var groups: Set<gid_t> = [0]
        if let admin = getgrnam("admin") { groups.insert(admin.pointee.gr_gid) }
        return groups
    }

    /// The first candidate that exists, walked link by link; its interpreter is pinned the same way.
    static func resolve(
        candidates: [String] = candidates, owner: uid_t, folderGroups: Set<gid_t> = trustedFolderGroups(),
        searchPath: [String] = BitwardenCommand.searchPath
    ) throws(BitwardenErrorCode) -> BitwardenBinary {
        guard let found = candidates.first(where: { access($0, F_OK) == 0 }) else { throw .binaryMissing }
        let script = try trusted(found, owner: owner, folderGroups: folderGroups)
        guard var words = shebang(script) else {
            return BitwardenBinary(executable: URL(filePath: script), leadingArguments: [])
        }
        var interpreter = words.removeFirst()
        if interpreter == "/usr/bin/env" {
            if words.first == "-S" { words.removeFirst() }
            if words.first == "--" { words.removeFirst() }
            guard let name = words.first, !name.hasPrefix("-"), !name.contains("="), !name.contains("/") else {
                throw .binaryUnsafe
            }
            words.removeFirst()
            guard let match = searchPath.map({ $0 + "/" + name }).first(where: { access($0, X_OK) == 0 }) else {
                throw .binaryUnsafe
            }
            interpreter = match
        }
        guard interpreter.hasPrefix("/") else { throw .binaryUnsafe }
        let pinned = try trusted(interpreter, owner: owner, folderGroups: folderGroups)
        return BitwardenBinary(executable: URL(filePath: pinned), leadingArguments: words + [script])
    }

    /// The real path of an executable, walked from `/` so every folder and link on the way is checked.
    static func trusted(_ path: String, owner: uid_t, folderGroups: Set<gid_t>) throws(BitwardenErrorCode) -> String {
        guard path.hasPrefix("/") else { throw .binaryUnsafe }
        var info = stat()
        guard lstat("/", &info) == 0, folder(info, owner: owner, groups: folderGroups) else { throw .binaryUnsafe }
        var current = "/"
        var pending = components(path)
        var links = 0
        var isFile = false
        while !pending.isEmpty {
            let name = pending.removeFirst()
            guard !isFile else { throw .binaryUnsafe }
            if name == "." { continue }
            if name == ".." {
                current = (current as NSString).deletingLastPathComponent
                continue
            }
            let next = current == "/" ? "/" + name : current + "/" + name
            guard lstat(next, &info) == 0 else { throw .binaryMissing }
            switch info.st_mode & S_IFMT {
            case S_IFLNK:
                links += 1
                guard links <= maximumLinks, owned(info, by: owner), let target = linkTarget(next) else {
                    throw .binaryUnsafe
                }
                if target.hasPrefix("/") { current = "/" }
                pending = components(target) + pending
            case S_IFDIR:
                guard folder(info, owner: owner, groups: folderGroups) else { throw .binaryUnsafe }
                current = next
            case S_IFREG:
                guard owned(info, by: owner), info.st_mode & 0o022 == 0, info.st_mode & 0o111 != 0 else {
                    throw .binaryUnsafe
                }
                current = next
                isFile = true
            default:
                throw .binaryUnsafe
            }
        }
        guard isFile else { throw .binaryUnsafe }
        return current
    }

    private static func owned(_ info: stat, by owner: uid_t) -> Bool { info.st_uid == owner || info.st_uid == 0 }

    /// Never world-writable; group-writable only for a group in `groups`.
    private static func folder(_ info: stat, owner: uid_t, groups: Set<gid_t>) -> Bool {
        owned(info, by: owner) && info.st_mode & 0o002 == 0
            && (info.st_mode & 0o020 == 0 || groups.contains(info.st_gid))
    }

    private static func components(_ path: String) -> [String] {
        path.split(separator: "/").map(String.init)
    }

    private static func linkTarget(_ path: String) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        let count = Darwin.readlink(path, &buffer, Int(PATH_MAX))
        guard count > 0 else { return nil }
        return String(decoding: buffer[..<count].map { UInt8(bitPattern: $0) }, as: UTF8.self)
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
