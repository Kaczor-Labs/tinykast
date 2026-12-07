import Foundation
import Testing

@testable import Tinycast

/// Real files over a loopback server of the suite's own, and the user's real tools where installed.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct DownloadsE2ETests {
    /// Downloads its source over HTTP and saves it under the name the link ends in.
    private struct FetchRunner: DownloadRunner {
        let kind = "fetch"
        let tools: [ExternalTool] = []

        func run(_ job: DownloadJob, context: DownloadRunContext) async throws -> URL? {
            let url = try #require(URL(string: job.source))
            let data = try await DownloadsE2ETests.fetch(url)
            return try FilePublisher.publish(
                data, in: context.destination, stem: url.deletingPathExtension().lastPathComponent,
                suffix: "." + url.pathExtension)
        }
    }

    private static let page = """
        <html><head><title>Field Notes</title></head>
        <body><h1>Field Notes</h1><p>Rain &amp; wind over <a href="/hills">the hills</a>.</p></body></html>
        """

    private static var plain: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        return configuration
    }

    nonisolated private static func fetch(_ url: URL) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        return try await session.data(from: url).0
    }

    private static func bytes(_ count: Int, seed: UInt8) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31) &+ seed })
    }

    /// A one-second clip or tone made by the user's own ffmpeg.
    static func media(_ name: String, in world: DownloadsWorld, _ arguments: [String]) async throws -> Data {
        let tools = world.installedTools
        let ffmpeg = try #require(tools.find(.ffmpeg))
        let file = world.scratch.url.appending(path: name)
        let result = try await ChildProcess(
            executable: ffmpeg, arguments: ["-v", "error", "-y"] + arguments + [file.path],
            environment: tools.environment, limits: .init(deadline: .seconds(60))
        ).run()
        try #require(result.status == 0, "\(result.errors)")
        return try Data(contentsOf: file)
    }

    static func clip(in world: DownloadsWorld) async throws -> Data {
        try await media("clip.mp4", in: world, [
            "-f", "lavfi", "-i", "testsrc=duration=1:size=160x120:rate=10", "-f", "lavfi", "-i",
            "sine=frequency=440:duration=1", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest"
        ])
    }

    static func pids(_ processes: [String]) -> [pid_t] {
        processes.compactMap { $0.split(separator: " ").first.flatMap { pid_t($0) } }
    }

    static func isAria2c(_ process: String) -> Bool {
        process.split(separator: " ").dropFirst().first?.hasSuffix("/aria2c") ?? false
    }

    @Test func aQueueDownloadsRealFilesInTheOrderTheyWereQueued() async throws {
        let world = try DownloadsWorld("e2e")
        let bodies = ["one", "two", "three"].enumerated().map { ($1, Self.bytes(200_000, seed: UInt8($0))) }
        let server = try await LocalHTTPServer.start(
            Dictionary(uniqueKeysWithValues: bodies.map {
                ("/\($0.0).bin", .init(type: "application/octet-stream", body: $0.1))
            }))
        let queue = try await DownloadQueue(
            file: world.scratch.url.appending(path: "queue.json"), destination: world.downloads, maxConcurrent: 1,
            tools: world.tools)
        queue.register(FetchRunner())

        queue.enqueue(kind: "fetch", sources: bodies.map { server.url("/\($0.0).bin").absoluteString })
        _ = await DownloadsTestSupport.value { queue.jobs.allSatisfy(\.state.isFinished) ? true : nil }

        #expect(queue.jobs.map(\.state) == [.done, .done, .done])
        #expect(server.seen == ["GET /one.bin", "GET /two.bin", "GET /three.bin"])
        for (name, body) in bodies {
            #expect(try Data(contentsOf: world.downloads.appending(path: "\(name).bin")) == body)
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: world.downloads.path)
        #expect(left.sorted() == ["one.bin", "three.bin", "two.bin"])
        await queue.stop()
    }

    @Test func aPageFetchedOverHTTPIsSavedAsMarkdown() async throws {
        let world = try DownloadsWorld("e2e")
        let server = try await LocalHTTPServer.start(["/notes": .init(type: "text/html", body: Data(Self.page.utf8))])
        let source = server.url("/notes")

        let saved = try await WebpageSaver(destination: world.downloads)
            .save(source, saved: world.clock.now, timeZone: .gmt) { url in
                let html = String(decoding: try await Self.fetch(url), as: UTF8.self)
                return .article(.init(
                    title: "Field Notes", author: "127.0.0.1", published: nil, source: url, baseURL: url, html: html))
            }

        let text = try String(contentsOf: saved, encoding: .utf8)
        #expect(saved.lastPathComponent == "127.0.0.1 - Field Notes.md")
        #expect(text.hasSuffix("# Field Notes\n\nRain & wind over [the hills](<http://127.0.0.1:\(server.port)/hills>).\n"))
        #expect(server.seen == ["GET /notes"])
    }

    @Test func aRealWebpageJobNeverReachesTheLoopbackServer() async throws {
        let world = try DownloadsWorld("e2e")
        let server = try await LocalHTTPServer.start(["/notes": .init(type: "text/html", body: Data(Self.page.utf8))])
        let job = DownloadJob(
            id: "1", kind: WebpageRunner.kind, source: server.url("/notes").absoluteString, title: "notes",
            created: world.clock.now)

        await #expect(throws: PublicWebAddress.Refusal.self) {
            try await WebpageRunner().run(job, context: DownloadRunContext(destination: world.downloads, tools: world.tools))
        }
        #expect(server.seen.isEmpty)
    }

    @Test func aPDFFetchedOverHTTPIsSavedAsMarkdown() async throws {
        let world = try DownloadsWorld("e2e")
        let pdf = try DownloadsTestSupport.pdf(
            pages: [["Quarterly Report", "Revenue grew 12 percent."], ["Second page"]], title: "Quarterly Report")
        let server = try await LocalHTTPServer.start([
            "/report.pdf": .init(type: "application/pdf", body: pdf),
            "/fake.pdf": .init(type: "application/pdf", body: Data("<html>not a pdf</html>".utf8))
        ])

        let saved = try await WebpageSaver(destination: world.downloads)
            .save(server.url("/report.pdf"), saved: world.clock.now, timeZone: .gmt) { url in
                .pdf(try await WebpageExtractor.fetchPDF(url, configuration: Self.plain))
            }

        let text = try String(contentsOf: saved, encoding: .utf8)
        #expect(saved.lastPathComponent == "127.0.0.1 - Quarterly Report.md")
        #expect(text.contains("Revenue grew 12 percent."))
        #expect(text.contains("Second page"))
        await #expect(throws: WebpageExtractor.Failure.self) {
            try await WebpageExtractor.fetchPDF(server.url("/fake.pdf"), configuration: Self.plain)
        }
        await #expect(throws: WebpageExtractor.Failure.self) {
            try await WebpageExtractor.fetchPDF(server.url("/report.pdf"), configuration: Self.plain, limit: 64)
        }
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("aria2c")))
    func aria2cDownloadsARealFileBehindItsSecretAndLeavesNoProcess() async throws {
        let world = try DownloadsWorld("e2e")
        let body = Self.bytes(600_000, seed: 7)
        let server = try await LocalHTTPServer.start(["/disk.bin": .init(type: "application/octet-stream", body: body)])
        let state = world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: world.downloads, withIntermediateDirectories: true)

        let session = try await Aria2Session.start(
            tools: world.installedTools, downloads: world.downloads, state: state, extra: []
        ) { _, _ in ["127.0.0.1"] }
        let configuration = state.appending(path: "session.conf")
        let secret = try #require(
            String(contentsOf: configuration, encoding: .utf8).split(separator: "\n").first
        ).replacingOccurrences(of: "rpc-secret=", with: "")
        let running = try await DownloadsTestSupport.processes(matching: state.path)
        #expect(running.count == 1)
        #expect(running.allSatisfy { Self.isAria2c($0) && !$0.contains(secret) })
        #expect(secret.count == 64)
        let mode = try FileManager.default.attributesOfItem(atPath: configuration.path)[.posixPermissions] as? NSNumber
        #expect(mode?.intValue == 0o600)

        let gid = try await session.add(.magnet(server.url("/disk.bin").absoluteString), options: [:])
        var status = try await session.status(gid)
        while ["active", "waiting"].contains(status.status) {
            await Task.yield()
            status = try await session.status(gid)
        }
        #expect(status.status == "complete")
        #expect(try Data(contentsOf: world.downloads.appending(path: "disk.bin")) == body)

        await session.stop()
        #expect(!session.isAlive)
        #expect(try await DownloadsTestSupport.processes(matching: state.path).isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg", "aria2c")))
    func aCopiedLinkIsDownloadedByTheRealToolsAndSaidOnThePill() async throws {
        let world = try DownloadsWorld("e2e")
        let clip = try await Self.clip(in: world)
        let server = try await LocalHTTPServer.start(["/clip.mp4": .init(type: "video/mp4", body: clip)])
        world.enable(DownloadsAddon.switchID, DownloadsAddon.aria2SwitchID)
        let pill = RecordingPill()
        let module = DownloadsModule(
            context: world.context, environment: world.environment(tools: world.installedTools), pill: pill)
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module)

        world.clipboard = server.url("/clip.mp4").absoluteString
        module.perform(.video)
        let job = try #require(await DownloadsTestSupport.value { queue.jobs.first { $0.state.isFinished } })

        try #require(job.state == .done, "\(job.detail ?? "")")
        #expect(job.title == "clip")
        let saved = world.downloads.appending(path: "clip [clip].mp4")
        #expect(await pill.nextResult() == .init(text: "Saved clip [clip].mp4", tone: .success, files: [saved.path]))
        #expect(try Data(contentsOf: saved).count > 1000)
        #expect(server.seen.contains("GET /clip.mp4"))
        #expect(try await DownloadsTestSupport.processes(matching: "127.0.0.1:\(server.port)").isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg")))
    func cancellingMidDownloadLeavesNoProcessBehind() async throws {
        let world = try DownloadsWorld("e2e")
        let server = try await LocalHTTPServer.start(["/slow.mp4": .init(type: "video/mp4", trickles: true)])
        let marker = "127.0.0.1:\(server.port)"
        world.enable(DownloadsAddon.switchID)
        let pill = RecordingPill()
        let module = DownloadsModule(
            context: world.context, environment: world.environment(tools: world.installedTools), pill: pill)
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module)

        world.clipboard = server.url("/slow.mp4").absoluteString
        module.perform(.video)
        let line = try #require(await pill.nextProgress { $0.percent != nil })
        let running = Self.pids(try await DownloadsTestSupport.processes(matching: marker))
        #expect(!running.isEmpty)

        module.cancel(line.target)

        try #require(queue.jobs.map(\.state) == [.cancelled])
        for pid in running { await DownloadsTestSupport.exit(of: pid) }
        #expect(try await DownloadsTestSupport.processes(matching: marker).isEmpty)
        #expect(await pill.nextResult() == .init(text: "Cancelled", tone: .neutral))
        let left = (try? FileManager.default.contentsOfDirectory(atPath: world.downloads.path)) ?? []
        #expect(!left.contains { $0.hasSuffix(".mp4") })
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg", "aria2c")))
    func cancellingAFastDownloadEndsTheAria2cItStarted() async throws {
        let world = try DownloadsWorld("e2e")
        let server = try await LocalHTTPServer.start(["/slow.mp4": .init(type: "video/mp4", trickles: true)])
        let marker = "127.0.0.1:\(server.port)"
        world.enable(DownloadsAddon.switchID, DownloadsAddon.aria2SwitchID)
        let module = DownloadsModule(
            context: world.context, environment: world.environment(tools: world.installedTools), pill: RecordingPill())
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module)

        world.clipboard = server.url("/slow.mp4").absoluteString
        module.perform(.video)
        var running: [String] = []
        for await request in server.incoming where request == "GET /slow.mp4" {
            running = try await DownloadsTestSupport.processes(matching: marker)
            if running.contains(where: Self.isAria2c) { break }
        }
        #expect(running.count >= 2)

        module.perform(DownloadsModule.QueueCommand.cancelAll)

        try #require(queue.jobs.map(\.state) == [.cancelled])
        for pid in Self.pids(running) { await DownloadsTestSupport.exit(of: pid) }
        #expect(try await DownloadsTestSupport.processes(matching: marker).isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg")))
    func aMediaLinkIsDistilledIntoATranscriptAndANote() async throws {
        var services = TinykastServices()
        services.transcribe = { _ in "Spoken words from the tape." }
        let world = try DownloadsWorld("e2e", services: services)
        let tone = try await Self.media("talk.mp3", in: world, ["-f", "lavfi", "-i", "sine=frequency=440:duration=1"])
        let server = try await LocalHTTPServer.start(["/talk.mp3": .init(type: "audio/mpeg", body: tone)])
        let notes = world.scratch.url.appending(path: "Notes", directoryHint: .isDirectory)
        world.defaults.set(notes.path, forKey: DistillNotes.folderKey)
        world.enable(DownloadsAddon.switchID, DownloadsAddon.distillSwitchID)
        let module = DownloadsModule(
            context: world.context, environment: world.environment(tools: world.installedTools), pill: RecordingPill())
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module, .distill)

        world.clipboard = server.url("/talk.mp3").absoluteString
        module.perform(.addDistill)
        #expect(queue.jobs.map(\.state) == [.held])
        #expect(server.seen.isEmpty)
        module.perform(.runDistill)
        let job = try #require(await DownloadsTestSupport.value { queue.jobs.first { $0.state.isFinished } })

        try #require(job.state == .done, "\(job.detail ?? "")")
        let transcript = try String(contentsOf: URL(filePath: try #require(job.output)), encoding: .utf8)
        #expect(transcript == "Spoken words from the tape.\n")
        #expect(job.output?.hasPrefix(DownloadsFolders.distill(in: world.downloads).path) == true)
        let note = try #require(try FileManager.default.contentsOfDirectory(atPath: notes.path).first)
        let text = try String(contentsOf: notes.appending(path: note), encoding: .utf8)
        #expect(text.contains("source: \"\(server.url("/talk.mp3").absoluteString)\""))
        #expect(text.hasSuffix("\nSpoken words from the tape.\n"))
        #expect(try await DownloadsTestSupport.processes(matching: "127.0.0.1:\(server.port)").isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg")))
    func withoutADictationModelAMediaLinkWaitsInsteadOfFailing() async throws {
        let world = try DownloadsWorld("e2e")
        let tone = try await Self.media("talk.mp3", in: world, ["-f", "lavfi", "-i", "sine=frequency=440:duration=1"])
        let server = try await LocalHTTPServer.start(["/talk.mp3": .init(type: "audio/mpeg", body: tone)])
        world.enable(DownloadsAddon.switchID, DownloadsAddon.distillSwitchID)
        let module = DownloadsModule(
            context: world.context, environment: world.environment(tools: world.installedTools), pill: RecordingPill())
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module, .distill)

        world.clipboard = server.url("/talk.mp3").absoluteString
        module.perform(.addDistill)
        module.perform(.runDistill)
        let held = try #require(await DownloadsTestSupport.value { queue.jobs.first { $0.state == .held && $0.detail != nil } })

        #expect(held.detail?.hasPrefix("No Dictation model is installed.") == true)
        #expect(!FileManager.default.fileExists(atPath: DownloadsFolders.distill(in: world.downloads).path))
    }
}
