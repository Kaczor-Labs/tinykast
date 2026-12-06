import Darwin
import Foundation

/// Checks one staged file through a single descriptor, then names it by an exclusive rename.
struct TailnetPublisher: Sendable {
    enum Outcome: Equatable, Sendable {
        /// `marked` is false when the folder's volume kept no quarantine mark.
        case published(URL, marked: Bool)
        /// A link, a folder, or a file that is not plainly the user's own: removed, never published.
        case refused
    }

    /// The name held another file than the one that was checked; it was moved back out.
    struct Swapped: Error {}

    static let quarantineName = "com.apple.quarantine"
    private static let unsafeBits = S_IXUSR | S_IXGRP | S_IXOTH | S_ISUID | S_ISGID | S_ISVTX
    private static let chunk = 1 << 16

    var exclusiveRename: @Sendable (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) }
    /// Writes the mark on a descriptor; false where the volume keeps no extended attributes.
    var setMark: @Sendable (Int32, [UInt8]) -> Bool = { descriptor, value in
        fsetxattr(descriptor, TailnetPublisher.quarantineName, value, value.count, 0, 0) == 0
    }
    var sync: @Sendable (Int32) -> Int32 = { fsync($0) }
    var owner = getuid()

    func publish(_ staged: URL, into folder: URL) throws -> Outcome {
        // Non-blocking for the open alone: a pipe in staging would otherwise wait for a writer forever.
        let descriptor = open(staged.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else {
            guard errno == ELOOP else { throw Self.failure() }
            unlink(staged.path)
            return .refused
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw Self.failure() }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_uid == owner, info.st_nlink == 1 else {
            try FileManager.default.removeItem(at: staged)
            return .refused
        }
        guard fchmod(descriptor, info.st_mode & 0o7777 & ~Self.unsafeBits) == 0 else { throw Self.failure() }
        let name = TailnetFileName.sanitize(staged.lastPathComponent)
        guard !name.contains("/") else { throw POSIXError(.EINVAL) }
        var destination = stat()
        guard stat(folder.path, &destination) == 0 else { throw Self.failure() }
        // Asked up front: a volume without exclusive rename may not answer the rename with `EXDEV`.
        guard destination.st_dev == info.st_dev else { return try copy(descriptor, of: staged, to: name, in: folder) }
        let marked = Self.mark(on: descriptor) != nil || setMark(descriptor, Self.ownMark())
        do {
            let target = try rename(staged, to: name, in: folder)
            try confirm(target, holds: info, movingBackTo: staged)
            return .published(target, marked: marked)
        } catch let error as POSIXError where error.code == .EXDEV {
            return try copy(descriptor, of: staged, to: name, in: folder)
        }
    }

    private func rename(_ file: URL, to name: String, in folder: URL) throws -> URL {
        let dot = name.lastIndex(of: ".").flatMap { $0 == name.startIndex ? nil : $0 } ?? name.endIndex
        return try JobOutput.publish(
            file, in: folder, stem: String(name[..<dot]), suffix: String(name[dot...]), exclusiveRename: exclusiveRename)
    }

    /// A name that vanished again was moved on by the user; one that holds another file was swapped.
    private func confirm(_ target: URL, holds info: stat, movingBackTo origin: URL) throws {
        var found = stat()
        guard lstat(target.path, &found) == 0 else { return }
        guard found.st_dev == info.st_dev, found.st_ino == info.st_ino else {
            _ = exclusiveRename(target.path, origin.path)
            throw Swapped()
        }
    }

    /// The other-volume path: an exclusive temporary copy, synced, then the same exclusive rename.
    private func copy(_ source: Int32, of staged: URL, to name: String, in folder: URL) throws -> Outcome {
        let partial = folder.appending(path: ".\(UUID().uuidString).partial")
        let copy = open(partial.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o644)
        guard copy >= 0 else { throw Self.failure() }
        var isPublished = false
        defer {
            close(copy)
            if !isPublished { unlink(partial.path) }
        }
        try Self.transfer(from: source, to: copy)
        let marked = setMark(copy, Self.mark(on: source) ?? Self.ownMark())
        // Synced after the mark, so the file never takes its name before the mark is on disk.
        guard sync(copy) == 0 else { throw Self.failure() }
        var info = stat()
        guard fstat(copy, &info) == 0 else { throw Self.failure() }
        let target = try rename(partial, to: name, in: folder)
        isPublished = true
        try confirm(target, holds: info, movingBackTo: partial)
        unlink(staged.path)
        return .published(target, marked: marked)
    }

    private static func transfer(from source: Int32, to copy: Int32) throws {
        var buffer = [UInt8](repeating: 0, count: chunk)
        var offset: off_t = 0
        while true {
            let count = pread(source, &buffer, buffer.count, offset)
            if count == 0 { return }
            guard count > 0 else {
                if errno == EINTR { continue }
                throw failure()
            }
            var written = 0
            while written < count {
                let step = buffer.withUnsafeBytes { write(copy, $0.baseAddress?.advanced(by: written), count - written) }
                if step < 0, errno == EINTR { continue }
                guard step > 0 else { throw failure() }
                written += step
            }
            offset += off_t(count)
        }
    }

    private static func mark(on descriptor: Int32) -> [UInt8]? {
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = fgetxattr(descriptor, quarantineName, &buffer, buffer.count, 0, 0)
        return count > 0 ? Array(buffer[..<count]) : nil
    }

    /// The mark a browser leaves, so Gatekeeper treats the file like any download.
    private static func ownMark() -> [UInt8] {
        Array(String(format: "0083;%08x;Tinykast;", Int(time(nil))).utf8)
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
