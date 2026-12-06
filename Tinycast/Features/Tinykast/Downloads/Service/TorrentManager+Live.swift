import AppKit
import Darwin
import UniformTypeIdentifiers

extension TorrentManager.Environment {
    /// The real Mac: aria2c from the user's own install, state in the add-on's private folder.
    static func live(
        downloads: @escaping @MainActor () -> URL, state: URL, tools: DownloadToolLookup,
        resolve: @escaping PublicWebProxy.Resolve = PublicWebProxy.anyPort
    ) -> Self {
        let tools = tools.withOwnChildren()
        let inputs = state.appending(path: "active.json")
        return Self(
            downloads: downloads,
            startSession: { folder, extra in
                try await Aria2Session.start(
                    tools: tools, downloads: folder, state: state, extra: extra, resolve: resolve)
            },
            read: { try await TorrentFileReader.read($0) },
            quarantine: TorrentFileReader.quarantine,
            pick: TorrentFileReader.pick,
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            load: { (try? JSONDecoder().decode([TorrentInput].self, from: Data(contentsOf: inputs))) ?? [] },
            save: { active in
                try? FileManager.default.createDirectory(
                    at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try? JSONEncoder().encode(active).write(to: inputs, options: .atomic)
            },
            halt: { tools.children.terminateAll() })
    }
}

/// Reads `.torrent` files under the size cap and marks finished files as downloaded.
nonisolated enum TorrentFileReader {
    @concurrent
    static func read(_ input: TorrentInput) async throws -> Data {
        let limit = TorrentMetainfo.maxBytes
        switch input {
        case .magnet:
            throw CocoaError(.fileReadUnsupportedScheme)
        case .file(let url):
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max <= limit else {
                throw CocoaError(.fileReadTooLarge)
            }
            return try Data(contentsOf: url)
        case .remote(let url):
            return try await remote(url, limit: limit)
        }
    }

    /// A copied link is fetched as a webpage is: from a public address only, through the proxy that pins it.
    @MainActor
    private static func remote(_ url: URL, limit: Int) async throws -> Data {
        try PublicWebAddress.validate(url)
        let proxy = try PublicWebProxy()
        defer { proxy.stop() }
        let configuration = WebpageExtractor.session(proxy: try await proxy.start())
        configuration.timeoutIntervalForRequest = 30
        do {
            return try await fetch(url, configuration: configuration, limit: limit)
        } catch {
            throw proxy.refusal ?? error
        }
    }

    @concurrent
    private static func fetch(_ url: URL, configuration: URLSessionConfiguration, limit: Int) async throws -> Data {
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? false,
              response.expectedContentLength <= Int64(limit) else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit { throw CocoaError(.fileReadTooLarge) }
        }
        return data
    }

    /// The same mark a browser leaves, so Gatekeeper treats the files like any download.
    static func quarantine(_ files: [URL]) {
        let value = String(format: "0083;%08x;Tinykast;", Int(Date().timeIntervalSince1970))
        for file in files {
            _ = value.withCString { setxattr(file.path, "com.apple.quarantine", $0, strlen($0), 0, 0) }
        }
    }

    /// The multi-select Open panel for `.torrent` files.
    @MainActor
    static func pick() async -> [URL] {
        guard NSApp.modalWindow == nil else { return [] }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "torrent") ?? .data]
        // An accessory app's panel opens behind the frontmost app without this.
        NSApp.activate()
        return panel.runModal() == .OK ? panel.urls : []
    }
}
