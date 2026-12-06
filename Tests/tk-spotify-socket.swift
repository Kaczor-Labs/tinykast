import Foundation
import Testing

@testable import Tinycast

/// The player against a real WebSocket server on the loopback, which plays Soloist's part.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SoloistSocketTests {
    private let sleeps = SpotifySleeps()
    private let changes = SpotifySignal<SpotifyPlayback>()
    private let links = SpotifySignal<Bool>()

    private func player(endpoint: @escaping @MainActor () -> URL?) -> SpotifyPlayer {
        let socket = SoloistSocket(endpoint: endpoint, sleep: { [sleeps] in try await sleeps.sleep($0) })
        let player = SpotifyPlayer(socket: socket, nowMS: { 1_000_000 })
        player.onChange = { [changes, links, weak player] in
            guard let player else { return }
            changes.send(player.playback)
            links.send(player.isConnected)
        }
        return player
    }

    private static func command(_ text: String) throws -> NSDictionary {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
    }

    @Test func connectingBringsTheStateAndCommandsReachSoloist() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState, SpotifyFixture.playbackState()])
        let player = player(endpoint: { server.url })
        player.start()
        defer { player.stop() }

        let state = await changes.next { $0.item != nil }
        #expect(state.item?.title == "My Song")
        #expect(state.status == .playing)
        #expect(player.isConnected)
        #expect(await server.events.next { $0 != .connected } == .text(SoloistCommand.getState.frame))

        #expect(player.togglePlayPause())
        #expect(try Self.command(textOf(await server.events.next())) == ["type": "command", "command": "pause"])
        server.send(#"{"type":"command_result","command":"pause"}"#)
        server.send(#"{"type":"playback_changed","status":"paused"}"#)
        #expect(await changes.next { $0.status == .paused }.item?.title == "My Song")

        #expect(player.togglePlayPause())
        #expect(try Self.command(textOf(await server.events.next()))["command"] as? String == "play")

        #expect(player.seek(toMS: 30_000))
        let seek: NSDictionary = ["type": "command", "command": "seek", "position_ms": 30_000]
        #expect(try Self.command(textOf(await server.events.next())) == seek)
        server.send(#"{"type":"position_sync","position":{"position_ms":30000,"timestamp_ms":1000000,"speed":0}}"#)
        #expect(await changes.next { $0.anchor.positionMS == 30_000 }.positionMS(at: 1_000_000) == 30_000)

        #expect(player.changeVolume(by: 10))
        let volume: NSDictionary = ["type": "command", "command": "set_volume", "volume": 75]
        #expect(try Self.command(textOf(await server.events.next())) == volume)
        server.send(#"{"type":"volume_changed","volume":75}"#)
        #expect(await changes.next { $0.volume == 75 }.volume == 75)

        #expect(player.next())
        #expect(try Self.command(textOf(await server.events.next()))["command"] as? String == "skip_next")
        #expect(player.previous())
        #expect(try Self.command(textOf(await server.events.next()))["command"] as? String == "skip_prev")
        #expect(player.play(uri: "spotify:album:abc"))
        #expect(try Self.command(textOf(await server.events.next()))["uri"] as? String == "spotify:album:abc")
        #expect(!player.play(uri: "file:///etc/passwd"))
    }

    @Test func aSeekOutsideTheTrackIsNotSent() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState, SpotifyFixture.playbackState()])
        let player = player(endpoint: { server.url })
        player.start()
        defer { player.stop() }
        await changes.next { $0.item != nil }
        #expect(!player.seek(toMS: 210_001))
        #expect(!player.seek(toMS: -1))
    }

    @Test func malformedFramesAreSkippedAndTheConnectionStays() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState, SpotifyFixture.playbackState()])
        let player = player(endpoint: { server.url })
        player.start()
        defer { player.stop() }
        await changes.next { $0.item != nil }

        server.send("{not json")
        server.send(#"{"type":"playback_state","status":7,"item":"nope"}"#)
        server.send(#"{"type":"error","message":"command requires authentication"}"#)
        server.send(#"{"type":"volume_changed","volume":12}"#)
        #expect(await changes.next { $0.volume == 12 }.item?.title == "My Song")
        #expect(player.isConnected)
        #expect(links.values.allSatisfy { $0 })
        #expect(sleeps.asked.isEmpty)
    }

    @Test func aLostConnectionIsRetriedWithBackoffThatResetsOnceConnected() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState, SpotifyFixture.playbackState()])
        var misses = 3
        let player = player(endpoint: {
            guard misses == 0 else {
                misses -= 1
                return nil
            }
            return server.url
        })
        player.start()
        defer { player.stop() }

        await changes.next { $0.item != nil }
        #expect(sleeps.asked == [.milliseconds(250), .milliseconds(500), .seconds(1)])

        server.dropConnections()
        await links.next { !$0 }
        #expect(player.playback == SpotifyPlayback())
        #expect(!player.togglePlayPause())

        await changes.next { $0.item != nil }
        #expect(player.isConnected)
        #expect(sleeps.asked == [.milliseconds(250), .milliseconds(500), .seconds(1), .milliseconds(250)])
    }

    @Test func stoppingClosesTheSocketAndNeverReconnects() async throws {
        let server = try await SoloistMockServer(greeting: [SpotifyFixture.authState])
        let player = player(endpoint: { server.url })
        player.start()
        await links.next { $0 }

        player.stop()
        #expect(await server.events.next { $0 == .closed } == .closed)
        #expect(!player.isConnected)
        #expect(!player.isRunning)
        #expect(!player.togglePlayPause())
        #expect(sleeps.asked.isEmpty)
        #expect(server.events.values.filter { $0 == .connected }.count == 1)
    }

    @Test func anAddressOffTheLoopbackIsNeverDialled() async throws {
        let player = player(endpoint: { URL(string: "ws://192.0.2.1:9090") })
        player.start()
        defer { player.stop() }
        while sleeps.asked.count < 2 { await Task.yield() }
        #expect(!player.isConnected)
    }

    private func textOf(_ event: SoloistMockServer.Event) throws -> String {
        guard case .text(let text) = event else {
            Issue.record("expected a text frame, got \(event)")
            return "{}"
        }
        return text
    }
}
