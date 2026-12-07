@preconcurrency import ApplicationServices
import CoreGraphics
import Foundation
import Synchronization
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

    @Test func aClickCountsOnlyOnAnUnexcludedGreenButtonWithoutOption() {
        func intercept(
            _ point: CGPoint = CGPoint(x: 55, y: 15), rect: CGRect? = Self.button, option: Bool = false,
            bundleID: String? = "com.example.editor", exclusions: Set<String> = []
        ) -> Bool {
            GreenMaximizeClick.intercept(
                point: point, rect: rect, option: option, bundleID: bundleID, exclusions: exclusions)
        }
        #expect(intercept())
        #expect(!intercept(CGPoint(x: 80, y: 15)))
        #expect(!intercept(option: true))
        #expect(!intercept(rect: nil))
        #expect(!intercept(bundleID: nil))
        #expect(!intercept(exclusions: GreenMaximizeClick.exclusions(" com.example.editor , ,com.example.other")))
    }

    @Test func aClickCountsOnlyWhenTheTargetWindowIsTopmostAtThatPoint() {
        typealias Window = GreenMaximizeClick.Window
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let editor = Window(pid: 7, layer: 0, bounds: frame)
        func unobstructed(_ windows: [Window]) -> Bool {
            GreenMaximizeClick.unobstructed(point: CGPoint(x: 55, y: 15), pid: 7, frame: frame, windows: windows)
        }
        #expect(unobstructed([editor]))
        #expect(unobstructed([Window(pid: 9, layer: 0, bounds: CGRect(x: 300, y: 0, width: 100, height: 100)), editor]))
        #expect(unobstructed([Window(pid: 9, layer: 25, bounds: frame, alpha: 0), editor]))
        #expect(!unobstructed([]))
        #expect(!unobstructed([Window(pid: 7, layer: 101, bounds: CGRect(x: 40, y: 5, width: 200, height: 300)), editor]))
        #expect(!unobstructed([Window(pid: 9, layer: 3, bounds: CGRect(x: 0, y: 0, width: 300, height: 200)), editor]))
        #expect(!unobstructed([Window(pid: 9, layer: 0, bounds: frame), editor]))
        #expect(!unobstructed([Window(pid: 7, layer: 0, bounds: frame.offsetBy(dx: 30, dy: 0))]))
    }

    @MainActor @Test func aMenuOverTheGreenButtonGetsTheClick() async throws {
        let menu = GreenMaximizeClick.Window(
            pid: GreenMaximizeProbe.pid, layer: 101, bounds: CGRect(x: 40, y: 5, width: 200, height: 300))
        let probe = GreenMaximizeProbe(windows: [menu, GreenMaximizeProbe.editor])
        let rig = try TinykastTapRig("green-maximize-menu", switches: GreenMaximizeAddon.switches)
        let module = GreenMaximizeModule(context: rig.context, environment: probe.environment)
        module.start()
        defer { module.stop(reason: .disabled) }
        let handler = try GreenMaximizeProbe.handler(rig)
        await probe.drain(rig)

        let underMenu = try [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp].map {
            handler($0, try GreenMaximizeProbe.mouse($0, at: CGPoint(x: 55, y: 17)))
        }
        #expect(underMenu == [.pass, .pass, .pass])

        probe.windows = [GreenMaximizeProbe.editor]
        let direct = try [CGEventType.mouseMoved, .leftMouseDown].map {
            handler($0, try GreenMaximizeProbe.mouse($0, at: CGPoint(x: 56, y: 17)))
        }
        #expect(direct == [.swallow, .swallow])
    }

    @MainActor @Test func aPointerRestingInTheCornerReadsNothingUntilItMovesOrClicks() async throws {
        let probe = GreenMaximizeProbe(windows: [GreenMaximizeProbe.editor])
        let rig = try TinykastTapRig("green-maximize-rest", switches: GreenMaximizeAddon.switches)
        let module = GreenMaximizeModule(context: rig.context, environment: probe.environment)
        module.start()
        defer { module.stop(reason: .disabled) }
        let handler = try GreenMaximizeProbe.handler(rig)
        await probe.drain(rig)
        #expect(probe.reads == [1, 0])

        func move(_ point: CGPoint) throws -> TinykastTapVerdict {
            probe.mouse = point
            return handler(.mouseMoved, try GreenMaximizeProbe.mouse(.mouseMoved, at: point))
        }
        #expect(try move(CGPoint(x: 55, y: 17)) == .swallow)
        await probe.drain(rig)
        #expect(probe.reads == [1, 1])

        #expect(try move(CGPoint(x: 56, y: 17)) == .swallow)
        #expect(try move(CGPoint(x: 56, y: 17)) == .swallow)
        await probe.drain(rig)
        await probe.drain(rig)
        #expect(probe.reads == [1, 1])

        let click = try [CGEventType.leftMouseDown, .leftMouseUp].map {
            handler($0, try GreenMaximizeProbe.mouse($0, at: CGPoint(x: 80, y: 20)))
        }
        #expect(click == [.pass, .pass])
        await probe.drain(rig)
        #expect(probe.reads == [1, 2])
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
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        let zone = GreenMaximizeClick.PointerGate.zone(bounds: window, layer: 0)
        #expect(zone.map { !$0.isEmpty && $0.origin == window.origin && window.contains($0) } == true)
        #expect(GreenMaximizeClick.PointerGate.zone(bounds: window, layer: 25) == nil)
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

/// A front app with one window whose green button sits at the top left, read without Accessibility.
final class GreenMaximizeProbe: Sendable {
    static let pid: pid_t = 999_999
    static let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
    static let editor = GreenMaximizeClick.Window(pid: pid, layer: 0, bounds: frame)

    private struct State {
        var windows: [GreenMaximizeClick.Window]
        var mouse = CGPoint(x: 400, y: 300)
        var focused = 0
        var pointer = 0
    }

    private let state: Mutex<State>
    private let refreshQueue = DispatchQueue(label: "tinykast.tests.green-maximize.refresh")
    private let pointerQueue = DispatchQueue(label: "tinykast.tests.green-maximize.pointer")

    init(windows: [GreenMaximizeClick.Window]) { state = Mutex(State(windows: windows)) }

    var windows: [GreenMaximizeClick.Window] {
        get { state.withLock { $0.windows } }
        set { state.withLock { $0.windows = newValue } }
    }

    var mouse: CGPoint {
        get { state.withLock { $0.mouse } }
        set { state.withLock { $0.mouse = newValue } }
    }

    /// Focused-window reads, then reads under the pointer.
    var reads: [Int] { state.withLock { [$0.focused, $0.pointer] } }

    @MainActor var environment: GreenMaximizeModule.Environment {
        var environment = GreenMaximizeModule.Environment()
        environment.notifications = NotificationCenter()
        environment.frontmost = { (Self.pid, "com.example.editor") }
        environment.bundleID = { $0 == Self.pid ? "com.example.editor" : nil }
        environment.mouse = { [self] in mouse }
        environment.windows = { [self] in windows }
        environment.focused = { [self] _, _, _, _ in
            state.withLock { $0.focused += 1 }
            return Self.result
        }
        environment.underPointer = { [self] _ in
            state.withLock { $0.pointer += 1 }
            return (Self.pid, Self.result)
        }
        environment.refreshQueue = refreshQueue
        environment.pointerQueue = pointerQueue
        return environment
    }

    private static var result: GreenMaximizeRefresh.Result {
        GreenMaximizeRefresh.Result(
            window: AXUIElementCreateApplication(pid), observer: nil,
            rect: CGRect(x: 50, y: 10, width: 14, height: 14), frame: frame)
    }

    /// Every hop is main, worker, main: each round lets one more through.
    @MainActor func drain(_ rig: TinykastTapRig) async {
        for _ in 0..<3 {
            await rig.settle(rounds: 1)
            refreshQueue.sync {}
            pointerQueue.sync {}
        }
        await rig.settle()
    }

    @MainActor static func handler(_ rig: TinykastTapRig) throws -> TinykastTap.Synchronous {
        let tap = try #require(rig.context.wantedTaps.first?.tap)
        guard case .synchronous(let handler) = tap.handler else { throw CancellationError() }
        return handler
    }

    static func mouse(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
        let event = try #require(
            CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
        event.flags = []
        return event
    }
}
