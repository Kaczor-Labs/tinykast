import Darwin
import Foundation

/// The private folders of a batch: fresh staging for each, and a place for what nothing explains.
struct TailnetStaging: Sendable {
    struct Result: Sendable, Equatable {
        var files: [URL] = []
        var refused = 0
        var unmarked = false
        /// Publishing stopped here; what is left stays staged for the next try.
        var failure: TailnetReceiveStatus.Reason?

        var isEmpty: Bool { files.isEmpty && refused == 0 }

        mutating func merge(_ other: Result) {
            files += other.files
            refused += other.refused
            unmarked = unmarked || other.unmarked
            failure = failure ?? other.failure
        }
    }

    let root: URL
    let publisher: TailnetPublisher
    let write: @Sendable (Data, URL) throws -> Void

    var incoming: URL { root.appending(path: "incoming", directoryHint: .isDirectory) }
    var unconfirmed: URL { root.appending(path: "unconfirmed", directoryHint: .isDirectory) }

    /// Batch folders a mover left behind.
    @concurrent
    func leftovers() async -> [URL] {
        Self.names(in: incoming).filter { UUID(uuidString: $0) != nil }
            .map { incoming.appending(path: $0, directoryHint: .isDirectory) }
    }

    /// A new, empty batch folder only the user can enter, with the list of what should arrive in it.
    @concurrent
    func open(_ files: [TailnetInboxFile]?) async throws -> URL {
        for folder in [root, incoming] { try Self.makePrivate(folder) }
        let batch = incoming.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        guard mkdir(batch.path, 0o700) == 0 else { throw Self.failure() }
        guard let files else { return batch }
        do {
            try write(JSONEncoder().encode(files), batch.appending(path: TailnetInbox.manifestName))
        } catch {
            Self.discard(batch)
            throw error
        }
        return batch
    }

    @concurrent
    func bytes(in batch: URL) async -> Int64 {
        Self.entries(batch).reduce(0) { sum, name in
            var info = stat()
            return lstat(batch.appending(path: name).path, &info) == 0 ? sum + Int64(info.st_size) : sum
        }
    }

    /// After a mover that exited with status 0: everything in the batch is complete.
    @concurrent
    func publish(_ batch: URL, into folder: URL) async -> Result {
        var result = Result()
        for name in Self.entries(batch) where result.failure == nil {
            publish(batch.appending(path: name), into: folder, &result)
        }
        if result.failure == nil { Self.discard(batch) }
        return result
    }

    /// After a mover that did not finish; with no `inbox` list, only a `wrote` line confirms a file.
    @concurrent
    func resolve(_ batch: URL, inbox: [TailnetInboxFile]?, wrote: [String], into folder: URL) async -> Result {
        let manifest = (try? Data(contentsOf: batch.appending(path: TailnetInbox.manifestName)))
            .flatMap { try? JSONDecoder().decode([TailnetInboxFile].self, from: $0) } ?? []
        var result = Result()
        for name in Self.entries(batch) where result.failure == nil {
            let file = batch.appending(path: name)
            var info = stat()
            guard lstat(file.path, &info) == 0 else { continue }
            let size = Int64(info.st_size)
            let verdict: TailnetInbox.Recovery
            if let inbox {
                verdict = TailnetInbox.recovery(name: name, size: size, manifest: manifest, inbox: inbox)
            } else {
                let confirmed = wrote.contains { TailnetInbox.confirms($0, path: file.path, size: size) }
                verdict = confirmed ? .publish : .setAside
            }
            switch verdict {
            case .publish: publish(file, into: folder, &result)
            case .delete: unlink(file.path)
            case .setAside: setAside(file, from: batch)
            }
        }
        if result.failure == nil { Self.discard(batch) }
        return result
    }

    @concurrent
    func unconfirmedCount() async -> Int {
        Self.names(in: unconfirmed).reduce(0) { $0 + Self.names(in: unconfirmed.appending(path: $1)).count }
    }

    /// False for a folder that is gone, as on an unplugged disk: it is never created in its place.
    @concurrent
    static func isUsable(_ folder: URL) async -> Bool {
        var isDirectory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory)
            && isDirectory.boolValue && access(folder.path, W_OK | X_OK) == 0
    }

    /// True for a full disk, whether the call that met it reports `errno` or a Cocoa error.
    static func isOutOfSpace(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSPOSIXErrorDomain { return error.code == Int(ENOSPC) }
        if error.domain == NSCocoaErrorDomain, error.code == CocoaError.fileWriteOutOfSpace.rawValue { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? any Error).map(isOutOfSpace) ?? false
    }

    /// Removes a batch folder that holds nothing but its manifest; one with files in it stays.
    static func discard(_ batch: URL) {
        guard entries(batch).isEmpty else { return }
        unlink(batch.appending(path: TailnetInbox.manifestName).path)
        rmdir(batch.path)
    }

    private func publish(_ file: URL, into folder: URL, _ result: inout Result) {
        do {
            switch try publisher.publish(file, into: folder) {
            case .published(let url, let marked):
                result.files.append(url)
                if !marked { result.unmarked = true }
            case .refused:
                result.refused += 1
            }
        } catch {
            result.failure = Self.isOutOfSpace(error) ? .noSpace : .folder
        }
    }

    /// Never deleted afterwards; a name already there keeps the file in staging instead.
    private func setAside(_ file: URL, from batch: URL) {
        let folder = unconfirmed.appending(path: batch.lastPathComponent, directoryHint: .isDirectory)
        guard (try? Self.makePrivate(unconfirmed)) != nil, (try? Self.makePrivate(folder)) != nil else { return }
        _ = renamex_np(file.path, folder.appending(path: file.lastPathComponent).path, UInt32(RENAME_EXCL))
    }

    private static func entries(_ batch: URL) -> [String] {
        names(in: batch).filter { $0 != TailnetInbox.manifestName }
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
    }

    private static func makePrivate(_ folder: URL) throws {
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: attributes)
        try FileManager.default.setAttributes(attributes, ofItemAtPath: folder.path)
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
