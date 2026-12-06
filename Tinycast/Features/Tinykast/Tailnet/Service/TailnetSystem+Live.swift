import AppKit
import Darwin

extension TailnetSystem {
    /// Tailscale's own apps, whose bundle carries the CLI when Homebrew's is not installed.
    private static let appBundleIDs = ["io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"]
    private static let archiver = URL(filePath: "/usr/bin/bsdtar")
    /// A UTF-8 locale makes `bsdtar` mark names as UTF-8; nothing of the user's environment reaches it.
    private static let archiverEnvironment = ["LC_ALL": "en_US.UTF-8"]

    /// Where one of Tailscale's own apps is installed; nil with only the open source daemon.
    @MainActor static func appURL() -> URL? {
        appBundleIDs.lazy.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }.first
    }

    @MainActor static func live() -> Self {
        var tools = DownloadToolLookup()
        tools.locate = { await ExecutableLocator.locate($0) }
        return live(tools: tools, bundledCLI: bundledCLI)
    }

    /// `tools` decides where the CLI is looked for; a suite hands in a folder of stand-ins.
    static func live(tools: DownloadToolLookup, bundledCLI: @escaping @Sendable () async -> URL? = { nil }) -> Self {
        Self(
            tailscale: {
                if let found = await tools.resolve(.tailscale) { return found }
                return await bundledCLI()
            },
            capture: { cli, arguments in
                try await ChildProcess(
                    executable: cli, arguments: arguments, environment: tools.environment(running: cli),
                    limits: .query, reaper: tools.children
                ).capture(limit: statusLimit)
            },
            child: { cli, arguments, standardInput in
                ChildProcess(
                    executable: cli, arguments: arguments, environment: tools.environment(running: cli),
                    limits: .none, standardInput: standardInput, reaper: tools.children)
            },
            archiver: { arguments, standardOutput in
                ChildProcess(
                    executable: archiver, arguments: arguments, environment: archiverEnvironment,
                    limits: .none, standardOutput: standardOutput, reaper: tools.children)
            },
            pipe: {
                var fds: [Int32] = [0, 0]
                guard Darwin.pipe(&fds) == 0 else { return nil }
                for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
                return (fds[0], fds[1])
            },
            terminateAll: { tools.children.terminateAll() },
            lstat: { path in
                var info = stat()
                return Darwin.lstat(path, &info) == 0 ? facts(info) : nil
            },
            list: { try? FileManager.default.contentsOfDirectory(atPath: $0) },
            open: { path in
                // Non-blocking only for the open itself: a FIFO swapped in for the file would wait forever.
                let descriptor = Darwin.open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                guard descriptor >= 0 else { return nil }
                var info = stat()
                guard fstat(descriptor, &info) == 0, fcntl(descriptor, F_SETFL, O_RDONLY) == 0 else {
                    Darwin.close(descriptor)
                    return nil
                }
                return TailnetOpenFile(descriptor: descriptor, facts: facts(info))
            },
            offset: { Int64(lseek($0, 0, SEEK_CUR)) },
            close: { _ = Darwin.close($0) },
            pause: { try await Task.sleep(for: tick) },
            uptime: { ProcessInfo.processInfo.systemUptime },
            selection: { try await TinykastFinder.selection() },
            clipboardFiles: {
                let urls = NSPasteboard.general.readObjects(
                    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
                return urls ?? []
            },
            chooseFiles: {
                guard NSApp.modalWindow == nil else { return [] }
                let panel = NSOpenPanel()
                panel.allowsMultipleSelection = true
                panel.canChooseDirectories = true
                // An accessory app's panel opens behind the frontmost app without this.
                NSApp.activate()
                return panel.runModal() == .OK ? panel.urls : []
            },
            openAutomationSettings: { TinykastFinder.openAutomationSettings() })
    }

    private static func facts(_ info: stat) -> TailnetFileFacts {
        let kind: TailnetFileFacts.Kind = switch info.st_mode & S_IFMT {
        case S_IFREG: .regular
        case S_IFDIR: .directory
        case S_IFLNK: .link
        default: .other
        }
        return TailnetFileFacts(kind: kind, size: Int64(info.st_size), device: Int64(info.st_dev), inode: UInt64(info.st_ino))
    }

    @MainActor static func bundledCLI() -> URL? {
        appBundleIDs.lazy
            .compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
            .map { $0.appending(path: "Contents/MacOS/Tailscale") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}
