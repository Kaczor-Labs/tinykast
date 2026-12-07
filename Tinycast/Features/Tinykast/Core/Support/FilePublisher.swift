import Darwin
import Foundation

/// Puts a finished file in a folder under a free name, never replacing one, and marks downloads.
nonisolated enum FilePublisher {
    static let quarantineName = "com.apple.quarantine"

    /// The folder the user chose, when it is an absolute path, else `fallback`.
    static func destination(chosen: String?, fallback: URL) -> URL {
        guard let chosen, chosen.hasPrefix("/") else { return fallback }
        return URL(filePath: chosen, directoryHint: .isDirectory)
    }

    /// Moves `staged` to the first free of `stem + suffix`, `stem (2) + suffix`, …; never replaces a file.
    static func publish(
        _ staged: URL, in folder: URL, stem: String, suffix: String,
        exclusiveRename: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }
    ) throws -> URL {
        for number in 1...10_000 {
            try Task.checkCancellation()
            let target = folder.appending(path: stem + (number == 1 ? "" : " (\(number))") + suffix)
            if exclusiveRename(staged.path, target.path) == 0 { return target }
            let code = errno
            if code == EEXIST { continue }
            // Volumes without exclusive rename (exFAT, SMB) still refuse to move onto an existing file.
            guard code == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
            do {
                try FileManager.default.moveItem(at: staged, to: target)
                return target
            } catch CocoaError.fileWriteFileExists { continue }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    /// Writes beside the destination first, so only a complete file ever takes the name.
    static func publish(_ data: Data, in folder: URL, stem: String, suffix: String) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staged = folder.appending(path: ".\(UUID().uuidString).partial")
        defer { try? FileManager.default.removeItem(at: staged) }
        try data.write(to: staged, options: .withoutOverwriting)
        return try publish(staged, in: folder, stem: stem, suffix: suffix)
    }

    /// The mark a browser leaves, so Gatekeeper treats the file like any download.
    static func quarantineMark() -> [UInt8] {
        Array(String(format: "0083;%08x;Tinykast;", Int(time(nil))).utf8)
    }

    /// The mark already on an open file; nil when it has none.
    static func quarantineMark(on descriptor: Int32) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = fgetxattr(descriptor, quarantineName, &buffer, buffer.count, 0, 0)
        return count > 0 ? Array(buffer[..<count]) : nil
    }

    /// Marks each file by path, without following a link; a volume that keeps no mark is left as it is.
    static func quarantine(_ files: [URL]) {
        let mark = quarantineMark()
        for file in files { _ = setxattr(file.path, quarantineName, mark, mark.count, 0, XATTR_NOFOLLOW) }
    }
}
