import AppKit
import Darwin

extension TailnetReceiveSystem {
    /// The open source daemon's socket on macOS.
    static let socket = "/var/run/tailscaled.socket"

    @MainActor static func live() -> Self {
        // Its own registry, so ending the waiter never ends a file that is being sent.
        var tools = DownloadToolLookup().withOwnChildren()
        tools.locate = { await ExecutableLocator.locate($0) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return live(
            tools: tools, socket: socket, curl: URL(filePath: "/usr/bin/curl"), pgrep: URL(filePath: "/usr/bin/pgrep"),
            root: AppPaths.applicationSupport().appending(path: "Tinykast/Tailnet", directoryHint: .isDirectory),
            downloads: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? home.appending(path: "Downloads", directoryHint: .isDirectory),
            bundledCLI: { await TailnetSystem.bundledCLI() }, hasApp: { await TailnetSystem.appURL() != nil })
    }

    /// `tools`, `socket`, `curl` and `pgrep` are a suite's own stand-ins, so it never asks the Mac.
    static func live(
        tools: DownloadToolLookup, socket: String, curl: URL, pgrep: URL, root: URL, downloads: URL,
        bundledCLI: @escaping @Sendable () async -> URL? = { nil },
        hasApp: @escaping @Sendable () async -> Bool = { false }
    ) -> Self {
        let child: @Sendable (URL, [String], ChildProcess.Limits) -> ChildProcess = { tool, arguments, limits in
            ChildProcess(
                executable: tool, arguments: arguments, environment: tools.environment(running: tool),
                limits: limits, reaper: tools.children)
        }
        // No environment for the system tools: a proxy or a curlrc of the user's must not steer them.
        let plain: @Sendable (URL, [String], ChildProcess.Limits) -> ChildProcess = { tool, arguments, limits in
            ChildProcess(executable: tool, arguments: arguments, environment: [:], limits: limits, reaper: tools.children)
        }
        return Self(
            tailscale: {
                if let found = await tools.resolve(.tailscale) { return found }
                return await bundledCLI()
            },
            socketConnects: { connects(socket) },
            hasApp: hasApp,
            capture: { cli, arguments in
                try await child(cli, arguments, .query).capture(limit: TailnetSystem.statusLimit)
            },
            waiter: { waits in
                plain(curl, TailnetArguments.waiter(socket: socket, waits: waits), waits ? .none : .query)
            },
            mover: { cli, arguments in child(cli, arguments, .none) },
            hasOtherReader: {
                let listing = try? await plain(pgrep, TailnetArguments.readers, .query).capture(limit: TailnetInbox.answerLimit)
                return TailnetInbox.hasOtherReader(
                    listing: String(decoding: listing?.data ?? Data(), as: UTF8.self), staging: root.path)
            },
            terminateAll: { tools.children.terminateAll() },
            root: root, downloads: downloads,
            freeSpace: { folder in
                let values = try? folder.resourceValues(
                    forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
                guard let values else { return 0 }
                // The first is zero on volumes that are not APFS, where only the second is filled in.
                return max(values.volumeAvailableCapacityForImportantUsage ?? 0, Int64(values.volumeAvailableCapacity ?? 0))
            },
            volume: { folder in
                var info = stat()
                return stat(folder.path, &info) == 0 ? Int64(info.st_dev) : nil
            },
            publisher: TailnetPublisher(),
            writeManifest: { try $0.write(to: $1) },
            sleep: { try await Task.sleep(for: $0) },
            uptime: { ProcessInfo.processInfo.systemUptime },
            onWake: { handler in
                let center = NSWorkspace.shared.notificationCenter
                let token = center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { handler() }
                }
                return NotificationToken(token, center: center)
            },
            onSocketFolderChange: { handler in
                TailnetFolderWatch(URL(filePath: socket).deletingLastPathComponent().path, handler)
            },
            reveal: { NSWorkspace.shared.activateFileViewerSelecting($0) },
            open: { NSWorkspace.shared.open($0) })
    }

    /// Nil for a path longer than a socket address holds.
    static func address(_ path: String) -> sockaddr_un? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return address
    }

    private static func connects(_ path: String) -> Bool {
        guard var address = address(path) else { return false }
        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }
}

/// One event source on a folder, cancelled when the watch is let go.
private final class TailnetFolderWatch {
    private let source: any DispatchSourceFileSystemObject

    init?(_ folder: String, _ handler: @escaping @MainActor () -> Void) {
        let descriptor = open(folder, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { handler() } }
        source.setCancelHandler { close(descriptor) }
        source.activate()
    }

    deinit { source.cancel() }
}
