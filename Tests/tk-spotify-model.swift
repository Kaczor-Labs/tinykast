import Foundation
import Testing

@testable import Tinycast

struct SpotifyModelTests {
    private static func event(_ text: String) throws -> SoloistEvent { try #require(SoloistEvent.decode(text)) }

    private static func playing() throws -> SpotifyPlayback {
        var playback = SpotifyPlayback()
        playback.apply(try event(SpotifyFixture.authState), nowMS: 1_000_000)
        playback.apply(try event(SpotifyFixture.playbackState()), nowMS: 1_000_000)
        return playback
    }

    @Test func aSnapshotBecomesTheWholeState() throws {
        let playback = try Self.playing()
        #expect(playback.isLoggedIn)
        #expect(playback.status == .playing)
        #expect(playback.volume == 65)
        #expect(playback.deviceName == "Tinykast")
        #expect(
            playback.item
                == SpotifyPlayback.Item(
                    uri: "spotify:track:one", title: "My Song", artists: ["First", "Second"], album: "Album",
                    durationMS: 210_000))
        #expect(playback.positionMS(at: 1_002_000) == 47_000)
    }

    @Test func theFirstLoginAsksForTheFullState() throws {
        var playback = SpotifyPlayback()
        #expect(playback.apply(try Self.event(SpotifyFixture.authState), nowMS: 0))
        #expect(!playback.apply(try Self.event(SpotifyFixture.authState), nowMS: 0))
    }

    @Test func aLogoutForgetsWhatWasPlaying() throws {
        var playback = try Self.playing()
        playback.apply(try Self.event(#"{"type":"auth_state","logged_in":false}"#), nowMS: 1_000_000)
        #expect(playback == SpotifyPlayback())
    }

    @Test func pausingFreezesThePositionAndPlayingMovesItAgain() throws {
        var playback = try Self.playing()
        playback.apply(try Self.event(#"{"type":"playback_changed","status":"paused"}"#), nowMS: 1_010_000)
        #expect(playback.positionMS(at: 1_500_000) == 55_000)
        playback.apply(try Self.event(#"{"type":"playback_changed","status":"playing"}"#), nowMS: 2_000_000)
        #expect(playback.positionMS(at: 2_001_000) == 56_000)
    }

    @Test func thePositionNeverLeavesTheTrack() throws {
        let playback = try Self.playing()
        #expect(playback.positionMS(at: 9_000_000) == 210_000)
        #expect(playback.positionMS(at: 0) == 45_000)
    }

    @Test func granularEventsChangeOnlyTheirOwnField() throws {
        var playback = try Self.playing()
        playback.apply(try Self.event(#"{"type":"volume_changed","volume":42.4}"#), nowMS: 0)
        playback.apply(try Self.event(#"{"type":"track_changed","item":\#(SpotifyFixture.entity("Next"))}"#), nowMS: 0)
        playback.apply(
            try Self.event(#"{"type":"position_sync","position":{"position_ms":5,"timestamp_ms":10,"speed":0}}"#),
            nowMS: 0)
        playback.apply(try Self.event(#"{"type":"device_changed","is_active":false,"device_name":"Desk"}"#), nowMS: 0)
        playback.apply(try Self.event(#"{"type":"queue_changed","upcoming":[]}"#), nowMS: 0)
        #expect(playback.volume == 42)
        #expect(playback.item?.title == "Next")
        #expect(playback.anchor == SpotifyPlayback.Anchor(positionMS: 5, timestampMS: 10, speed: 0))
        #expect(!playback.isActive)
        #expect(playback.deviceName == "Desk")
        #expect(playback.status == .playing)
    }

    @Test(arguments: ["", "{", "[1,2]", #"{"status":"playing"}"#, #"{"type":7}"#])
    func aFrameThatIsNoEventIsRefused(_ text: String) {
        #expect(SoloistEvent.decode(text) == nil)
    }

    @Test func anOversizedFrameIsRefused() {
        let padding = String(repeating: "x", count: SoloistEvent.maximumBytes)
        #expect(SoloistEvent.decode(#"{"type":"error","message":"\#(padding)"}"#) == nil)
    }

    @Test func commandsAreSoloistFrames() throws {
        func object(_ command: SoloistCommand) throws -> NSDictionary {
            try #require(try JSONSerialization.jsonObject(with: Data(command.frame.utf8)) as? NSDictionary)
        }
        #expect(try object(.pause) == ["type": "command", "command": "pause"])
        #expect(try object(.play(uri: nil)) == ["type": "command", "command": "play"])
        #expect(
            try object(.play(uri: "spotify:album:abc")) == ["type": "command", "command": "play", "uri": "spotify:album:abc"])
        #expect(try object(.seek(positionMS: 30_000)) == ["type": "command", "command": "seek", "position_ms": 30_000])
        #expect(try object(.setVolume(250)) == ["type": "command", "command": "set_volume", "volume": 100])
        #expect(try object(.skipNext)["command"] as? String == "skip_next")
        #expect(try object(.skipPrevious)["command"] as? String == "skip_prev")
        #expect(try object(.getState)["command"] as? String == "get_state")
    }

    @Test(arguments: [
        ("spotify:track:4uLU6hMCjMI75M1A2tKUQC", true), ("spotify:playlist:37i9dQZF1DXcBWIGoYBM5M", true),
        ("spotify:user:someone", false), ("spotify:track:", false), ("spotify:track:../x", false),
        ("https://open.spotify.com/track/1", false), ("spotify:track:abc\",\"command\":\"x", false)
    ])
    func onlyAPlayableSpotifyURIIsPlayed(_ uri: String, _ playable: Bool) {
        #expect(SoloistCommand.isPlayable(uri) == playable)
    }

    @Test(arguments: [
        ("127.0.0.1", "9090", "ws://127.0.0.1:9090"), (" 127.0.0.1\n", "51234\n", "ws://127.0.0.1:51234"),
        ("0.0.0.0", "9090", nil), ("localhost", "9090", nil), ("::1", "9090", nil), ("127.0.0.1", "0", nil),
        ("127.0.0.1", "70000", nil), ("127.0.0.1", "", nil), ("127.0.0.1.evil.example", "80", nil)
    ])
    func onlyTheLoopbackWebSocketIsDialled(_ address: String, _ port: String, _ expected: String?) {
        #expect(SoloistEndpoint.url(address: address, port: port)?.absoluteString == expected)
    }

    @Test func theEndpointComesFromSoloistsRuntimeFiles() {
        let directory = URL(filePath: "/soloist-data")
        let files = ["ws.addr": "127.0.0.1", "ws.port": "4567", ".device_id": "abc-DEF_123\n"]
        let read: (URL) -> String? = { files[$0.lastPathComponent] }
        #expect(SoloistEndpoint.discover(in: directory, read: read)?.absoluteString == "ws://127.0.0.1:4567")
        #expect(SoloistEndpoint.discover(in: directory, read: { _ in nil }) == nil)
        #expect(SoloistEndpoint.deviceID(in: directory, read: read) == "abc-DEF_123")
        #expect(SoloistEndpoint.deviceID(in: directory, read: { _ in "bad id?x=1" }) == nil)
    }

    @Test func aBuildIsRenewedAfterSixtyDaysAndDeadAfterNinety() {
        let day: TimeInterval = 86_400
        func state(_ age: TimeInterval) -> SoloistRenewal {
            SoloistRenewal(builtAt: 1000, now: Date(timeIntervalSince1970: 1000 + age))
        }
        #expect(state(0) == .fresh(daysLeft: 90))
        #expect(state(60 * day - 1) == .fresh(daysLeft: 30))
        #expect(state(60 * day) == .due(daysLeft: 30))
        #expect(state(90 * day - 1) == .due(daysLeft: 0))
        #expect(state(90 * day) == .expired)
        #expect(state(-day) == .fresh(daysLeft: 91))
    }

    @Test func theRenewalWarningComesOncePerDay() {
        let day: TimeInterval = 86_400
        var policy = SoloistRenewalPolicy()
        func at(_ age: TimeInterval) -> Date { Date(timeIntervalSince1970: 1000 + age) }

        let fresh = policy.evaluate(builtAt: 1000, now: at(59 * day))
        #expect(fresh == .init(state: .fresh(daysLeft: 31), warns: false, nextCheck: day))

        let due = policy.evaluate(builtAt: 1000, now: at(60 * day))
        #expect(due == .init(state: .due(daysLeft: 30), warns: true, nextCheck: day))
        #expect(!policy.evaluate(builtAt: 1000, now: at(60 * day + 3600)).warns)
        #expect(policy.evaluate(builtAt: 1000, now: at(61 * day)).warns)

        let expired = policy.evaluate(builtAt: 1000, now: at(90 * day))
        #expect(expired == .init(state: .expired, warns: true, nextCheck: nil))
        #expect(!policy.evaluate(builtAt: 1000, now: at(95 * day)).warns)

        #expect(policy.evaluate(builtAt: 1000 + 80 * day, now: at(96 * day)).state == .fresh(daysLeft: 74))
        #expect(policy.evaluate(builtAt: 1000 + 80 * day, now: at(140 * day)).warns)
    }

    @Test func aRestartWaitsLongerEachTimeUpToACap() {
        var backoff = SoloistBackoff(base: .milliseconds(500), cap: .seconds(4))
        #expect((0..<5).map { _ in backoff.next() } == [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4), .seconds(4)])
        #expect(backoff.attempts == 5)
        backoff.reset()
        #expect(backoff.next() == .milliseconds(500))
    }

    @Test func theInstallReportIsRead() throws {
        let scratch = try SpotifyScratch("install")
        try scratch.writeInstall(binary: scratch.url("soloist"), status: "renewal_due", builtAt: 1_796_342_530)
        let install = try SoloistInstall.decode(try Data(contentsOf: scratch.url("ensure.json")))
        #expect(install.usable)
        #expect(install.status == "renewal_due")
        #expect(install.binary == scratch.url("soloist").path)
        #expect(install.build?.version == "2.0.0.5")
        #expect(install.build?.builtAt == 1_796_342_530)
        #expect(throws: (any Error).self) { try SoloistInstall.decode(Data("Soloist: missing".utf8)) }
    }

    @Test func nowPlayingFollowsThePlayer() throws {
        var playback = try Self.playing()
        let playing = try #require(SpotifyNowPlaying(playback, nowMS: 1_005_000))
        #expect(
            playing
                == SpotifyNowPlaying(
                    title: "My Song", artist: "First, Second", album: "Album", duration: 210, elapsed: 50, rate: 1,
                    isPlaying: true))

        playback.apply(try Self.event(#"{"type":"playback_changed","status":"paused"}"#), nowMS: 1_005_000)
        let paused = try #require(SpotifyNowPlaying(playback, nowMS: 1_900_000))
        #expect(paused.elapsed == 50)
        #expect(paused.rate == 0)
        #expect(!paused.isPlaying)

        playback.apply(try Self.event(#"{"type":"auth_state","logged_in":false}"#), nowMS: 0)
        #expect(SpotifyNowPlaying(playback, nowMS: 0) == nil)
        #expect(SpotifyNowPlaying(SpotifyPlayback(), nowMS: 0) == nil)
    }

    @Test func aRequestIsOneJSONLine() throws {
        let play = SpotifyWebAPI.play(
            SpotifyPlayTarget(contextURI: "spotify:playlist:p", offsetPosition: 12), deviceID: "stub-device-1")
        let line = try SpotifyEngineCommand.request(play).line(id: 2)
        #expect(line.last == UInt8(ascii: "\n"))
        #expect(line.dropLast().allSatisfy { $0 != UInt8(ascii: "\n") })
        let object = try #require(try JSONSerialization.jsonObject(with: line) as? NSDictionary)
        #expect(
            object == [
                "id": 2, "command": "request", "method": "PUT", "path": "/me/player/play",
                "query": ["device_id": "stub-device-1"],
                "body": ["context_uri": "spotify:playlist:p", "offset": ["position": 12]]
            ])
        let cancel = try SpotifyEngineCommand.cancel(requestID: 2).line(id: 3)
        #expect(
            try JSONSerialization.jsonObject(with: cancel) as? NSDictionary
                == ["id": 3, "command": "cancel_request", "request_id": 2])
    }

    @Test func aTrackPlaysInsideItsAlbumAtItsOwnPlace() {
        let track = SpotifySearchItem(
            kind: .track, uri: "spotify:track:t", title: "T", subtitle: "A", albumURI: "spotify:album:a", albumPosition: 4)
        #expect(
            SpotifyPlayTarget(track)
                == SpotifyPlayTarget(contextURI: "spotify:album:a", offsetPosition: 4, offsetURI: "spotify:track:t"))
        let loose = SpotifySearchItem(kind: .track, uri: "spotify:track:t", title: "T", subtitle: "A")
        #expect(SpotifyPlayTarget(loose) == SpotifyPlayTarget(uris: ["spotify:track:t"]))
        let playlist = SpotifySearchItem(kind: .playlist, uri: "spotify:playlist:p", title: "P", subtitle: "Owner")
        #expect(SpotifyPlayTarget(playlist) == SpotifyPlayTarget(contextURI: "spotify:playlist:p"))
    }

    @Test func messagesFromTheBridgeAreTold() {
        let response = #"{"type":"response","id":7,"status":403,"data":null,"error":"Premium required"}"#
        #expect(
            SpotifyEngineMessage.parse(Data(response.utf8))
                == .response(id: 7, SpotifyEngineResponse(status: 403, error: "Premium required", line: Data(response.utf8))))
        #expect(
            SpotifyEngineMessage.parse(Data(#"{"type":"pairing","id":3,"url":"https://x.example","code":"AB"}"#.utf8))
                == .pairing(id: 3, url: "https://x.example", code: "AB"))
        for bad in ["", "nope", #"{"type":"response"}"#, #"{"type":"other","id":1}"#, "[]"] {
            #expect(SpotifyEngineMessage.parse(Data(bad.utf8)) == nil)
        }
    }

    @Test func linesAreSplitAndBounded() throws {
        var buffer = SpotifyLineBuffer(limit: 8)
        #expect(try buffer.append(Data("ab".utf8)).isEmpty)
        #expect(try buffer.append(Data("c\nde\n\nf".utf8)) == [Data("abc".utf8), Data("de".utf8)])
        #expect(try buffer.append(Data("g\n".utf8)) == [Data("fg".utf8)])
        #expect(throws: SpotifyCatalogError.malformed) { try buffer.append(Data("123456789".utf8)) }
    }

    @Test func searchResultsBecomeRows() throws {
        let payload = try JSONDecoder().decode(SpotifyWebAPI.SearchPayload.self, from: SpotifyModelTests.searchJSON)
        #expect(
            SpotifyWebAPI.items(from: payload) == [
                SpotifySearchItem(
                    kind: .track, uri: "spotify:track:t1", title: "One More Time", subtitle: "Daft Punk, Romanthony",
                    albumURI: "spotify:album:a1", albumPosition: 0),
                SpotifySearchItem(kind: .track, uri: "spotify:track:t2", title: "Disc Two Song", subtitle: "Daft Punk"),
                SpotifySearchItem(kind: .album, uri: "spotify:album:a1", title: "Discovery", subtitle: "Daft Punk"),
                SpotifySearchItem(kind: .playlist, uri: "spotify:playlist:p1", title: "This Is Daft Punk", subtitle: "Spotify")
            ])
        let request = SpotifyWebAPI.search("  daft punk ", limit: 4)
        #expect(request.method == "GET")
        #expect(request.path == "/search")
        #expect(request.query == ["q": "daft punk", "type": "track,album,playlist", "limit": "4"])
    }

    static let searchJSON = Data(
        """
        {"tracks":{"items":[
        {"uri":"spotify:track:t1","name":"One More Time","track_number":1,"disc_number":1,
        "artists":[{"name":"Daft Punk"},{"name":"Romanthony"}],"album":{"uri":"spotify:album:a1","name":"Discovery"}},
        {"uri":"spotify:track:t2","name":"Disc Two Song","track_number":3,"disc_number":2,
        "artists":[{"name":"Daft Punk"}],"album":{"uri":"spotify:album:a2","name":"Alive"}},
        null]},
        "albums":{"items":[{"uri":"spotify:album:a1","name":"Discovery","artists":[{"name":"Daft Punk"}]}]},
        "playlists":{"items":[{"uri":"spotify:playlist:p1","name":"This Is Daft Punk","owner":{"display_name":"Spotify"}}]}}
        """.utf8)
}
