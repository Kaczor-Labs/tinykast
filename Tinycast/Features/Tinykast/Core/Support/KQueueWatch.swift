import Darwin
import Dispatch

/// One kqueue source on a path: `O_EVTONLY` neither reads it nor keeps its volume mounted, and
/// `O_CLOEXEC` keeps the descriptor out of every child the app spawns.
nonisolated enum KQueueWatch {
    /// An inactive source; its cancel closes the descriptor. Nil when the path cannot be opened.
    static func source(
        _ path: String, events: DispatchSource.FileSystemEvent, queue: DispatchQueue = .main
    ) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: events, queue: queue)
        source.setCancelHandler { close(descriptor) }
        return source
    }
}
