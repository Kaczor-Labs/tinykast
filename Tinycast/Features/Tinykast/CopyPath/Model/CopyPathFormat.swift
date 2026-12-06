import Foundation

/// How Copy Path writes the files it was given.
enum CopyPathFormat: Sendable, CaseIterable {
    /// One absolute path per line.
    case posix
    /// Every path single-quoted for a shell, on one line.
    case quoted
    /// One percent-encoded `file://` link per line.
    case link

    /// Nil when no file URL was given, so nothing is copied.
    func text(for urls: [URL]) -> String? {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return nil }
        switch self {
        case .posix: return files.map(Self.path).joined(separator: "\n")
        case .quoted: return files.map { Self.quoted(Self.path($0)) }.joined(separator: " ")
        case .link: return files.map { URL(filePath: Self.path($0)).absoluteString }.joined(separator: "\n")
        }
    }

    /// The decoded path without a trailing slash; the root keeps its own.
    static func path(_ url: URL) -> String {
        var path = Substring(url.standardizedFileURL.path(percentEncoded: false))
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return String(path)
    }

    /// POSIX shell single quotes: nothing inside expands, and a quote is closed, escaped and reopened.
    static func quoted(_ path: String) -> String {
        "'" + path.replacing("'", with: "'\\''") + "'"
    }
}
