import Foundation
import Synchronization

/// Finds the user's own tools and runs them, each run in a process group this locator can end.
struct ToolLocator: Sendable {
    struct Reading: Sendable {
        let tool: ExternalTool
        let path: URL?
        let version: String?
    }

    let directories: [URL]
    let environment: [String: String]
    /// Shared by copies until `withOwnChildren`, so a halt can end the runs this lookup started.
    private(set) var children = ChildProcessReaper()
    /// Asks the user's login shell for a tool no search folder holds; nil keeps to the folders.
    var locate: (@Sendable (String) async -> URL?)?
    /// What the shell answered, a miss included, so each tool is asked once per lookup.
    private let located = LocatedTools()

    init(
        directories: [URL]? = nil,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment parent: [String: String] = ProcessInfo.processInfo.environment
    ) {
        let folders = directories ?? Self.searchDirectories(home: home, path: parent["PATH"] ?? "/usr/bin:/bin")
        self.directories = folders
        var environment = parent
        environment["PATH"] = folders.map(\.path).joined(separator: ":")
        environment["HOME"] = environment["HOME"] ?? home.path
        self.environment = environment
    }

    /// The app's search: Homebrew's and Cargo's folders, then one question to the user's login shell.
    static func live(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Self {
        var locator = ToolLocator(home: home)
        locator.locate = { await ExecutableLocator.locate($0) }
        return locator
    }

    /// Same search, own registry: one queue's halt never ends another queue's runs.
    func withOwnChildren() -> Self {
        var copy = self
        copy.children = ChildProcessReaper()
        return copy
    }

    /// An app started from Finder gets a bare PATH, so Homebrew's and Cargo's folders are searched.
    static func searchDirectories(home: URL, path: String) -> [URL] {
        let paths = ["/opt/homebrew/bin", "/usr/local/bin", home.appending(path: ".local/bin").path,
                     home.appending(path: ".cargo/bin").path]
            + path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        var seen = Set<String>()
        return paths.filter { seen.insert($0).inserted }.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    func find(_ tool: ExternalTool) -> URL? {
        guard Self.isName(tool.name) else { return nil }
        return directories.lazy.map { $0.appending(path: tool.name) }.first(where: Self.isTool)
            ?? located.answer(tool.name).flatMap { $0 }
    }

    /// `find`, then one question to the login shell: MacPorts, nix or a PATH of the user's own.
    func resolve(_ tool: ExternalTool) async -> URL? {
        if let found = find(tool) { return found }
        guard Self.isName(tool.name), let locate, located.answer(tool.name) == nil else { return nil }
        let answer = await locate(tool.name).flatMap { Self.isTool($0) ? $0 : nil }
        located.record(answer, for: tool.name)
        return answer
    }

    /// A tool's own folder leads its PATH, so the helpers installed beside it are found.
    func environment(running executable: URL) -> [String: String] {
        let folder = executable.deletingLastPathComponent().path
        guard !directories.contains(where: { $0.path == folder }) else { return environment }
        var environment = environment
        environment["PATH"] = folder + ":" + (environment["PATH"] ?? "")
        return environment
    }

    /// A tool is named, never given as a path.
    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && !name.contains("/") && name != "." && name != ".."
    }

    private static func isTool(_ url: URL) -> Bool {
        var directory = ObjCBool(false)
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory)
            && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
    }

    func capture(_ executable: URL, arguments: [String], limit: Int) async throws -> (status: Int32, data: Data) {
        try await ChildProcess(
            executable: executable, arguments: arguments, environment: environment(running: executable),
            limits: .query, reaper: children
        ).capture(limit: limit)
    }

    func run(
        _ executable: URL, arguments: [String], workingDirectory: URL? = nil, limits: ChildProcess.Limits = .query,
        onLine: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> ToolProcessResult {
        try await ChildProcess(
            executable: executable, arguments: arguments, environment: environment(running: executable),
            workingDirectory: workingDirectory, limits: limits, reaper: children
        ).run(onLine: onLine)
    }

    @concurrent
    func lookup(_ tool: ExternalTool, timeout: Duration = .seconds(5)) async throws -> Reading {
        try Task.checkCancellation()
        guard let path = await resolve(tool) else { return Reading(tool: tool, path: nil, version: nil) }
        let version = try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask {
                let result = try await ChildProcess(
                    executable: path, arguments: tool.versionArguments, environment: environment(running: path),
                    reaper: children).run()
                let output = result.output.isEmpty ? result.errors : result.output
                return output.split(whereSeparator: \.isNewline).first.map(String.init)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next().flatMap { $0 }
        }
        try Task.checkCancellation()
        return Reading(tool: tool, path: path, version: version)
    }
}

private final class LocatedTools: Sendable {
    private let answers = Mutex<[String: URL?]>([:])

    /// Nil before the shell was asked; `.some(nil)` once it said the tool is not installed.
    func answer(_ name: String) -> URL?? { answers.withLock { $0[name] } }

    func record(_ url: URL?, for name: String) { answers.withLock { $0[name] = .some(url) } }
}

/// Runs one system tool, named by its absolute path, to its end and says whether it exited cleanly.
typealias TinykastToolRunner = @Sendable (_ executable: String, _ arguments: [String]) async -> Bool

extension ToolLocator {
    /// What a host built without a runner gets: nothing starts, and nothing counts as done.
    static let noTool: TinykastToolRunner = { _, _ in false }

    static let systemTool: TinykastToolRunner = { executable, arguments in
        let child = ChildProcess(
            executable: URL(filePath: executable), arguments: arguments,
            environment: ProcessInfo.processInfo.environment, limits: .query)
        return (try? await child.run())?.status == 0
    }
}
