import AppKit

extension DownloadsModule.Environment {
    /// The real Mac: finished files land in the chosen folder, else the user's Downloads.
    @MainActor static func live(values: TinykastValueStore, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        let fallback = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? home.appending(path: "Downloads", directoryHint: .isDirectory)
        let folder: @MainActor () -> URL = {
            FilePublisher.destination(chosen: values.string(DownloadsFolders.downloadsKey), fallback: fallback)
        }
        let tools = ToolLocator.live(home: home)
        let state = AppPaths.applicationSupport().appending(path: "Tinykast/Downloads", directoryHint: .isDirectory)
        return Self(
            downloads: folder, queues: state, tools: tools,
            clipboard: { NSPasteboard.general.string(forType: .string) ?? "" },
            copy: { text in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            torrents: .live(
                downloads: folder, state: state.appending(path: "Torrents", directoryHint: .isDirectory), tools: tools),
            interfaces: BondingInterfaceScanner.scan,
            defaultApp: .live(tools: tools))
    }
}
