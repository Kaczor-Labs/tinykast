import AppKit
import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

@MainActor
struct TinykastTapHubTests {
    private final class TapModule: TinykastModule {
        let context: TinykastContext

        init(_ context: TinykastContext) { self.context = context }

        func start() {
            context.subscribe(TinykastTap(
                switchID: "tapprobe.main", mask: TinykastTapPolicy.mask(for: .keyDown),
                handler: .synchronous { _, _ in .pass }))
        }

        func stop() {}
    }

    private enum TapAddon: TinykastAddon {
        static let title = "Tap"
        static let switches = [TinykastSwitch(id: "tapprobe.main", title: "Tap")]

        static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { TapModule(context) }
    }

    @MainActor
    private final class Heard {
        var keyCodes: [Int64] = []
    }

    private let rig: TinykastTapRig
    private let recorder = TinykastTapRecorder()
    private let first = UUID()
    private let second = UUID()

    init() throws {
        rig = try TinykastTapRig("tinykast-tap")
    }

    private func tap(
        _ name: String, types: [CGEventType] = [.keyDown], verdict: TinykastTapVerdict = .pass,
        skipsSynthetic: Bool = true
    ) -> TinykastTap {
        TinykastTap(
            switchID: name, mask: TinykastTapPolicy.mask(for: types), skipsSynthetic: skipsSynthetic,
            handler: .synchronous { [recorder] _, _ in
                recorder.note(name)
                return verdict
            },
            reset: { [recorder] in recorder.note("reset \(name)") })
    }

    @Test func theTapAndItsWatchersExistOnlyWhileSomethingSubscribes() throws {
        rig.hub.setSubscribers([])
        #expect(rig.sessions.isEmpty)
        #expect(!rig.hub.isWatching && !rig.isWatchAlive)

        rig.hub.setSubscribers([(first, tap("a"))])
        let session = try #require(rig.sessions.last)
        #expect(rig.hub.isLive && rig.hub.isWatching && rig.isWatchAlive)
        #expect(session.options == .defaultTap)

        rig.hub.stop()
        #expect(session.stops == 1 && !session.router.isActive)
        #expect(!rig.hub.isLive)
        #expect(!rig.hub.isWatching && !rig.isWatchAlive)
    }

    @Test func theHostInstallsTheTapOnlyWhileASubscribingSwitchIsOn() {
        let host = TinykastHost(
            addons: [TapAddon.self], defaults: rig.scratch.defaults, feedback: TinykastFeedback(), tapHub: rig.hub)
        host.start()
        #expect(rig.sessions.isEmpty && !rig.hub.isWatching)

        host.switchStore.set("tapprobe.main", on: true)
        #expect(rig.hub.subscriberCount == 1 && rig.hub.isLive)

        host.switchStore.set("tapprobe.main", on: false)
        #expect(rig.hub.subscriberCount == 0 && !rig.hub.isLive)
        #expect(!rig.hub.isWatching && !rig.isWatchAlive)
        #expect(rig.sessions.map(\.stops) == [1])
    }

    @Test func anUntrustedAppInstallsNothingUntilTrustIsReread() {
        rig.trusted = false
        rig.hub.setSubscribers([(first, tap("a"))])
        #expect(rig.sessions.isEmpty && !rig.hub.isLive && !rig.hub.isTrusted)

        rig.trusted = true
        rig.hub.refreshPermission()
        #expect(rig.sessions.count == 1 && rig.hub.isLive && rig.hub.isTrusted)
    }

    @Test func aSessionThatEndedOnItsOwnIsRebuiltABoundedNumberOfTimes() async throws {
        rig.hub.setSubscribers([(first, tap("a"))])
        for delay in TinykastTapPolicy.rebuildDelays {
            try #require(rig.sessions.last).end()
            await rig.settle()
            #expect(!rig.hub.isLive)
            #expect(rig.scheduledDelays.last == delay)
            rig.runScheduled()
            #expect(rig.hub.isLive)
        }
        #expect(rig.sessions.count == 4)

        try #require(rig.sessions.last).end()
        await rig.settle()
        rig.runScheduled()
        #expect(rig.scheduledDelays == TinykastTapPolicy.rebuildDelays)
        #expect(!rig.hub.isLive && rig.sessions.count == 4)
        #expect(recorder.entries == Array(repeating: "reset a", count: 4))

        rig.hub.refreshPermission()
        #expect(rig.hub.isLive && rig.sessions.count == 5)
    }

    @Test func aSessionThatLivedLongStartsItsRebuildsOver() async throws {
        rig.hub.setSubscribers([(first, tap("a"))])
        try #require(rig.sessions.last).end()
        await rig.settle()
        rig.runScheduled()

        rig.clock += TinykastTapPolicy.stableLifetime
        try #require(rig.sessions.last).end()
        await rig.settle()
        #expect(rig.scheduledDelays == [0, 0])
    }

    @Test func aQueuedRebuildStandsDownOnceSomethingElseDecided() async throws {
        rig.hub.setSubscribers([(first, tap("a"))])
        try #require(rig.sessions.last).end()
        await rig.settle()
        rig.hub.setSubscribers([(first, tap("a")), (second, tap("b", types: [.keyUp]))])
        #expect(rig.sessions.count == 2)
        rig.runScheduled()
        #expect(rig.sessions.count == 2)

        try #require(rig.sessions.last).end()
        await rig.settle()
        rig.hub.stop()
        rig.runScheduled()
        #expect(rig.sessions.count == 2 && !rig.hub.isLive)
    }

    @Test func noTapRunsInALoginSessionThatIsNotOnScreen() throws {
        rig.hub.setSubscribers([(first, tap("a"))])
        let session = try #require(rig.sessions.last)

        rig.hub.setSessionActive(false)
        #expect(session.stops == 1 && !rig.hub.isLive)
        #expect(recorder.entries == ["reset a"])
        rig.hub.refreshPermission()
        #expect(rig.sessions.count == 1)

        rig.hub.setSessionActive(true)
        #expect(rig.sessions.count == 2 && rig.hub.isLive)
    }

    @Test func aHubFirstSubscribedOffScreenWaitsForItsSession() {
        rig.startsOnConsole = false
        rig.hub.setSubscribers([(first, tap("a"))])
        #expect(rig.sessions.isEmpty && rig.hub.isWatching)

        rig.hub.setSessionActive(true)
        #expect(rig.sessions.count == 1 && rig.hub.isLive)
    }

    @Test func synchronousTapsRunInOrderAndOneSwallowIsEnough() throws {
        rig.hub.setSubscribers([(first, tap("a")), (second, tap("b", verdict: .swallow))])
        #expect(try rig.press(0) == .swallow)
        #expect(recorder.entries == ["a", "b"])

        rig.hub.setSubscribers([(second, tap("b", verdict: .swallow)), (first, tap("a"))])
        #expect(rig.sessions.count == 1)
        try rig.press(0)
        #expect(recorder.entries == ["a", "b", "b", "a"])
    }

    @Test func aTapSeesOnlyItsMaskAndSkipsTheAppsOwnEvents() throws {
        rig.hub.setSubscribers([
            (first, tap("down")), (second, tap("up", types: [.keyUp], skipsSynthetic: false)),
        ])
        #expect(try rig.press(0) == .pass)
        try rig.press(0, down: false)
        #expect(recorder.entries == ["down", "up"])

        try rig.press(0, tag: TinykastTapRig.syntheticTag)
        try rig.press(0, down: false, tag: TinykastTapRig.syntheticTag)
        #expect(recorder.entries == ["down", "up", "up"])
    }

    @Test func anObserverHearsOnTheMainActorThroughAListeningTap() async throws {
        let heard = Heard()
        rig.hub.setSubscribers([
            (
                first,
                TinykastTap(
                    switchID: "a", mask: TinykastTapPolicy.mask(for: .keyDown),
                    handler: .observe { heard.keyCodes.append($0.keyCode) })
            )
        ])
        #expect(rig.sessions.last?.options == .listenOnly)
        #expect(try rig.press(7) == .pass)
        await rig.settle()
        #expect(heard.keyCodes == [7])
    }

    @Test func aDisabledTapComingBackResetsItsSubscribers() async throws {
        rig.hub.setSubscribers([(first, tap("a"))])
        let session = try #require(rig.sessions.last)
        let outcome = session.router.receive(type: .tapDisabledByTimeout, event: try TinykastTapRig.key(0))
        guard case .reenable(let ids) = outcome else {
            Issue.record("a disable notice must ask for a re-enable, got \(outcome)")
            return
        }
        session.router.reenabled(ids)
        await rig.settle()
        #expect(recorder.entries == ["reset a"])
        #expect(rig.hub.isLive && rig.sessions.count == 1)
    }

    @Test func thePolicyReadsTheLoginSessionAndBoundsTheMask() {
        #expect(TinykastTapPolicy.isOnConsole(nil))
        #expect(TinykastTapPolicy.isOnConsole([kCGSessionOnConsoleKey as String: true]))
        #expect(!TinykastTapPolicy.isOnConsole([kCGSessionOnConsoleKey as String: false]))
        #expect(TinykastTapPolicy.mask(rawType: 64) == 0)
        #expect(!TinykastTapPolicy.shouldRun(hasSubscribers: true, trusted: true, sessionActive: false))
        #expect(TinykastTapPolicy.rebuildDelay(attempt: TinykastTapPolicy.rebuildDelays.count) == nil)
    }

    @Test func aMediaKeyIsDecodedFromItsSystemEvent() throws {
        let data1 = (TinykastMediaKey.Key.play.rawValue << 16) | (0x0A << 8)
        let event = try #require(
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                subtype: Int16(TinykastMediaKey.auxControlButtonsSubtype), data1: data1, data2: -1)?.cgEvent)
        let type = try #require(CGEventType(rawValue: TinykastMediaKey.eventType))
        let key = try #require(TinykastTapEvent(type: type, event: event).mediaKey)
        #expect(key.key == .play && key.isDown && !key.isRepeat)
        #expect(TinykastMediaKey(subtype: 8, data1: (16 << 16) | (0x0B << 8))?.isDown == false)
        #expect(TinykastMediaKey(subtype: 7, data1: data1) == nil)
    }
}
