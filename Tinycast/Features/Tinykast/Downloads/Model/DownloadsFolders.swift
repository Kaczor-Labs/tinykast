import Foundation

/// Where finished files go: the folder the user chose, else the one the Mac calls Downloads.
nonisolated enum DownloadsFolders {
    static let downloadsKey = "downloads.folder"

    static func downloads(chosen: String?, fallback: URL) -> URL {
        guard let chosen, chosen.hasPrefix("/") else { return fallback }
        return URL(filePath: chosen, directoryHint: .isDirectory)
    }

    /// Distill's own outputs sit one folder down, apart from plain downloads.
    static func distill(in downloads: URL) -> URL { downloads.appending(path: "Distill", directoryHint: .isDirectory) }
}
