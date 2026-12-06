import Darwin
import Foundation
import Testing

@testable import Tinycast

@Suite(.timeLimit(.minutes(1)))
struct DownloadsProcessTests {
    private static let shell = URL(filePath: "/bin/sh")

    /// A tool that starts a helper, names it, then waits on it, as yt-dlp waits on ffmpeg or aria2c.
    private struct ToolRun {
        let run: Task<DownloadProcessResult, any Error>
        let helper: pid_t

        init(limits: ChildProcess.Limits = .none, reaper: ChildProcessReaper? = nil) async throws {
            let child = ChildProcess(
                executable: DownloadsProcessTests.shell, arguments: ["-c", "sleep 300 & echo $!; wait"],
                environment: [:], limits: limits, reaper: reaper)
            let lines = AsyncStream<String>.makeStream()
            run = Task { try await child.run(onLine: { lines.continuation.yield($0) }) }
            var printed = lines.stream.makeAsyncIterator()
            helper = try #require(await printed.next().flatMap { pid_t($0) })
        }
    }

    @Test func aRunReturnsItsOutputErrorsAndStatus() async throws {
        let result = try await ChildProcess(
            executable: Self.shell, arguments: ["-c", "echo out; echo err >&2; exit 3"], environment: [:]
        ).run()

        #expect(result == DownloadProcessResult(status: 3, output: "out\n", errors: "err\n"))
    }

    @Test func aRunHandsOverEachLineAsItIsPrinted() async throws {
        let lines = AsyncStream<String>.makeStream()
        let result = try await ChildProcess(
            executable: Self.shell, arguments: ["-c", "printf 'one\\ntwo\\rthree'"], environment: [:]
        ).run(onLine: { lines.continuation.yield($0) })
        lines.continuation.finish()

        var seen: [String] = []
        for await line in lines.stream { seen.append(line) }
        #expect(seen == ["one", "two", "three"])
        #expect(result.status == 0)
    }

    @Test func aChildGetsOnlyTheEnvironmentItIsGiven() async throws {
        let result = try await ChildProcess(
            executable: URL(filePath: "/usr/bin/env"), arguments: [], environment: ["ONLY": "this"]
        ).run()

        #expect(result.output == "ONLY=this\n")
    }

    @Test func cancellingARunEndsItsWholeProcessGroup() async throws {
        let tool = try await ToolRun()

        tool.run.cancel()

        await #expect(throws: CancellationError.self) { try await tool.run.value }
        await DownloadsTestSupport.exit(of: tool.helper)
    }

    @Test func aRunPastItsDeadlineIsEndedWithItsHelpers() async throws {
        let tool = try await ToolRun(limits: .init(deadline: .milliseconds(300)))

        await #expect(throws: ChildProcess.TimedOut.self) { try await tool.run.value }
        await DownloadsTestSupport.exit(of: tool.helper)
    }

    @Test func aRunThatPrintsNothingMoreIsEndedWithItsHelpers() async throws {
        let tool = try await ToolRun(limits: .init(quiet: .milliseconds(300)))

        await #expect(throws: ChildProcess.TimedOut.self) { try await tool.run.value }
        await DownloadsTestSupport.exit(of: tool.helper)
    }

    @Test func aHaltEndsEveryRunItsLookupStarted() async throws {
        let reaper = ChildProcessReaper()
        let tool = try await ToolRun(reaper: reaper)

        reaper.terminateAll()

        await #expect(throws: CancellationError.self) { try await tool.run.value }
        await DownloadsTestSupport.exit(of: tool.helper)
    }

    @Test func aCaptureStopsATooThatPrintsPastItsLimit() async throws {
        let child = ChildProcess(executable: URL(filePath: "/usr/bin/yes"), arguments: [], environment: [:])

        await #expect(throws: ChildProcess.OutputLimitExceeded.self) { try await child.capture(limit: 4096) }
    }

    @Test func aToolIsFoundByNameInItsFoldersAndNeverByPath() async throws {
        let scratch = try ScratchDirectory("tools")
        let tool = scratch.url.appending(path: "yt-dlp")
        try Data("#!/bin/sh\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        var lookup = DownloadToolLookup(directories: [scratch.url], home: scratch.url, environment: [:])
        let asked = AsyncStream<String>.makeStream()
        lookup.locate = { name in
            asked.continuation.yield(name)
            return nil
        }

        #expect(lookup.find(.ytDlp) == tool)
        #expect(await lookup.resolve(.ffmpeg) == nil)
        #expect(await lookup.resolve(.ffmpeg) == nil)
        #expect(await lookup.resolve(DownloadTool(name: "../yt-dlp", installCommand: "")) == nil)
        asked.continuation.finish()
        var names: [String] = []
        for await name in asked.stream { names.append(name) }
        #expect(names == ["ffmpeg"])
    }

    @MainActor
    @Test func anEngineStartCancelledMidwayEndsItsChildWithoutTheQuitGrace() async throws {
        let world = try DownloadsWorld("process")
        let state = world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory)
        try world.tool("aria2c", """
            dir=$(/usr/bin/dirname "${1#--conf-path=}")
            trap 'echo asked > "$dir/interrupted"' INT
            echo ready > "$dir/ready"
            /bin/sleep 300 &
            wait
            """)
        let tools = world.tools
        let downloads = world.downloads
        let starting = Task { try await Aria2Session.start(tools: tools, downloads: downloads, state: state, extra: []) }
        while !FileManager.default.fileExists(atPath: state.appending(path: "ready").path) { await Task.yield() }
        let running = DownloadsE2ETests.pids(try await DownloadsTestSupport.processes(matching: state.path))
        #expect(!running.isEmpty)

        starting.cancel()

        await #expect(throws: (any Error).self) { _ = try await starting.value }
        for pid in running { await DownloadsTestSupport.exit(of: pid) }
        #expect(try await DownloadsTestSupport.processes(matching: state.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: state.appending(path: "interrupted").path))
    }
}
