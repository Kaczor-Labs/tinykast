import Foundation
import Testing

@testable import Tinycast

@MainActor
struct MusicBlockTests {
    @MainActor
    private final class Player {
        var now: TimeInterval = 10
        var gestureAge: TimeInterval = 60
        var musicRunning = false
        var spotify: pid_t? = 77
        var outcome = LastPlayer.Outcome.played
        var played: [String] = []
        var quits = true
        var quitRequests = 0
    }

    private final class WatchToken {}

    private static let spotify = "com.spotify.client"
    private static let playDown = (TinykastMediaKey.Key.play.rawValue << 16) | (0x0A << 8)

    private let rig: TinykastTapRig
    private let player = Player()
    private let module: MusicBlockModule

    init() throws {
        rig = try TinykastTapRig("tinykast-music", switches: MusicBlockAddon.switches)
        module = MusicBlockModule(
            context: rig.context,
            system: MusicBlockSystem(
                uptime: { [player] in player.now }, gestureAge: { [player] in player.gestureAge },
                isMusicRunning: { [player] in player.musicRunning }, processID: { [player] _ in player.spotify },
                play: { [player] last, _ in
                    player.played.append(last.bundleID)
                    return player.outcome
                },
                watch: { _, _ in WatchToken() }))
    }

    /// A play key half a second before `player.now`, then Apple Music launching.
    private func pressPlayThenLaunch(processID: pid_t = 500) throws {
        let key = try #require(TinykastMediaKey(subtype: TinykastMediaKey.auxControlButtonsSubtype, data1: Self.playDown))
        module.noted(key, timestamp: 9_500_000_000)
        module.launched(
            MusicBlockLaunch(bundleID: "com.apple.Music", processID: processID) { [player] in
                player.quitRequests += 1
                return player.quits
            })
    }

    @Test func aLaunchRightAfterAMediaKeyIsQuitOnce() throws {
        module.start()
        #expect(rig.hub.isLive && rig.sessions.last?.options == .listenOnly)
        try pressPlayThenLaunch()
        #expect(player.quitRequests == 1)

        module.launched(MusicBlockLaunch(bundleID: "com.apple.Music", processID: 501) { false })
        #expect(rig.messages.isEmpty)
        module.stop(reason: .disabled)
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
    }

    @Test func aLaunchTheUserStartedIsLeftAlone() throws {
        module.start()
        player.gestureAge = 0.1
        try pressPlayThenLaunch(processID: 500)
        player.gestureAge = 60
        player.musicRunning = true
        try pressPlayThenLaunch(processID: 501)
        player.musicRunning = false
        player.now = 13
        try pressPlayThenLaunch(processID: 502)
        #expect(player.quitRequests == 0)
        module.stop(reason: .disabled)
    }

    @Test func nothingIsQuitWhileTheTapCannotSeeMediaKeys() throws {
        rig.trusted = false
        module.start()
        try pressPlayThenLaunch()
        #expect(player.quitRequests == 0)
        module.stop(reason: .disabled)
    }

    @Test func aLaunchThatWouldNotQuitIsReported() throws {
        player.quits = false
        module.start()
        try pressPlayThenLaunch()
        #expect(rig.messages == [String(localized: "Couldn't stop Apple Music opening", table: "Tinykast")])
        #expect(module.resuming == nil)
        module.stop(reason: .disabled)
    }

    @Test func thePlayKeyResumesThePlayerHeardLast() async throws {
        module.start()
        module.heard("com.spotify.client.PlaybackStateChanged", state: "Paused")
        #expect(rig.values.string(MusicBlockAddon.lastPlayerKey) == nil)
        module.heard("com.spotify.client.PlaybackStateChanged", state: "Playing")
        #expect(rig.values.string(MusicBlockAddon.lastPlayerKey) == Self.spotify)

        try pressPlayThenLaunch()
        await module.resuming?.value
        #expect(player.played == [Self.spotify])
        #expect(rig.messages.isEmpty)
        module.stop(reason: .disabled)
    }

    @Test func aRefusedResumeAsksForAutomationAccess() async throws {
        rig.values.set(Self.spotify, for: MusicBlockAddon.lastPlayerKey)
        player.outcome = .refused
        module.start()
        try pressPlayThenLaunch()
        await module.resuming?.value
        #expect(rig.messages == [String(localized: "Allow Automation access for \("Spotify").", table: "Tinykast")])
        module.stop(reason: .disabled)
    }

    @Test func nothingResumesWithTheResumeSwitchOffOrThePlayerClosed() async throws {
        rig.values.set(Self.spotify, for: MusicBlockAddon.lastPlayerKey)
        module.start()
        player.spotify = nil
        try pressPlayThenLaunch(processID: 500)
        player.spotify = 77
        rig.switchStore.set(MusicBlockAddon.resumeSwitchID, on: false)
        try pressPlayThenLaunch(processID: 501)
        await module.resuming?.value
        #expect(player.quitRequests == 2 && player.played.isEmpty)
        module.stop(reason: .disabled)
    }

    @Test func onlyAFreshMediaKeyDownExplainsALaunch() throws {
        let down = try #require(TinykastMediaKey(subtype: 8, data1: Self.playDown))
        let up = try #require(TinykastMediaKey(subtype: 8, data1: (16 << 16) | (0x0B << 8)))
        let held = try #require(TinykastMediaKey(subtype: 8, data1: Self.playDown | 1))
        let volume = try #require(TinykastMediaKey(subtype: 8, data1: 0x0A << 8))
        #expect(MusicLaunchPolicy.arms(down))
        #expect(!MusicLaunchPolicy.arms(up) && !MusicLaunchPolicy.arms(held) && !MusicLaunchPolicy.arms(volume))

        #expect(MusicLaunchPolicy.shouldBlock(now: 10, keyAt: 9.5, gestureAge: 60))
        #expect(!MusicLaunchPolicy.shouldBlock(now: 10, keyAt: 9.5, gestureAge: 0.2))
        #expect(!MusicLaunchPolicy.shouldBlock(now: 10, keyAt: 7.9, gestureAge: 60))
        #expect(!MusicLaunchPolicy.shouldBlock(now: 10, keyAt: nil, gestureAge: 60))
        #expect(!MusicLaunchPolicy.shouldBlock(now: 10, keyAt: 9.5, gestureAge: .nan))
        #expect(MusicLaunchPolicy.uptime(eventTimestamp: 0) == nil)
    }

    @Test func onlyThePlayKeyResumesAndNeverTheBlockedApp() {
        #expect(LastPlayer.resume(Self.spotify, after: .play)?.name == "Spotify")
        #expect(LastPlayer.resume(Self.spotify, after: .next) == nil)
        #expect(LastPlayer.resume("com.apple.Music", after: .play) == nil)
        #expect(LastPlayer.resume(nil, after: .play) == nil)
        #expect(LastPlayer.outcome(status: 0) == .played)
        #expect(LastPlayer.outcome(status: -1743) == .refused && LastPlayer.outcome(status: -1744) == .refused)
        #expect(LastPlayer.outcome(status: -600) == .failed)
    }
}
