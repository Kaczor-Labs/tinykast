import Foundation
import Testing

@testable import Tinycast

/// The NDJSON bridge against a real child process: a stub by default, the real helper when one is named.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SpotifyEngineTests {
    nonisolated private static let realEngine = ProcessInfo.processInfo.environment["TINYKAST_SPOTIFY_ENGINE"]

    private let scratch: SpotifyScratch
    private let sleeps = SpotifySleeps()
    private let session: SpotifyEngineSession
    private let catalog: SpotifyEngineCatalog

    init() throws {
        let scratch = try SpotifyScratch("engine")
        self.scratch = scratch
        let stub = try scratch.engineStub()
        try SpotifyModelTests.searchJSON.write(to: scratch.url("search.json"))
        session = SpotifyEngineSession(
            executable: { stub }, arguments: SpotifyEngineSession.arguments(stateDirectory: scratch.url("state")))
        catalog = SpotifyEngineCatalog(session: session)
    }

    private var requests: [String] {
        (scratch.text("engine-requests") ?? "").split(separator: "\n").map(String.init)
    }

    @Test func nothingRunsUntilTheFirstRequest() async throws {
        #expect(!session.isRunning)
        #expect(scratch.text("engine-args") == nil)

        #expect(try await catalog.isLoggedIn())
        defer { session.stop() }
        #expect(session.isRunning)
        #expect(
            scratch.text("engine-args")
                == "session --idle-timeout 300 --device-name Tinykast --state-dir \(scratch.url("state").path)\n")
    }

    @Test func searchReturnsRows() async throws {
        defer { session.stop() }
        let items = try await catalog.search("daft punk", limit: 4)
        #expect(items.map(\.title) == ["One More Time", "Disc Two Song", "Discovery", "This Is Daft Punk"])
        #expect(requests.last?.contains(#""q":"daft punk""#) == true)
    }

    @Test func playAtAnOffsetNamesTheSoloistDeviceAndTheTrackIndex() async throws {
        defer { session.stop() }
        let target = SpotifyPlayTarget(contextURI: "spotify:playlist:p", offsetPosition: 12)
        let response = try await session.send(
            .request(SpotifyWebAPI.play(target, deviceID: "stub-device-1")), timeout: .seconds(5))
        struct Echo: Decodable {
            struct SkipTo: Decodable { let track_index: Int }
            let skip_to: SkipTo
        }
        #expect(try response.data(Echo.self).skip_to.track_index == 12)

        let line = try #require(requests.last)
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? NSDictionary)
        #expect(sent["query"] as? NSDictionary == ["device_id": "stub-device-1"])
        #expect(sent["body"] as? NSDictionary == ["context_uri": "spotify:playlist:p", "offset": ["position": 12]])

        try await catalog.play(SpotifyPlayTarget(uris: ["spotify:track:t"]), deviceID: nil)
        #expect(requests.last?.contains(#""query":{}"#) == true)
    }

    @Test func aRefusalKeepsItsReason() async throws {
        defer { session.stop() }
        await #expect(throws: SpotifyCatalogError.notPremium) { try await catalog.search("free", limit: 4) }
    }

    @Test func aRequestTheHelperNeverAnswersTimesOutAndIsCancelled() async throws {
        sleeps.immediate = 1
        let slow = SpotifyEngineSession(
            executable: { [scratch] in scratch.url("engine") }, arguments: [],
            sleep: { [sleeps] in try await sleeps.sleep($0) })
        defer { slow.stop() }
        await #expect(throws: SpotifyCatalogError.timedOut) {
            try await slow.send(.request(SpotifyWebAPI.search("hang", limit: 4)), timeout: .seconds(7))
        }
        #expect(sleeps.asked == [.seconds(7)])
        #expect(slow.pendingCount == 0)
        #expect(try await slow.send(.status, timeout: .seconds(5)).status == 200)
        #expect(requests.contains { $0.contains(#""command":"cancel_request""#) && $0.contains(#""request_id":1"#) })
    }

    @Test func malformedOutputFailsTheRequestAndTheNextOneStartsAfresh() async throws {
        defer { session.stop() }
        _ = try await catalog.isLoggedIn()
        let first = try #require(session.processID)
        await #expect(throws: SpotifyCatalogError.malformed) { try await catalog.search("garbage", limit: 4) }
        await spotifyProcessExited(first)
        #expect(!session.isRunning)

        #expect(try await catalog.isLoggedIn())
        #expect(session.processID != first)
    }

    @Test func anOverlongLineIsRefused() async throws {
        let tight = SpotifyEngineSession(executable: { [scratch] in scratch.url("engine") }, arguments: [], lineLimit: 64)
        defer { tight.stop() }
        await #expect(throws: SpotifyCatalogError.malformed) {
            try await tight.send(.request(SpotifyWebAPI.search("daft punk", limit: 4)), timeout: .seconds(5))
        }
    }

    @Test func aHelperThatExitsWhenIdleIsStartedAgainOnDemand() async throws {
        defer { session.stop() }
        _ = try await catalog.isLoggedIn()
        let first = try #require(session.processID)
        await #expect(throws: SpotifyCatalogError.exited) { try await catalog.search("exit", limit: 4) }
        #expect(!session.isRunning)
        #expect(session.processID == nil)

        #expect(try await catalog.isLoggedIn())
        #expect(try #require(session.processID) != first)
    }

    @Test func loginReportsThePairingCodeBeforeItFinishes() async throws {
        defer { session.stop() }
        var pairing: [String] = []
        try await catalog.logIn { url, code in pairing.append("\(url.absoluteString) \(code)") }
        #expect(pairing == ["https://spotify.com/pair ABCD"])
    }

    @Test func stoppingLeavesNoProcessBehind() async throws {
        _ = try await catalog.isLoggedIn()
        let helper = try #require(session.processID)
        let grandchild = try spotifyPID(scratch.text("engine-grandchild"))
        #expect(kill(grandchild, 0) == 0)

        session.stop()
        #expect(!session.isRunning)
        #expect(session.processID == nil)
        #expect(kill(helper, 0) == -1 && errno == ESRCH)
        await spotifyProcessExited(grandchild)
    }

    @Test func aCancelledRequestStopsWaiting() async throws {
        defer { session.stop() }
        _ = try await catalog.isLoggedIn()
        let search = Task { try await catalog.search("hang", limit: 4) }
        while session.pendingCount == 0 { await Task.yield() }
        search.cancel()
        await #expect(throws: CancellationError.self) { try await search.value }
        #expect(session.pendingCount == 0)
    }

    @Test func aMissingHelperIsReportedWithoutStartingAnything() async throws {
        let absent = SpotifyEngineSession(executable: { nil }, arguments: [])
        await #expect(throws: SpotifyCatalogError.helperMissing) { try await absent.send(.status, timeout: .seconds(1)) }
        #expect(!absent.isRunning)
    }

    @Test(.enabled(if: realEngine != nil, "Set TEST_RUNNER_TINYKAST_SPOTIFY_ENGINE to a built spotify-engine."))
    func theRealHelperAnswersAndExitsWhenIdle() async throws {
        let binary = URL(filePath: try #require(Self.realEngine))
        let version = try await ChildProcess(
            executable: binary, arguments: ["version"], environment: [:], limits: .init(deadline: .seconds(10))
        ).capture(limit: 65_536)
        #expect(version.status == 0)
        #expect(String(decoding: version.data, as: UTF8.self).contains("omarchy-spotify-backend"))

        let real = SpotifyEngineSession(
            executable: { binary },
            arguments: SpotifyEngineSession.arguments(stateDirectory: scratch.url("real-state"), idleTimeout: 1))
        defer { real.stop() }
        let response = try await real.send(.status, timeout: .seconds(10))
        struct Status: Decodable { let logged_in: Bool }
        #expect(response.status == 200)
        #expect(try response.data(Status.self).logged_in == false)

        let pid = try #require(real.processID)
        await spotifyProcessExited(pid)
        while real.isRunning { await Task.yield() }
        #expect(real.processID == nil)
        #expect(try await real.send(.status, timeout: .seconds(10)).status == 200)
        #expect(real.processID != pid)
    }
}
