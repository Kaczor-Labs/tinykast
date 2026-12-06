import Foundation
import Testing

@testable import Tinycast

/// The whole add-on on stubs: a stub Soloist whose WebSocket is a real loopback server, and a stub helper.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SpotifyModuleTests {
    private let scratch: SpotifyScratch
    private let surface = SpotifyFakeSurface()
    private let sleeps = SpotifySleeps()

    init() throws {
        scratch = try SpotifyScratch("module")
    }

    private func module(_ rig: TinykastTapRig, server: SoloistMockServer, key: String? = "soloist-test-key") throws
        -> SpotifyModule
    {
        let soloist = try scratch.soloistStub(webSocketPort: server.port)
        let engine = try scratch.engineStub()
        try scratch.writeInstall(binary: soloist, builtAt: 0)
        try SpotifyModelTests.searchJSON.write(to: scratch.url("search.json"))
        return SpotifyModule(
            rig.context,
            environment: SpotifyEnvironment(
                directory: scratch.url("spotify"), engine: { engine }, apiKey: { key }, verify: { _ in },
                sleep: { [sleeps] in try await sleeps.sleep($0) }, surface: surface, open: { _ in }))
    }

    private func settle(until done: @MainActor () -> Bool) async {
        while !done() { await Task.yield() }
    }

    @Test func theSwitchShipsOffAndAnOffSwitchBuildsNothing() throws {
        let defaults = try ScratchDefaults("spotify-off")
        let host = TinykastHost(addons: [SpotifyAddon.self], defaults: defaults.defaults)
        host.start()
        defer { host.stop() }

        #expect(SpotifyAddon.switches.map(\.defaultEnabled) == [false])
        #expect(host.slots.allSatisfy { $0.context.module == nil })
        #expect(host.launcherCommands.isEmpty)
        #expect(TinykastRegistry.addons.contains { $0 == SpotifyAddon.self })
    }

    @Test func turningOffLeavesNoProcessSocketOrRegistration() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState, SpotifyFixture.playbackState()])
        let rig = try TinykastTapRig("spotify-module", switches: SpotifyAddon.switches)
        let module = try module(rig, server: server)

        module.start()
        await settle { module.player.playback.item != nil }
        _ = try await module.catalog.isLoggedIn()
        let soloist = try #require(module.supervisor.processID)
        let grandchild = try await spotifyPID(scratch.written("soloist-grandchild"))
        let helper = try #require(module.engine.processID)
        #expect(surface.isRegistered)
        #expect(surface.shown?.title == "My Song")
        #expect(module.player.isConnected)
        #expect(rig.values.string(SpotifyAddon.statusKey).flatMap(SpotifyStatus.init(stored:))?.phase == .ready)

        module.stop()
        #expect(module.supervisor.processID == nil)
        #expect(module.engine.processID == nil)
        #expect(!module.player.isRunning)
        #expect(!module.player.isConnected)
        #expect(!surface.isRegistered)
        #expect(surface.shown == nil)
        #expect(kill(soloist, 0) == -1 && errno == ESRCH)
        #expect(kill(helper, 0) == -1 && errno == ESRCH)
        await spotifyProcessExited(grandchild)
        #expect(await server.events.next { $0 == .closed } == .closed)
        #expect(rig.values.string(SpotifyAddon.statusKey) == nil)
        #expect(surface.registrations == 1)
    }

    @Test func nothingIsRegisteredWithTheSystemUntilSomethingPlays() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState])
        let rig = try TinykastTapRig("spotify-idle", switches: SpotifyAddon.switches)
        let module = try module(rig, server: server)
        module.start()
        defer { module.stop() }

        await settle { module.player.playback.isLoggedIn }
        #expect(!surface.isRegistered)
        #expect(module.engine.processID == nil)

        server.send(SpotifyFixture.playbackState("Later"))
        await settle { self.surface.shown != nil }
        #expect(surface.shown?.title == "Later")
        #expect(surface.handler?(.pause) == true)
        #expect(await server.events.next { $0 == .text(SoloistCommand.pause.frame) } == .text(SoloistCommand.pause.frame))

        server.send(#"{"type":"auth_state","logged_in":false}"#)
        await settle { !self.surface.isRegistered }
        #expect(surface.shown == nil)
    }

    @Test func withoutAKeyTheCommandsSayWhatIsMissing() async throws {
        let server = try await SoloistMockServer()
        let rig = try TinykastTapRig("spotify-nokey", switches: SpotifyAddon.switches)
        let module = try module(rig, server: server, key: nil)
        module.start()
        defer { module.stop() }

        #expect(module.supervisor.phase == .failed(.needsKey))
        #expect(rig.values.string(SpotifyAddon.statusKey).flatMap(SpotifyStatus.init(stored:))?.phase == .needsKey)
        module.run(.playPause)
        #expect(rig.messages.count == 1)
        #expect(scratch.text("run-args") == nil)
        #expect(scratch.text("engine-args") == nil)
    }

    @Test func aNewKeyFromSettingsStartsSoloist() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState])
        let rig = try TinykastTapRig("spotify-newkey", switches: SpotifyAddon.switches)
        let key = SpotifyBox<String?>(nil)
        let soloist = try scratch.soloistStub(webSocketPort: server.port)
        let engine = try scratch.engineStub()
        try scratch.writeInstall(binary: soloist, builtAt: 0)
        let module = SpotifyModule(
            rig.context,
            environment: SpotifyEnvironment(
                directory: scratch.url("spotify"), engine: { engine }, apiKey: { key.value }, verify: { _ in },
                sleep: { [sleeps] in try await sleeps.sleep($0) }, surface: surface, open: { _ in }))
        module.start()
        defer { module.stop() }
        #expect(module.supervisor.phase == .failed(.needsKey))

        key.value = "soloist-test-key"
        rig.values.set(UUID().uuidString, for: SpotifyAddon.keyRevisionKey)
        await settle { module.player.playback.isLoggedIn }
        #expect(scratch.text("setup-stdin") == "soloist-test-key")
    }

    @Test func aSearchLinkPlaysTheChosenResultOnTheSoloistDevice() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState])
        let rig = try TinykastTapRig("spotify-search", switches: SpotifyAddon.switches)
        var feedback = rig.context.feedback
        var offered: [String] = []
        feedback.choose = { _, options in
            offered = options
            return 0
        }
        let module = try module(rig, server: server)
        module.feedback = feedback
        module.start()
        defer { module.stop() }
        await settle { module.player.playback.isLoggedIn }

        await module.search("daft punk")
        #expect(offered.count == 4)
        #expect(offered.first == "One More Time — Daft Punk, Romanthony")
        let line = try #require((scratch.text("engine-requests") ?? "").split(separator: "\n").last)
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? NSDictionary)
        #expect(sent["path"] as? String == "/me/player/play")
        #expect(sent["query"] as? NSDictionary == ["device_id": "stub-device-1"])
        #expect(
            sent["body"] as? NSDictionary
                == ["context_uri": "spotify:album:a1", "offset": ["position": 0, "uri": "spotify:track:t1"]])
    }

    @Test func linksOutsideTheSpotifyCornerAreLeftAlone() async throws {
        let server = try await SoloistMockServer()
        let rig = try TinykastTapRig("spotify-links", switches: SpotifyAddon.switches)
        let module = try module(rig, server: server, key: nil)
        #expect(!module.open(try #require(URL(string: "tinykast://addons/other/thing"))))
        #expect(module.open(try #require(URL(string: "tinykast://addons/spotify/next"))))
        #expect(!module.open(try #require(URL(string: "tinykast://addons/spotify/unknown"))))
    }
}
