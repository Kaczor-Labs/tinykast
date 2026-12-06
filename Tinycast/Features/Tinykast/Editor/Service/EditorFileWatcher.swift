import Foundation

/// kqueue sources for open documents: one per file and one, shared, per parent folder.
@MainActor
final class EditorFileWatcher {
    enum Event: Sendable, Equatable {
        /// The watched inode was written, extended, deleted or had its attributes changed.
        case file
        /// The watched inode was renamed; `path(of:)` says where it is now.
        case renamed
        /// Something in the folder changed, which is how a replacement by rename shows up.
        case folder
    }

    private final class Watch {
        var path: String
        var descriptor: Int32 = -1
        var source: (any DispatchSourceFileSystemObject)?
        let handler: @MainActor (Event) -> Void

        init(path: String, handler: @escaping @MainActor (Event) -> Void) {
            self.path = path
            self.handler = handler
        }
    }

    private struct Folder {
        let source: any DispatchSourceFileSystemObject
        var watchers: Set<UUID>
    }

    private var watches: [UUID: Watch] = [:]
    private var folders: [String: Folder] = [:]

    /// Live kqueue sources; zero once the last window closed.
    var sourceCount: Int { watches.values.count { $0.source != nil } + folders.count }

    func watch(_ path: String, handler: @escaping @MainActor (Event) -> Void) -> UUID {
        let id = UUID()
        let watch = Watch(path: path, handler: handler)
        watches[id] = watch
        arm(watch)
        join(folder(of: path), id: id)
        return id
    }

    /// Points the file source at whatever inode the path names now, after a replace or a recreate.
    func rearm(_ id: UUID) {
        guard let watch = watches[id] else { return }
        disarm(watch)
        arm(watch)
    }

    func move(_ id: UUID, to path: String) {
        guard let watch = watches[id], watch.path != path else { return }
        leave(folder(of: watch.path), id: id)
        watch.path = path
        join(folder(of: path), id: id)
        rearm(id)
    }

    /// Where the watched inode lives now, which after a rename is no longer `path`.
    func path(of id: UUID) -> String? {
        guard let watch = watches[id], watch.descriptor >= 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(watch.descriptor, F_GETPATH, &buffer) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    func cancel(_ id: UUID) {
        guard let watch = watches.removeValue(forKey: id) else { return }
        disarm(watch)
        leave(folder(of: watch.path), id: id)
    }

    func cancelAll() {
        for id in Array(watches.keys) { cancel(id) }
    }

    private func folder(of path: String) -> String { (path as NSString).deletingLastPathComponent }

    private func arm(_ watch: Watch) {
        let events: DispatchSource.FileSystemEvent = [.write, .extend, .delete, .rename, .attrib]
        guard let source = Self.source(watch.path, events: events) else { return }
        watch.descriptor = Int32(source.handle)
        source.setEventHandler { [weak watch, weak source] in
            MainActor.assumeIsolated {
                guard let watch, let source, watch.source === source else { return }
                watch.handler(source.data.contains(.rename) ? .renamed : .file)
            }
        }
        watch.source = source
        source.resume()
    }

    private func disarm(_ watch: Watch) {
        watch.source?.cancel()
        watch.source = nil
        watch.descriptor = -1
    }

    private func join(_ folder: String, id: UUID) {
        if folders[folder] != nil {
            folders[folder]?.watchers.insert(id)
            return
        }
        guard let source = Self.source(folder, events: .write) else { return }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let watchers = self.folders[folder]?.watchers else { return }
                for id in watchers { self.watches[id]?.handler(.folder) }
            }
        }
        folders[folder] = Folder(source: source, watchers: [id])
        source.resume()
    }

    private func leave(_ folder: String, id: UUID) {
        guard var entry = folders[folder] else { return }
        entry.watchers.remove(id)
        if entry.watchers.isEmpty {
            entry.source.cancel()
            folders[folder] = nil
        } else {
            folders[folder] = entry
        }
    }

    /// `O_EVTONLY` neither reads the file nor keeps its volume from unmounting.
    private static func source(
        _ path: String, events: DispatchSource.FileSystemEvent
    ) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: events, queue: .main)
        source.setCancelHandler { close(descriptor) }
        return source
    }
}
