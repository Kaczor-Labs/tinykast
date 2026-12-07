import CryptoKit
import Darwin
import Foundation
import Testing

@testable import Tinycast

/// The user's real aria2c and yt-dlp on a `.torrent`, a quit and a Wi-Fi and iPhone pair, over loopback only.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(2)))
struct DownloadsEngineE2ETests {
    /// Keeps a real engine off the network: no DHT, no local discovery, no peer exchange.
    private static let offline = ["--enable-dht=false", "--bt-enable-lpd=false", "--enable-peer-exchange=false"]
    private static let magnet = "magnet:?xt=urn:btih:\(String(repeating: "cd", count: 20))&dn=Nobody+Shares+This"
    /// Loopback under both names, so the real aria2c binds a real interface and still reaches the suite's server.
    private static let pair = [
        BondingInterface(bsdName: "lo0", isWiFi: true, port: "Wi-Fi", ipv4: ["198.51.100.20"]),
        BondingInterface(bsdName: "lo0", isWiFi: false, port: "iPhone USB", ipv4: ["203.0.113.2"])
    ]

    /// Lets a real engine reach the suite's own loopback server through the proxy it always uses.
    private static let loopback: PublicWebProxy.Resolve = { _, _ in ["127.0.0.1"] }

    /// A single-file `.torrent` whose only source is a web seed.
    private static func metainfo(name: String, body: Data, webSeed: URL, trackers: [String] = []) -> Data {
        let pieceLength = 262_144
        let pieces = stride(from: 0, to: body.count, by: pieceLength).reduce(into: Data()) { all, start in
            all.append(contentsOf: Insecure.SHA1.hash(data: body[start..<min(start + pieceLength, body.count)]))
        }
        let head = "d6:lengthi\(body.count)e4:name\(name.utf8.count):\(name)12:piece lengthi\(pieceLength)e"
        let seed = webSeed.absoluteString
        let entry = { (text: String) in "\(text.utf8.count):\(text)" }
        let announce = trackers.first.map {
            "8:announce\(entry($0))13:announce-listl\(trackers.map { "l\(entry($0))e" }.joined())e"
        } ?? ""
        return Data("d\(announce)4:info\(head)6:pieces\(pieces.count):".utf8) + pieces
            + Data("e8:url-list\(seed.utf8.count):\(seed)e".utf8)
    }

    private static func manager(_ world: DownloadsWorld, state: URL) throws -> TorrentManager {
        try FileManager.default.createDirectory(at: world.downloads, withIntermediateDirectories: true)
        var environment = TorrentManager.Environment.live(
            downloads: { [downloads = world.downloads] in downloads }, state: state, tools: world.installedTools,
            resolve: loopback)
        environment.extraArguments = { offline }
        environment.keepsWebSeeds = true
        environment.sleep = { _ in await Task.yield() }
        return TorrentManager(environment: environment, now: { [clock = world.clock] in clock.now }, keepSharing: { false })
    }

    private static func saved(in state: URL) throws -> [TorrentInput] {
        try JSONDecoder().decode([TorrentInput].self, from: Data(contentsOf: state.appending(path: "active.json")))
    }

    private func module(_ world: DownloadsWorld, pill: RecordingPill) -> DownloadsModule {
        world.enable(DownloadsAddon.switchID, DownloadsAddon.aria2SwitchID, DownloadsAddon.bondingSwitchID)
        return DownloadsModule(
            context: world.context,
            environment: world.environment(tools: world.installedTools, interfaces: Self.pair), pill: pill)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("aria2c")))
    func aTorrentFileIsDownloadedByTheRealAria2cAndTheEngineGoes() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let body = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) })
        let server = try await LocalHTTPServer.start(["/disk.bin": .init(type: "application/octet-stream", body: body)])
        let file = world.scratch.url.appending(path: "disk.torrent")
        try Self.metainfo(name: "disk.bin", body: body, webSeed: server.url("/disk.bin")).write(to: file)
        let state = world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory)
        let manager = try Self.manager(world, state: state)
        let mine = world.downloads.appending(path: "disk.bin")
        let myBytes = Data(repeating: 7, count: 900_000)
        try myBytes.write(to: mine)
        manager.start()

        #expect(await manager.submit([.file(file)]) == .queued)
        let job = try #require(await DownloadsTestSupport.value { manager.jobs.first { !$0.state.isActive } })

        try #require(job.state == .finished, "\(job.state)")
        let saved = try #require(job.files.first)
        #expect(job.name == "disk.bin")
        #expect(job.files.map(\.lastPathComponent) == ["disk.bin"])
        #expect(saved.deletingLastPathComponent().lastPathComponent == "Torrent \(job.infoHash.prefix(8))")
        #expect(try Data(contentsOf: mine) == myBytes)
        #expect(try Data(contentsOf: saved) == body)
        #expect(getxattr(saved.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
        #expect(server.seen.contains("GET /disk.bin"))
        await manager.stopping?.value
        #expect(try await DownloadsTestSupport.processes(matching: state.path).isEmpty)
        #expect(try Self.saved(in: state).isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("aria2c")))
    func aTrackerOnThisMacIsNeverAnnouncedToByTheRealAria2c() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) })
        let server = try await LocalHTTPServer.start([
            "/disk.bin": .init(type: "application/octet-stream", body: body),
            "/announce": .init(type: "text/plain", body: Data("d8:intervali1800e5:peers0:e".utf8))
        ])
        let tracker = server.url("/announce").absoluteString
        let file = world.scratch.url.appending(path: "disk.torrent")
        try Self.metainfo(
            name: "disk.bin", body: body, webSeed: server.url("/disk.bin"),
            trackers: [tracker, "http://localhost:\(server.port)/announce"]
        ).write(to: file)
        let manager = try Self.manager(
            world, state: world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory))
        manager.start()

        #expect(await manager.submit([.magnet("\(Self.magnet)&tr=\(tracker)"), .file(file)]) == .queued)
        let job = try #require(await DownloadsTestSupport.value { manager.jobs.first { !$0.state.isActive } })
        try #require(job.state == .finished, "\(job.state)")
        manager.cancelAll()
        await manager.stopping?.value

        #expect(server.seen.contains("GET /disk.bin"))
        #expect(!server.seen.contains("GET /announce"))
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("aria2c")))
    func theRealAria2cAnnouncesThroughTheGuardAndNeverFollowsARedirectItRefuses() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let target = try await LocalHTTPServer.start([:])
        let tracker = try await LocalHTTPServer.start([
            "/announce": .init(type: "text/plain", redirect: target.url("/admin"))
        ])
        let events = AsyncStream<String>.makeStream()
        let reached = Task { for await request in target.incoming { events.continuation.yield(request) } }
        defer { reached.cancel() }
        let tools = ToolLocator(home: world.scratch.url, environment: [
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "no_proxy": "127.0.0.1", "http_proxy": "http://127.0.0.1:9"
        ])
        try FileManager.default.createDirectory(at: world.downloads, withIntermediateDirectories: true)
        let session = try await Aria2Session.start(
            tools: tools, downloads: world.downloads,
            state: world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory), extra: Self.offline
        ) { [open = tracker.port] _, port in
            guard port == open else {
                events.continuation.yield("refused \(port)")
                throw PublicWebAddress.Refusal.privateAddress
            }
            return ["127.0.0.1"]
        }

        _ = try await session.add(
            .magnet("\(Self.magnet)&tr=\(tracker.url("/announce").absoluteString)"), options: [:])
        var first: String?
        for await event in events.stream {
            first = event
            break
        }
        await session.stop()

        #expect(first == "refused \(target.port)")
        #expect(tracker.seen.contains("GET /announce"))
        #expect(target.seen.isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("aria2c")))
    func aQuitEndsTheRealEngineAtOnceAndTheNextStartResumesItsTorrent() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let state = world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory)
        let first = try Self.manager(world, state: state)
        first.start()
        #expect(await first.submit([.magnet(Self.magnet)]) == .queued)
        let running = DownloadsE2ETests.pids(try await DownloadsTestSupport.processes(matching: state.path))
        try #require(running.count == 1)

        first.stop(immediately: true)

        for pid in running { await DownloadsTestSupport.exit(of: pid) }
        await first.stopping?.value
        #expect(try await DownloadsTestSupport.processes(matching: state.path).isEmpty)
        #expect(first.jobs.map(\.state) == [.cancelled])
        #expect(try Self.saved(in: state) == [.magnet(Self.magnet)])

        let second = try Self.manager(world, state: state)
        second.start()
        let resumed = try #require(await DownloadsTestSupport.value { second.jobs.first { $0.gid != nil } })
        #expect(resumed.input == .magnet(Self.magnet))
        #expect(try await DownloadsTestSupport.processes(matching: state.path).count == 1)

        second.cancelAll()

        #expect(second.jobs.map(\.state) == [.cancelled])
        await second.stopping?.value
        #expect(try await DownloadsTestSupport.processes(matching: state.path).isEmpty)
        #expect(try Self.saved(in: state).isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg", "aria2c")))
    func aBondedDownloadHandsTheRealAria2cBothInterfacesAndCancelEndsIt() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let server = try await LocalHTTPServer.start(["/slow.mp4": .init(type: "video/mp4", trickles: true)])
        let marker = "127.0.0.1:\(server.port)"
        let pill = RecordingPill()
        let module = module(world, pill: pill)
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module)

        world.clipboard = server.url("/slow.mp4").absoluteString
        module.perform(.video)
        var running: [String] = []
        for await request in server.incoming where request == "GET /slow.mp4" {
            running = try await DownloadsTestSupport.processes(matching: marker)
            if running.contains(where: DownloadsE2ETests.isAria2c) { break }
        }
        let engine = try #require(running.first(where: DownloadsE2ETests.isAria2c))
        #expect(engine.contains("--multiple-interface=lo0,lo0"))
        #expect(await pill.nextProgress { $0.bonded } != nil)

        module.perform(DownloadsModule.QueueCommand.cancelAll)

        try #require(queue.jobs.map(\.state) == [.cancelled])
        for pid in DownloadsE2ETests.pids(running) { await DownloadsTestSupport.exit(of: pid) }
        #expect(try await DownloadsTestSupport.processes(matching: marker).isEmpty)
    }

    @Test(.enabled(if: DownloadsTestSupport.installed("yt-dlp", "ffmpeg", "aria2c")))
    func aBondedDownloadIsSavedThroughTheRealAria2c() async throws {
        let world = try DownloadsWorld("e2e-engine")
        let clip = try await DownloadsE2ETests.clip(in: world)
        let server = try await LocalHTTPServer.start(["/clip.mp4": .init(type: "video/mp4", body: clip)])
        let pill = RecordingPill()
        let module = module(world, pill: pill)
        module.start()
        defer { module.stop(reason: .disabled) }
        let queue = try await world.queue(module)

        world.clipboard = server.url("/clip.mp4").absoluteString
        module.perform(.video)
        let job = try #require(await DownloadsTestSupport.value { queue.jobs.first { $0.state.isFinished } })

        try #require(job.state == .done, "\(job.detail ?? "")")
        #expect(pill.progress.contains { $0.bonded })
        #expect(try Data(contentsOf: world.downloads.appending(path: "clip [clip].mp4")).count > 1000)
        #expect(try await DownloadsTestSupport.processes(matching: "127.0.0.1:\(server.port)").isEmpty)
    }
}
