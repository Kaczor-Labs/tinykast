import Foundation

/// Reads what a preview may show of a file, and never more than its plan allows.
enum QuickLookPreviewReader {
    @concurrent
    static func read(_ url: URL) async -> QuickLookPreviewPolicy.Content {
        content(of: url)
    }

    /// The size comes from the open descriptor, so the plan describes the file that is then read.
    nonisolated static func content(of url: URL) -> QuickLookPreviewPolicy.Content {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return .notice(.unreadable) }
        defer { try? handle.close() }
        var status = stat()
        guard fstat(handle.fileDescriptor, &status) == 0, status.st_mode & S_IFMT == S_IFREG else {
            return .notice(.unreadable)
        }
        let plan = QuickLookPreviewPolicy.plan(bytes: Int(status.st_size), pathExtension: url.pathExtension)
        guard plan != .tooLarge else { return .notice(.tooLarge) }
        guard let data = try? handle.read(upToCount: plan.readLimit) ?? Data() else {
            return .notice(.unreadable)
        }
        return QuickLookPreviewPolicy.content(of: data, plan: plan)
    }
}
