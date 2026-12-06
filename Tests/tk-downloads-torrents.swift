import Foundation
import Synchronization
import Testing

@testable import Tinycast

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DownloadsTorrentTests {
    private final class FakeSession: TorrentSession {
        struct State {
            var alive = true
            var added: [TorrentSource] = []
            var options: [[String: String]] = []
            var statuses: [String: TorrentStatus] = [:]
            var stops = 0
        }

        let state = Mutex(State())

        var isAlive: Bool { state.withLock { $0.alive } }

        func add(_ source: TorrentSource, options: [String: String]) async throws -> String {
            state.withLock {
                $0.added.append(source)
                $0.options.append(options)
                return "gid\($0.added.count)"
            }
        }

        func status(_ gid: String) async throws -> TorrentStatus {
            guard let status = state.withLock({ $0.statuses[gid] }) else { throw Aria2Failure(message: "gone") }
            return status
        }

        func remove(_ gid: String) async {}

        func stop() async {
            state.withLock {
                $0.stops += 1
                $0.alive = false
            }
        }
    }

    /// The engine a manager would start, and everything it asked the Mac for.
    @MainActor
    private final class Engine {
        let session = FakeSession()
        let waits = ControlledWaits()
        var starts: [[String]] = []
        var folders: [URL] = []
        var saved: [[TorrentInput]] = []
        var loaded: [TorrentInput] = []
        var halts = 0

        func environment(downloads: URL) -> TorrentManager.Environment {
            var environment = TorrentManager.Environment(downloads: { downloads })
            environment.startSession = { [self] folder, extra in
                folders.append(folder)
                starts.append(extra)
                return session
            }
            environment.read = { try await TorrentFileReader.read($0) }
            environment.sleep = { [waits] in try await waits.suspend(for: $0) }
            environment.load = { [self] in loaded }
            environment.save = { [self] in saved.append($0) }
            environment.halt = { [self] in halts += 1 }
            return environment
        }
    }

    @MainActor
    private final class OpenProbeModule: TinykastModule {
        let context: TinykastContext
        var opened: [URL] = []
        var accepts = true

        init(_ context: TinykastContext) { self.context = context }

        func start() {
            context.handleOpenURL { [weak self] url in
                self?.opened.append(url)
                return self?.accepts ?? false
            }
        }

        func stop() {}
    }

    private enum OpenProbeAddon: TinykastAddon {
        static let title = "Probe"
        static let switches = [TinykastSwitch(id: "openprobe.main", title: "Probe Links")]

        static func switchID(opening url: URL) -> String? { url.scheme == "magnet" ? "openprobe.main" : nil }
        static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { OpenProbeModule(context) }
    }

    @MainActor
    private final class LaunchServices {
        var current: [TorrentDefaultKind: String] = [.magnet: "com.example.other", .file: "com.example.other"]
        var changes: [String] = []
        var hasAria2c = true

        var system: TorrentDefaultHandler.System {
            .init(
                own: "app.example.own",
                holder: { [self] in .init(current: current[$0], candidates: ["com.example.other", "app.example.own"]) },
                setDefault: { [self] app, kind in
                    current[kind] = app
                    changes.append("\(kind.rawValue)=\(app)")
                    return nil
                },
                hasAria2c: { [self] in hasAria2c }, name: { $0 })
        }
    }

    private static let hash = String(repeating: "ab", count: 20)
    private static let magnet = "magnet:?xt=urn:btih:\(hash)&dn=Disk+Image"
    private static let metainfo = Data("d4:infod6:lengthi1e4:name4:diskee".utf8)
    private static let proxy = Aria2Arguments.Proxy(port: 6812, username: "engine", password: "pr0xy-token")
    private static let wifi = BondingInterface(bsdName: "en0", isWiFi: true, port: "Wi-Fi", ipv4: ["198.51.100.20"])
    private static let iPhone = BondingInterface(
        bsdName: "en7", isWiFi: false, port: "iPhone USB", ipv4: ["203.0.113.2"])

    private let world: DownloadsWorld
    private let engine = Engine()
    private let pill = RecordingPill()

    init() throws {
        world = try DownloadsWorld("torrents")
    }

    private func module(interfaces: [BondingInterface] = []) -> DownloadsModule {
        DownloadsModule(
            context: world.context,
            environment: world.environment(
                torrents: engine.environment(downloads: world.downloads), interfaces: interfaces),
            pill: pill)
    }

    private func permissions(_ url: URL) throws -> Int? {
        (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)?.intValue
    }

    @Test func theRPCSecretStaysOutOfTheCommandLine() {
        let arguments = Aria2Arguments(
            port: 6811, secret: "s3cret-token", stateDirectory: URL(filePath: "/tmp/state"),
            downloads: URL(filePath: "/tmp/dl"), parent: 42, proxy: Self.proxy,
            extra: ["--multiple-interface=en0,en7"])
        let inherited = ["PATH": "/usr/bin", "no_proxy": "127.0.0.1", "HTTPS_PROXY": "http://proxy.example:3128"]

        #expect(!arguments.arguments.joined(separator: " ").contains("s3cret-token"))
        #expect(!arguments.arguments.joined(separator: " ").contains("pr0xy-token"))
        #expect(arguments.configurationText == """
            rpc-secret=s3cret-token
            all-proxy=http://127.0.0.1:6812
            all-proxy-user=engine
            all-proxy-passwd=pr0xy-token
            proxy-method=tunnel

            """)
        #expect(Aria2Arguments.environment(inherited) == ["PATH": "/usr/bin"])
        for flag in [
            "--conf-path=/tmp/state/session.conf", "--rpc-listen-port=6811", "--rpc-listen-all=false",
            "--rpc-allow-origin-all=false", "--stop-with-process=42", "--dir=/tmp/dl", "--allow-overwrite=false"
        ] {
            #expect(arguments.arguments.contains(flag))
        }
        #expect(arguments.arguments.last == "--multiple-interface=en0,en7")
        #expect(Aria2Arguments.options(keepSharing: false) == ["seed-time": "0"])
        #expect(Aria2Arguments.options(keepSharing: true) == ["seed-ratio": "1.0"])
    }

    @Test func aMagnetHashAndATorrentFolderTakeASCIIHexOnly() {
        #expect(TorrentMagnet("magnet:?xt=urn:btih:\(String(repeating: "ａ", count: 40))") == nil)
        let downloads = URL(filePath: "/tmp/dl", directoryHint: .isDirectory)
        let folder = Aria2Arguments.folder(in: downloads, infoHash: "../ａb/cd0123456789")
        #expect(folder.path == "/tmp/dl/Torrent bcd01234")
    }

    @Test func theSecretFileIsReadableOnlyByItsOwner() throws {
        let state = world.scratch.url.appending(path: "Torrents", directoryHint: .isDirectory)
        let arguments = Aria2Arguments(
            port: 6811, secret: "s3cret-token", stateDirectory: state, downloads: world.downloads, parent: 42,
            proxy: Self.proxy)
        try FileManager.default.createDirectory(
            at: state, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(
            atPath: arguments.configuration.path, contents: Data("rpc-secret=old\n".utf8),
            attributes: [.posixPermissions: 0o644])

        try Aria2Session.writeSecret(arguments)

        #expect(try permissions(arguments.configuration) == 0o600)
        #expect(try permissions(state) == 0o700)
        #expect(try String(contentsOf: arguments.configuration, encoding: .utf8) == arguments.configurationText)
    }

    @Test func aLinkOrFileOpenedWithTheAppBelongsToTheTorrentsSwitch() throws {
        let magnet = try #require(URL(string: Self.magnet))

        #expect(DownloadsAddon.switchID(opening: magnet) == DownloadsModule.torrentsSwitchID)
        #expect(DownloadsAddon.switchID(opening: URL(filePath: "/tmp/Disk.TORRENT")) == DownloadsModule.torrentsSwitchID)
        #expect(DownloadsAddon.switchID(opening: URL(filePath: "/tmp/notes.txt")) == nil)
        #expect(DownloadsAddon.switchID(opening: try #require(URL(string: "https://example.com/a.torrent"))) == nil)
        #expect(DownloadsAddon.switchID(opening: try #require(URL(string: "tinykast://run/show-downloads"))) == nil)
    }

    @Test func theAppDeclaresMagnetLinksAndTorrentFilesWithoutClaimingThem() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let schemes = (info["CFBundleURLTypes"] as? [[String: Any]] ?? [])
            .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
        let documents = info["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        let imported = info["UTImportedTypeDeclarations"] as? [[String: Any]] ?? []

        #expect(schemes.contains("magnet"))
        let torrent = try #require(
            documents.first { ($0["LSItemContentTypes"] as? [String])?.contains("org.bittorrent.torrent") == true })
        #expect(torrent["LSHandlerRank"] as? String == "Alternate")
        let tags = imported.first { $0["UTTypeIdentifier"] as? String == "org.bittorrent.torrent" }?[
            "UTTypeTagSpecification"] as? [String: Any]
        #expect(tags?["public.filename-extension"] as? [String] == ["torrent"])
    }

    @Test func anOpenedMagnetLinkSaysTorrentsIsOffWhileTheSwitchIsOff() throws {
        let host = TinykastHost(addons: [DownloadsAddon.self], defaults: world.defaults, feedback: world.replies)
        host.start()
        defer { host.stop() }

        #expect(host.open(try #require(URL(string: Self.magnet)), scheme: "tinykast"))
        #expect(host.open(URL(filePath: "/tmp/disk.torrent"), scheme: "tinykast"))
        #expect(!host.open(try #require(URL(string: "https://example.com/a.torrent")), scheme: "tinykast"))

        #expect(world.feedback.shown == ["Torrents is off", "Torrents is off"])
        #expect(world.feedback.confirms.isEmpty)
        #expect(host.slots[0].context.module == nil)
    }

    @Test func theHostHandsAnOpenedLinkToTheAddonWhoseSwitchIsOn() throws {
        let host = TinykastHost(addons: [OpenProbeAddon.self], defaults: world.defaults, feedback: world.replies)
        let magnet = try #require(URL(string: Self.magnet))
        host.start()
        defer { host.stop() }

        #expect(host.open(magnet, scheme: "tinykast"))
        #expect(world.feedback.shown == ["Probe Links is off"])

        host.switchStore.set("openprobe.main", on: true)
        #expect(host.open(magnet, scheme: "tinykast"))
        #expect(host.slots[0].context.module(OpenProbeModule.self)?.opened == [magnet])
        #expect(world.feedback.shown == ["Probe Links is off"])
    }

    @Test func anOpenedMagnetLinkStartsNothingUntilTheUserAgrees() async throws {
        world.enable(DownloadsModule.switchID, DownloadsModule.torrentsSwitchID)
        let module = module()
        let magnet = try #require(URL(string: Self.magnet))
        module.start()
        defer { module.stop() }

        world.feedback.answer = false
        #expect(module.open(magnet))
        await world.feedback.asked("Download this torrent?")
        #expect(!module.open(try #require(URL(string: "https://example.com/page"))))

        world.feedback.answer = true
        #expect(module.open(magnet))
        _ = await DownloadsTestSupport.value { module.torrents.jobs.first { $0.gid != nil } }

        #expect(world.feedback.confirms == ["Download this torrent?", "Download this torrent?"])
        #expect(module.torrents.jobs.count == 1)
        #expect(engine.session.state.withLock { $0.added } == [.magnet(Self.magnet)])
    }

    @Test func torrentCommandsDoNothingWhileTheirSwitchIsOff() throws {
        world.enable(DownloadsModule.switchID)
        let module = module()
        module.start()
        defer { module.stop() }
        world.clipboard = Self.magnet

        module.perform(.clipboard)

        #expect(!module.open(try #require(URL(string: Self.magnet))))
        #expect(!module.torrents.isRunning)
        #expect(engine.starts.isEmpty)
        #expect(world.feedback.shown.isEmpty)
    }

    @Test func aMagnetStartsOneBondedEngineAndCancelDownloadsEndsIt() async throws {
        world.enable(DownloadsModule.switchID, DownloadsModule.torrentsSwitchID, DownloadsModule.bondingSwitchID)
        let module = module(interfaces: [Self.wifi, Self.iPhone])
        module.start()
        defer { module.stop() }
        #expect(module.torrents.isRunning)
        #expect(engine.starts.isEmpty)

        world.clipboard = "see \n\(Self.magnet)\n\(Self.magnet)"
        module.perform(.clipboard)
        let job = try #require(await DownloadsTestSupport.value { module.torrents.jobs.first { $0.gid != nil } })
        #expect(job.name == "Disk Image")
        #expect(engine.starts == [["--multiple-interface=en0,en7"]])
        #expect(engine.session.state.withLock { $0.options } == [[
            "seed-time": "0", "dir": world.downloads.appending(path: "Torrent \(job.infoHash.prefix(8))").path
        ]])
        #expect(engine.saved == [[.magnet(Self.magnet)]])

        engine.session.state.withLock {
            $0.statuses["gid1"] = TorrentStatus(status: "active", completed: 50, total: 100, speed: 10, connections: 3)
        }
        await module.torrents.poll()
        let line = try #require(await pill.nextProgress { $0.percent == 50 })
        #expect(line.bonded)
        #expect(line.target == .torrents)

        module.perform(DownloadsModule.QueueCommand.cancelAll)
        try #require(module.torrents.jobs.map(\.state) == [.cancelled])
        await module.torrents.stopping?.value
        #expect(engine.session.state.withLock { $0.stops } == 1)
        #expect(engine.saved.last == [])
        #expect(await pill.nextResult() == .init(text: "Cancelled", tone: .neutral))
    }

    @Test func aFinishedTorrentIsSaidOnceAndTheEngineGoes() async throws {
        world.enable(DownloadsModule.switchID, DownloadsModule.torrentsSwitchID)
        let module = module()
        module.start()
        defer { module.stop() }
        world.clipboard = Self.magnet
        module.perform(.clipboard)
        _ = await DownloadsTestSupport.value { module.torrents.jobs.first { $0.gid != nil } }
        #expect(engine.starts == [[]])
        let file = world.downloads.appending(path: "Disk Image.iso").path

        engine.session.state.withLock {
            $0.statuses["gid1"] = TorrentStatus(
                status: "complete", completed: 100, total: 100, files: [file, "/etc/passwd"], name: "Disk Image")
        }
        await module.torrents.poll()

        #expect(module.torrents.jobs.map(\.state) == [.finished])
        #expect(await pill.nextResult() == .init(text: "Saved Disk Image", tone: .success, files: [file]))
        await module.torrents.stopping?.value
        #expect(engine.session.state.withLock { $0.stops } == 1)
    }

    @Test func whatWasActiveAtQuitResumesAtTheNextStart() async throws {
        engine.loaded = [.magnet(Self.magnet)]
        let manager = TorrentManager(
            environment: engine.environment(downloads: world.downloads), now: { [clock = world.clock] in clock.now },
            keepSharing: { false })

        manager.start()
        _ = await DownloadsTestSupport.value { manager.jobs.first { $0.gid != nil } }
        #expect(engine.session.state.withLock { $0.added } == [.magnet(Self.magnet)])

        manager.stop(immediately: true)

        #expect(engine.halts == 1)
        #expect(engine.saved.isEmpty)
        #expect(manager.jobs.map(\.state) == [.cancelled])
        await manager.stopping?.value
        #expect(engine.session.state.withLock { $0.stops } == 1)
        #expect(await manager.submit([.magnet(Self.magnet)]) == .notRunning)
    }

    @Test func aTorrentFileIsReadUnderItsSizeCapAndChecked() async throws {
        let file = world.scratch.url.appending(path: "disk.torrent")
        try Self.metainfo.write(to: file)
        let junk = world.scratch.url.appending(path: "junk.torrent")
        try Data("not a torrent".utf8).write(to: junk)
        let manager = TorrentManager(
            environment: engine.environment(downloads: world.downloads), now: { [clock = world.clock] in clock.now },
            keepSharing: { true })
        manager.start()

        #expect(await manager.submit([.file(junk), .magnet("magnet:?xt=urn:btih:short")]) == .nothingUsable)
        #expect(await manager.submit([.file(file), .file(file)]) == .queued)

        #expect(manager.jobs.map(\.name) == ["disk", "disk"])
        #expect(manager.jobs[1].state == .failed("This torrent is already running."))
        #expect(engine.session.state.withLock { $0.added } == [.torrent(Self.metainfo)])
        #expect(engine.session.state.withLock { $0.options } == [[
            "seed-ratio": "1.0", "dir": world.downloads.appending(path: "Torrent \(manager.jobs[0].infoHash.prefix(8))").path
        ]])
        manager.stop()
    }

    @Test func aTorrentLinkToAPrivateAddressIsNeverFetched() async throws {
        let server = try await LocalHTTPServer.start([
            "/disk.torrent": .init(type: "application/x-bittorrent", body: Self.metainfo)
        ])

        for url in [server.url("/disk.torrent"), try #require(URL(string: "http://localhost/disk.torrent"))] {
            await #expect(throws: PublicWebAddress.Refusal.self) { try await TorrentFileReader.read(.remote(url)) }
        }

        #expect(server.seen.isEmpty)
    }

    @Test func theDefaultTorrentAppIsTakenWithTheSwitchAndGivenBackWithIt() async {
        let services = LaunchServices()
        let handler = TorrentDefaultHandler(defaults: world.defaults, system: services.system, report: { _ in })

        handler.follow(enabled: true)
        await handler.change?.value
        #expect(services.changes == ["magnet=app.example.own", "file=app.example.own"])

        handler.follow(enabled: false)
        await handler.change?.value
        #expect(services.changes.suffix(2) == ["magnet=com.example.other", "file=com.example.other"])
        #expect(world.defaults.object(forKey: TorrentDefaultHandler.recordKey) == nil)
    }

    @Test func withoutAria2cTheDefaultTorrentAppIsLeftAlone() async {
        let services = LaunchServices()
        services.hasAria2c = false
        let handler = TorrentDefaultHandler(defaults: world.defaults, system: services.system, report: { _ in })

        handler.follow(enabled: true)
        await handler.change?.value

        #expect(services.changes.isEmpty)
        #expect(world.defaults.object(forKey: TorrentDefaultHandler.recordKey) == nil)
    }

    @Test func aTorrentsWebAddressesNeverReachTheEngine() async throws {
        let seed = "http://\(DownloadsTestSupport.ipv4(192, 168, 1, 1))/disk"
        let entry = "\(seed.utf8.count):\(seed)"
        let seeded = Data("d9:httpseedsl\(entry)e4:infod6:lengthi1e4:name4:diske8:url-listl\(entry)ee".utf8)
        let file = world.scratch.url.appending(path: "seeded.torrent")
        try seeded.write(to: file)
        let tracker = "tr=udp://tracker.example:6969"
        let manager = TorrentManager(
            environment: engine.environment(downloads: world.downloads), now: { [clock = world.clock] in clock.now },
            keepSharing: { false })
        manager.start()

        let link = "\(Self.magnet)&ws=\(seed)&XS=\(seed).torrent&as.1=\(seed)&\(tracker)"
        #expect(await manager.submit([.file(file), .magnet(link)]) == .queued)

        #expect(TorrentMetainfo(data: seeded)?.infoHash == TorrentMetainfo(data: Self.metainfo)?.infoHash)
        #expect(engine.session.state.withLock { $0.added } == [
            .torrent(Self.metainfo), .magnet("\(Self.magnet)&\(tracker)")
        ])
        manager.stop()
    }

    /// What the engine is handed for `inputs`, by a manager that takes them and stops.
    private func handed(_ inputs: [TorrentInput]) async -> [TorrentSource] {
        let manager = TorrentManager(
            environment: engine.environment(downloads: world.downloads), now: { [clock = world.clock] in clock.now },
            keepSharing: { false })
        manager.start()
        await manager.submit(inputs)
        manager.stop()
        return engine.session.state.withLock { $0.added }
    }

    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }

    @Test func aTorrentFilesPrivateTrackersNeverReachTheEngine() async throws {
        func entry(_ text: String) -> String { "\(text.utf8.count):\(text)" }
        func list(_ tiers: [[String]]) -> String {
            "13:announce-listl" + tiers.map { "l" + $0.map(entry).joined() + "e" }.joined() + "e"
        }
        let web = "http://tracker.example:6969/announce"
        let udp = "udp://tracker.example:1337/announce"
        let lan = DownloadsTestSupport.ipv4(192, 168, 1, 1)
        let tiers = [
            [web, "http://\(lan)/announce"], ["http://[::1]:6969/announce", "https://localhost/announce"],
            [udp, "http://[fd00::1]/announce", "udp://\(DownloadsTestSupport.ipv4(10, 0, 0, 5)):6969"]
        ]
        let info = "4:infod6:lengthi1e4:name4:diske"
        let mixed = Data("d8:announce\(entry("http://127.0.0.1:8080/announce"))\(list(tiers))\(info)e".utf8)
        let closed = Data("d8:announce\(entry(web))\(list([["http://\(lan):6969/a"], ["ftp://tracker.example/a"]]))\(info)e".utf8)
        let files = ["mixed", "closed"].map { world.scratch.url.appending(path: "\($0).torrent") }
        try mixed.write(to: files[0])
        try closed.write(to: files[1])

        #expect(await handed([.file(files[0])]) == [.torrent(Data("d\(list([[web], [udp]]))\(info)e".utf8))])
        #expect(await handed([.file(files[1])]).last == .torrent(Data("d8:announce\(entry(web))\(info)e".utf8)))
        for crafted in [mixed, closed] {
            #expect(TorrentMetainfo(data: crafted)?.infoHash == TorrentMetainfo(data: Self.metainfo)?.infoHash)
        }
    }

    @Test(arguments: [
        "http://127.0.0.1:6969/announce", "http://localhost/announce", "https://[::1]/announce",
        "http://[::ffff:127.0.0.1]/announce", "http://[fe80::1]/announce", "http://[fd00::1]:8080/announce",
        "http://169.254.169.254/latest", "udp://127.0.0.1:6969", "udp://[::1]:6969/announce",
        "http://\(DownloadsTestSupport.ipv4(10, 0, 0, 5)):6969/announce",
        "http://\(DownloadsTestSupport.ipv4(172, 16, 0, 1))/announce",
        "https://\(DownloadsTestSupport.ipv4(192, 168, 1, 1)):1337/announce",
        "http://\(DownloadsTestSupport.ipv4(100, 64, 0, 1))/announce",
        "udp://\(DownloadsTestSupport.ipv4(192, 168, 1, 1)):6969/announce",
        "http://2130706433/announce", "http://0x7f.0.0.1/announce", "http://0177.0.0.1/announce",
        "http://printer.local/announce", "http://intranet/announce", "http://user:pass\u{40}tracker.example/announce",
        "http://tracker.example\u{40}127.0.0.1/announce", "http://127.0.0.1\\.tracker.example/announce",
        "http://tracker.example:0/announce", "http://tracker.example:65536/announce", "http://tracker.example:/announce",
        "ftp://tracker.example/announce", "ws://tracker.example/announce", "tracker.example:6969",
        " http://tracker.example/announce", "http:/tracker.example/announce", ""
    ])
    func aTrackerAtAPrivateOrOddAddressNeverReachesTheEngine(_ tracker: String) async {
        let value = Self.encoded(tracker)
        let link = "\(Self.magnet)&tr=\(value)&tr.1=\(value)&TR=\(value)&%74r=\(value)"

        #expect(await handed([.magnet(link)]) == [.magnet(Self.magnet)])
    }

    @Test func aMagnetLinkKeepsItsPublicTrackersOnAnyPort() async {
        let lan = DownloadsTestSupport.ipv4(192, 168, 1, 1)
        let open = [
            "tr=http://tracker.example:6969/announce", "tr=udp%3A%2F%2Ftracker.example%3A1337",
            "tr.2=https://tracker.example:8080/announce?passkey=1", "tr=http://93.184.216.34:1337/announce",
            "tr=https://[2606:4700::1111]/announce"
        ]
        let closed = [
            "tr=http://127.0.0.1:8080/announce", "tr.1=http://\(lan)/announce",
            "tr=http%3A%2F%2F%5B%3A%3A1%5D%3A6969%2Fannounce", "TR=udp://localhost:6969", "tr=https://\(lan):6969/a"
        ]
        let link = ([Self.magnet] + zip(closed, open).flatMap { [$0, $1] }).joined(separator: "&")

        #expect(await handed([.magnet(link)]) == [.magnet(([Self.magnet] + open).joined(separator: "&"))])
    }

    @Test func aNewDownloadFolderServesTheNextTorrentSession() async throws {
        final class Folder { var url: URL; init(_ url: URL) { self.url = url } }
        let folder = Folder(world.downloads)
        var environment = world.environment(torrents: engine.environment(downloads: world.downloads))
        environment.downloads = { folder.url }
        world.enable(DownloadsModule.switchID, DownloadsModule.torrentsSwitchID)
        let module = DownloadsModule(context: world.context, environment: environment, pill: pill)
        module.start()
        defer { module.stop() }

        folder.url = world.scratch.url.appending(path: "Moved", directoryHint: .isDirectory)
        world.clipboard = Self.magnet
        module.perform(.clipboard)
        _ = await DownloadsTestSupport.value { module.torrents.jobs.first { $0.gid != nil } }
        let file = folder.url.appending(path: "Disk Image.iso").path
        engine.session.state.withLock {
            $0.statuses["gid1"] = TorrentStatus(
                status: "complete", completed: 100, total: 100, files: [file], name: "Disk Image")
        }
        await module.torrents.poll()

        #expect(module.torrents.downloads == folder.url)
        #expect(engine.folders == [folder.url])
        #expect(await pill.nextResult() == .init(text: "Saved Disk Image", tone: .success, files: [file]))
    }

    @Test func anEnabledAddonThatDeclinesALinkIsNotCalledOff() throws {
        let host = TinykastHost(addons: [OpenProbeAddon.self], defaults: world.defaults, feedback: world.replies)
        let magnet = try #require(URL(string: Self.magnet))
        host.start()
        defer { host.stop() }
        host.switchStore.set("openprobe.main", on: true)
        host.slots[0].context.module(OpenProbeModule.self)?.accepts = false

        #expect(host.open(magnet, scheme: "tinykast"))

        #expect(host.slots[0].context.module(OpenProbeModule.self)?.opened == [magnet])
        #expect(world.feedback.shown.isEmpty)
    }

    @Test func theDefaultAppCheckFindsAnAria2cOnlyTheLoginShellKnows() async throws {
        let elsewhere = try world.tool("aria2c", "exit 0")
        var tools = DownloadToolLookup(
            directories: [world.scratch.url.appending(path: "empty")], home: world.scratch.url, environment: [:])
        tools.locate = { $0 == "aria2c" ? elsewhere : nil }

        #expect(await TorrentDefaultHandler.System.live(tools: tools).hasAria2c())
    }
}
