import CoreGraphics
import Foundation
import Testing

@testable import Tinycast

struct MiddleClickTests {
    private static func fingers(_ count: Int, shift: Float = 0, spread: Float = 0.1) -> [TouchPoint] {
        (0..<count).map { TouchPoint(id: Int32($0), x: 0.3 + spread * Float($0) + shift, y: 0.5, down: true) }
    }

    private static func mouse(_ type: CGEventType) throws -> CGEvent {
        try #require(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .right))
    }

    private let clock = TinykastTestClock(1)
    private let posted = TinykastTapRecorder()

    private func engine(secondsSinceKeyDown: TimeInterval = 10) -> MiddleClickEngine {
        let engine = MiddleClickEngine(
            clock: { [clock] in clock.now }, secondsSinceKeyDown: { secondsSinceKeyDown },
            post: { [posted] in posted.note("\($0.rawValue)") })
        engine.activate()
        return engine
    }

    private func tap(_ engine: MiddleClickEngine) {
        for (points, time) in [(Self.fingers(3), 1.0), (Self.fingers(3), 1.05), ([], 1.1)] {
            clock.now = time
            engine.frame(device: 1, points: points, time: time)
        }
    }

    @Test func aThreeFingerTapCountsOnceThePadIsEmpty() {
        var gesture = ThreeFingerGesture()
        let taps = [
            gesture.frame(Self.fingers(3), at: 0), gesture.frame(Self.fingers(3), at: 0.05),
            gesture.frame([], at: 0.1), gesture.frame([], at: 0.2),
        ]
        #expect(taps == [false, false, true, false])
    }

    @Test func aFingerBrushingBesideTwoRestingOnesIsNoTap() {
        var gesture = ThreeFingerGesture()
        let taps = [
            gesture.frame(Self.fingers(2), at: 0), gesture.frame(Self.fingers(3), at: 0.5),
            gesture.frame(Self.fingers(3), at: 0.55), gesture.frame(Self.fingers(2), at: 0.6),
            gesture.frame([], at: 0.65),
        ]
        #expect(taps == [false, false, false, false, false])
    }

    @Test func aSwipeAPinchAFourthFingerAndASlowTouchAreNoTap() {
        let variants: [[([TouchPoint], TimeInterval)]] = [
            [(Self.fingers(3), 0), (Self.fingers(3, shift: 0.05), 0.05), ([], 0.1)],
            [(Self.fingers(3), 0), (Self.fingers(3, spread: 0.2), 0.05), ([], 0.1)],
            [(Self.fingers(3), 0), (Self.fingers(4), 0.05), (Self.fingers(3), 0.07), ([], 0.1)],
            [(Self.fingers(3), 0), (Self.fingers(3), 0.2), ([], 0.4)],
        ]
        for frames in variants {
            var gesture = ThreeFingerGesture()
            let taps = frames.map { gesture.frame($0.0, at: $0.1) }
            #expect(!taps.contains(true))
        }
    }

    @Test func aBouncedClickIsNotAlsoATap() {
        var pads = ThreeFingerPads()
        pads.markMiddleClick(at: 0)
        _ = pads.frame(device: 1, touches: Self.fingers(3), at: 0.1, now: 0.1)
        _ = pads.frame(device: 1, touches: Self.fingers(3), at: 0.15, now: 0.15)
        let press = pads.press(at: 0.15)
        let tapped = pads.frame(device: 1, touches: [], at: 0.2, now: 0.2)
        #expect(press == .bounce)
        #expect(!tapped)
    }

    @Test func aPressIsAMiddleClickOnlyWithThreeSettledFreshFingers() {
        let press = MiddleClickGuards.press
        #expect(press(true, 0, 0.1, nil) == .middle)
        #expect(press(true, 0, 0.01, nil) == .plain)
        #expect(press(true, 0.5, 0.1, nil) == .plain)
        #expect(press(false, 0, 0.1, nil) == .plain)
        #expect(press(true, 0, 0.1, 0.1) == .bounce)
        #expect(!MiddleClickGuards.tapAllowed(secondsSinceKeyDown: 0.1))
    }

    @Test func aThreeFingerPressDeliveredAsARightClickBecomesAMiddleClick() throws {
        let engine = engine()
        engine.frame(device: 1, points: Self.fingers(3), time: 1)
        clock.now = 1.1
        engine.frame(device: 1, points: Self.fingers(3), time: 1.1)

        let down = try Self.mouse(.rightMouseDown)
        #expect(!engine.handle(.rightMouseDown, event: down))
        #expect(down.type == .otherMouseDown)
        #expect(down.getIntegerValueField(.mouseEventButtonNumber) == Int64(CGMouseButton.center.rawValue))
        let up = try Self.mouse(.rightMouseUp)
        #expect(!engine.handle(.rightMouseUp, event: up))
        #expect(up.type == .otherMouseUp)

        clock.now = 1.2
        engine.frame(device: 1, points: [], time: 1.2)
        #expect(posted.entries.isEmpty)
        #expect(MiddleClickEngine.buttonEvents.contains(.rightMouseDown))
    }

    @Test func aPlainClickPassesUntouched() throws {
        let engine = engine()
        let down = try Self.mouse(.rightMouseDown)
        #expect(!engine.handle(.rightMouseDown, event: down))
        #expect(down.type == .rightMouseDown)
    }

    @Test func aTapPostsOneMiddleClick() {
        tap(engine())
        #expect(posted.entries == ["\(CGEventType.otherMouseDown.rawValue)", "\(CGEventType.otherMouseUp.rawValue)"])
    }

    @Test func noTapIsPostedWhileTypingDraggingOrSwitchedOff() {
        tap(engine(secondsSinceKeyDown: 0.1))
        let dragging = engine()
        dragging.setDragEnabled(true)
        tap(dragging)
        let stopped = engine()
        stopped.deactivate()
        tap(stopped)
        #expect(posted.entries.isEmpty)
    }

    @Test func aResetReleasesAHeldMiddleButton() throws {
        let engine = engine()
        engine.frame(device: 1, points: Self.fingers(3), time: 1)
        clock.now = 1.1
        engine.frame(device: 1, points: Self.fingers(3), time: 1.1)
        _ = engine.handle(.leftMouseDown, event: try Self.mouse(.leftMouseDown))
        engine.reset()
        #expect(posted.entries == ["\(CGEventType.otherMouseUp.rawValue)"])
    }
}

struct GreenMaximizeTests {
    private static let button = CGRect(x: 50, y: 10, width: 14, height: 14)

    @Test func theWalkNeverAsksAnApplicationElementForItsRole() {
        var asked: [Int] = []
        let parents = [1: 2, 2: 3]
        let found = GreenMaximizeWalk.window(
            from: 1, isApplication: { $0 == 3 },
            isWindow: {
                asked.append($0)
                return false
            }, window: { _ in nil }, parent: { parents[$0] })
        #expect(found == nil)
        #expect(asked == [1, 2])
    }

    @Test func theWalkFindsTheWindowThroughItsAttributeOrItsParents() {
        let viaAttribute = GreenMaximizeWalk.window(
            from: 1, isApplication: { _ in false }, isWindow: { $0 == 9 }, window: { $0 == 1 ? 9 : nil },
            parent: { _ in nil })
        let viaParents = GreenMaximizeWalk.window(
            from: 1, isApplication: { _ in false }, isWindow: { $0 == 3 }, window: { _ in nil }, parent: { $0 + 1 })
        let endless = GreenMaximizeWalk.window(
            from: 1, isApplication: { _ in false }, isWindow: { _ in false }, window: { _ in nil }, parent: { $0 + 1 })
        #expect(viaAttribute == 9 && viaParents == 3 && endless == nil)
    }

    @Test func aClickCountsOnlyOnAFreshUnexcludedGreenButtonWithoutOption() {
        func intercept(
            _ point: CGPoint = CGPoint(x: 55, y: 15), rect: CGRect? = Self.button, age: TimeInterval = 0.5,
            option: Bool = false, bundleID: String? = "com.example.editor", exclusions: Set<String> = []
        ) -> Bool {
            GreenMaximizeClick.intercept(
                point: point, rect: rect, age: age, option: option, bundleID: bundleID, exclusions: exclusions)
        }
        #expect(intercept())
        #expect(!intercept(CGPoint(x: 80, y: 15)))
        #expect(!intercept(option: true))
        #expect(!intercept(age: GreenMaximizeClick.snapshotLifetime))
        #expect(!intercept(rect: nil))
        #expect(!intercept(bundleID: nil))
        #expect(!intercept(exclusions: GreenMaximizeClick.exclusions(" com.example.editor , ,com.example.other")))
    }

    @Test func aSwallowedPressOwnsItsDragAndRelease() {
        var session = GreenMaximizeClick.Session()
        let steps: [(GreenMaximizeClick.Event, Bool)] = [
            (.down, true), (.drag, false), (.up, false), (.up, true), (.down, false),
        ]
        let decisions = steps.map { step -> [Bool] in
            let decision = session.decide(step.0, hit: step.1)
            return [decision.swallow, decision.maximize]
        }
        #expect(decisions == [[true, true], [true, false], [true, false], [false, false], [false, false]])
    }

    @Test func thePointerGateReportsOnlyAChangeOfZone() {
        var gate = GreenMaximizeClick.PointerGate()
        let zone = GreenMaximizeClick.PointerGate.zone(bounds: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 0)
        #expect(zone == CGRect(x: 0, y: 0, width: 100, height: 40))
        #expect(GreenMaximizeClick.PointerGate.zone(bounds: CGRect(x: 0, y: 0, width: 800, height: 600), layer: 25) == nil)
        let changes = [
            gate.replace(zones: zone.map { [$0] } ?? [], at: CGPoint(x: 400, y: 300)),
            gate.moved(to: CGPoint(x: 10, y: 10)), gate.moved(to: CGPoint(x: 20, y: 10)),
            gate.moved(to: CGPoint(x: 400, y: 300)),
        ]
        #expect(changes == [false, true, false, true])
    }

    @Test func maximizingRemembersTheFrameToGiveBack() throws {
        let original = CGRect(x: 100, y: 100, width: 600, height: 400)
        let visible = CGRect(x: 0, y: 25, width: 1440, height: 875)
        #expect(GreenMaximizeEngine.target(current: original, visible: visible, memory: nil) == visible)

        let memory = try #require(GreenMaximizeEngine.memory(original: original, requested: visible, applied: visible))
        let nudged = visible.offsetBy(dx: 1, dy: 1)
        #expect(GreenMaximizeEngine.target(current: nudged, visible: visible, memory: memory) == original)
        #expect(GreenMaximizeEngine.target(current: original, visible: visible, memory: memory) == visible)
        #expect(GreenMaximizeEngine.memory(original: original, requested: visible, applied: original) == nil)
        #expect(GreenMaximizeEngine.target(current: .zero, visible: visible, memory: nil) == nil)
    }
}
