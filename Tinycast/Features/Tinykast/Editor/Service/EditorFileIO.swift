import Foundation

enum EditorFileError: Error, Sendable, Equatable {
    case tooLarge
    case binary
    case directory
    case unreadable
    /// A symbolic link whose target does not exist.
    case dangling
}

/// Every read and write of a document: reads are coordinated, saves replace the file atomically.
enum EditorFileIO {
    struct Loaded: Sendable, Equatable {
        /// The file itself, with every symbolic link on the way to it resolved.
        let path: String
        let bytes: EditorFileBytes
        let baseline: EditorBaseline
        let isWritable: Bool
        let size: Int
    }

    enum Probe: Sendable, Equatable {
        case present(EditorDiskIdentity)
        /// `ENOENT` and nothing else: an empty file is present.
        case gone
        case unreachable
    }

    enum PreSave: Sendable, Equatable { case clear, changed, gone }

    enum SaveOutcome: Sendable, Equatable {
        case saved(EditorBaseline)
        case changed
        case deleted
        case failed
    }

    enum Strategy: Sendable, Equatable {
        /// A sibling temporary file renamed over the target.
        case atomic
        /// Written through the existing inode, which a hard link or a foreign owner needs kept.
        case inPlace
        case created
    }

    struct WriteError: Error {}

    // MARK: - Reading

    nonisolated static func resolve(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// A file that does not exist yet is named through its folder, which does.
    nonisolated static func resolveForWriting(_ path: String) -> String {
        if let resolved = resolve(path) { return resolved }
        let name = (path as NSString).lastPathComponent
        guard let folder = resolve((path as NSString).deletingLastPathComponent) else { return path }
        return (folder as NSString).appendingPathComponent(name)
    }

    nonisolated static func probe(_ path: String) -> Probe {
        var info = stat()
        if stat(path, &info) == 0 { return .present(identity(info)) }
        return errno == ENOENT ? .gone : .unreachable
    }

    /// The size cap is checked on `stat`, so a refused file is never read into memory.
    @concurrent
    static func load(_ openedPath: String) async -> Result<Loaded, EditorFileError> {
        guard let path = resolve(openedPath) else {
            var link = stat()
            let isLink = lstat(openedPath, &link) == 0 && (link.st_mode & S_IFMT) == S_IFLNK
            return .failure(isLink ? .dangling : .unreadable)
        }
        var info = stat()
        guard stat(path, &info) == 0 else { return .failure(.unreadable) }
        guard (info.st_mode & S_IFMT) != S_IFDIR else { return .failure(.directory) }
        guard (info.st_mode & S_IFMT) == S_IFREG else { return .failure(.unreadable) }
        guard EditorSizePolicy.tier(bytes: Int(info.st_size)) != .refused else { return .failure(.tooLarge) }
        guard let read = read(path) else { return .failure(.unreadable) }
        guard EditorSizePolicy.tier(bytes: read.data.count) != .refused else { return .failure(.tooLarge) }
        do {
            let bytes = try EditorFileBytes.decode(read.data)
            return .success(
                Loaded(
                    path: path, bytes: bytes,
                    baseline: EditorBaseline(identity: read.identity, digest: EditorBaseline.digest(of: read.data)),
                    isWritable: access(path, W_OK) == 0, size: read.data.count))
        } catch {
            return .failure(.binary)
        }
    }

    /// Coordinated, so a file kept in the cloud is fetched first; one byte past the cap says too large.
    nonisolated static func read(_ path: String) -> (data: Data, identity: EditorDiskIdentity)? {
        var result: (Data, EditorDiskIdentity)?
        var failure: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            readingItemAt: URL(fileURLWithPath: path), options: .withoutChanges, error: &failure
        ) { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return }
            defer { try? handle.close() }
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0,
                let data = try? handle.read(upToCount: EditorSizePolicy.openLimit + 1) ?? Data()
            else { return }
            result = (data, identity(info))
        }
        return result
    }

    // MARK: - Saving

    /// The check every write goes through, an autosave included.
    nonisolated static func preSaveCheck(_ path: String, baseline: EditorBaseline) -> PreSave {
        switch probe(path) {
        case .gone: return .gone
        case .unreachable: return .changed
        case .present(let identity):
            if identity == baseline.identity { return .clear }
            guard let read = read(path) else { return .changed }
            return EditorBaseline.digest(of: read.data) == baseline.digest ? .clear : .changed
        }
    }

    /// With no baseline the target is written whatever it holds: a new file, or a chosen overwrite.
    @concurrent
    static func save(
        _ data: Data, to path: String, baseline: EditorBaseline?, beforeInPlace: @Sendable () -> Bool
    ) async -> SaveOutcome {
        if let baseline {
            switch preSaveCheck(path, baseline: baseline) {
            case .clear: break
            case .changed: return .changed
            case .gone: return .deleted
            }
        }
        var written = false
        var failure: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(
            writingItemAt: URL(fileURLWithPath: path), options: .forReplacing, error: &failure
        ) { _ in
            written = (try? write(data, to: path, beforeInPlace: beforeInPlace)) != nil
        }
        guard written, case .present(let identity) = probe(path) else { return .failed }
        return .saved(EditorBaseline(identity: identity, digest: EditorBaseline.digest(of: data)))
    }

    @discardableResult
    nonisolated static func write(
        _ data: Data, to path: String, beforeInPlace: () -> Bool = { true }
    ) throws -> Strategy {
        let directory = (path as NSString).deletingLastPathComponent
        var info = stat()
        guard stat(path, &info) == 0 else {
            guard errno == ENOENT else { throw WriteError() }
            try replace(path, with: data, in: directory, copyingMetadataFrom: nil)
            return .created
        }
        if info.st_nlink == 1, info.st_uid == getuid(), access(directory, W_OK) == 0 {
            try replace(path, with: data, in: directory, copyingMetadataFrom: info)
            return .atomic
        }
        // Not crash-atomic, so the caller's recovery draft has to be on disk before the first byte.
        guard beforeInPlace() else { throw WriteError() }
        let descriptor = open(path, O_WRONLY)
        guard descriptor >= 0 else { throw WriteError() }
        defer { close(descriptor) }
        try writeAll(data, to: descriptor)
        guard ftruncate(descriptor, off_t(data.count)) == 0 else { throw WriteError() }
        sync(descriptor)
        return .inPlace
    }

    /// `mkstemp`, write, full sync, copy the target's metadata, rename, then sync the directory.
    private nonisolated static func replace(
        _ path: String, with data: Data, in directory: String, copyingMetadataFrom target: stat?
    ) throws {
        var template = Array("\(directory)/.\((path as NSString).lastPathComponent).tk-XXXXXX".utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw WriteError() }
        let temporary = String(decoding: template.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        do {
            defer { close(descriptor) }
            try writeAll(data, to: descriptor)
            sync(descriptor)
            if let target {
                guard copyfile(path, temporary, nil, copyfile_flags_t(COPYFILE_METADATA)) == 0 else {
                    throw WriteError()
                }
                keepCreationDate(target, on: descriptor)
                // The metadata copy carried the old modification time over with the rest.
                guard futimens(descriptor, nil) == 0 else { throw WriteError() }
            } else {
                guard fchmod(descriptor, 0o644) == 0 else { throw WriteError() }
            }
            guard rename(temporary, path) == 0 else { throw WriteError() }
        } catch {
            unlink(temporary)
            throw error
        }
        let folder = open(directory, O_RDONLY)
        if folder >= 0 {
            fsync(folder)
            close(folder)
        }
    }

    private nonisolated static func keepCreationDate(_ target: stat, on descriptor: Int32) {
        var attributes = attrlist()
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        var created = target.st_birthtimespec
        fsetattrlist(descriptor, &attributes, &created, MemoryLayout<timespec>.size, 0)
    }

    private nonisolated static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let count = Darwin.write(descriptor, buffer.baseAddress?.advanced(by: offset), buffer.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { throw WriteError() }
                offset += count
            }
        }
    }

    /// `F_FULLFSYNC` reaches the platter; a volume that lacks it still gets `fsync`.
    private nonisolated static func sync(_ descriptor: Int32) {
        if fcntl(descriptor, F_FULLFSYNC) != 0 { fsync(descriptor) }
    }

    private nonisolated static func identity(_ info: stat) -> EditorDiskIdentity {
        EditorDiskIdentity(
            device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino, size: info.st_size,
            mtimeNanoseconds: Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec))
    }
}
