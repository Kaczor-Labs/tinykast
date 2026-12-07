import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import Tinycast

/// What a handler on the tap thread did, in order.
final class TinykastTapRecorder: Sendable {
    private let log = Mutex<[String]>([])

    var entries: [String] { log.withLock { $0 } }

    func note(_ entry: String) { log.withLock { $0.append(entry) } }
}

/// An uptime clock a suite moves by hand, readable from any thread, and a timer that waits for a tick.
final class TinykastTestClock: Sendable {
    private struct State {
        var now: TimeInterval
        var permits = 0
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var pauses = 0
    }

    private let state: Mutex<State>

    init(_ now: TimeInterval = 100) { state = Mutex(State(now: now)) }

    var now: TimeInterval {
        get { state.withLock { $0.now } }
        set { state.withLock { $0.now = newValue } }
    }

    /// How often a timer asked to wait; zero means none was ever armed.
    var pauses: Int { state.withLock { $0.pauses } }

    func advance(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }

    func tick() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, any Error>? in
            guard let id = state.waiters.keys.first else {
                state.permits += 1
                return nil
            }
            return state.waiters.removeValue(forKey: id)
        }
        waiter?.resume()
    }

    /// Waits for a tick, or throws once its task is cancelled.
    func pause() async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let proceed = state.withLock { state -> Bool in
                    state.pauses += 1
                    guard state.permits == 0 else {
                        state.permits -= 1
                        return true
                    }
                    state.waiters[id] = continuation
                    return false
                }
                if proceed {
                    continuation.resume()
                } else if Task.isCancelled {
                    state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
}

/// Records what a module would put on its pill, and lets a test wait for one.
@MainActor
final class TinykastRecordingPill<Content: Sendable>: TinykastPillPresenting {
    private(set) var shown: [Content] = []
    private(set) var dismissals = 0
    private let stream = AsyncStream<Content>.makeStream()

    func show(_ content: Content) {
        shown.append(content)
        stream.continuation.yield(content)
    }

    func dismiss() { dismissals += 1 }

    /// The first content not yet handed to a test that `pick` turns into a value.
    func take<Value>(_ pick: (Content) -> Value?) async -> Value? {
        for await content in stream.stream {
            if let value = pick(content) { return value }
        }
        return nil
    }
}

/// The shared hub on fake sessions, with one add-on context wired to it as the host wires its own.
@MainActor
final class TinykastTapRig {
    final class Session: TinykastTapSession {
        let mask: CGEventMask
        let options: CGEventTapOptions
        let router: TinykastTapRouter
        private(set) var isRunning = true
        private(set) var stops = 0

        init(_ request: TinykastTapSessionRequest) {
            mask = request.mask
            options = request.options
            router = request.router
        }

        func stop() {
            stops += 1
            isRunning = false
        }

        /// What the tap thread does once macOS refuses to re-enable its tap.
        func end() {
            isRunning = false
            router.ended()
        }
    }

    private final class WatchToken {}

    static let syntheticTag: Int64 = 0x7E57

    var trusted = true
    var clock: TimeInterval = 100
    var startsOnConsole = true
    private(set) var sessions: [Session] = []
    private(set) var scheduledDelays: [TimeInterval] = []
    private(set) var messages: [String] = []
    private var pending: [@MainActor () -> Void] = []
    private weak var watchToken: WatchToken?
    let scratch: ScratchDefaults
    let switchStore: TinykastSwitchStore
    let values: TinykastValueStore

    private(set) lazy var hub: TinykastTapHub = TinykastTapHub(
        TinykastTapHub.Environment(
            syntheticTag: Self.syntheticTag,
            isTrusted: { [unowned self] in self.trusted },
            makeSession: { [unowned self] request in
                let session = Session(request)
                self.sessions.append(session)
                return session
            },
            watch: { [unowned self] _ in
                let token = WatchToken()
                self.watchToken = token
                return TinykastTapWatch(token: token, sessionActive: self.startsOnConsole)
            },
            uptime: { [unowned self] in self.clock },
            schedule: { [unowned self] delay, work in
                self.scheduledDelays.append(delay)
                self.pending.append(work)
            }))

    private(set) lazy var context: TinykastContext = {
        var feedback = TinykastFeedback()
        feedback.message = { [unowned self] text, _ in self.messages.append(text) }
        return TinykastContext(
            switchStore: switchStore, values: values, feedback: feedback, hub: hub,
            now: { Date(timeIntervalSince1970: 0) },
            onTapsChanged: { [unowned self] in
                self.hub.setSubscribers(self.context.wantedTaps.map { (id: $0.token, tap: $0.tap) })
            },
            onCommandsChanged: {})
    }()

    /// Every switch passed in starts enabled.
    init(_ label: String, switches: [TinykastSwitch] = []) throws {
        scratch = try ScratchDefaults(label)
        switchStore = TinykastSwitchStore(defaults: scratch.defaults, switches: switches)
        values = TinykastValueStore(defaults: scratch.defaults)
        for item in switches { switchStore.set(item.id, on: true) }
    }

    /// The hub's observers are held by it alone, so they are gone once it lets go.
    var isWatchAlive: Bool { watchToken != nil }

    func runScheduled() {
        let due = pending
        pending = []
        for work in due { work() }
    }

    /// Lets everything already queued for the main actor run; a handler's own hop needs a round too.
    func settle(rounds: Int = 3) async {
        for _ in 0..<rounds {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    static func key(
        _ code: Int64, down: Bool = true, flags: CGEventFlags = [], isRepeat: Bool = false, tag: Int64 = 0
    ) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        event.setIntegerValueField(.eventSourceUserData, value: tag)
        return event
    }

    /// One key event through the live session's router, as the tap thread would send it.
    @discardableResult
    func press(
        _ code: Int64, down: Bool = true, flags: CGEventFlags = [], isRepeat: Bool = false, tag: Int64 = 0
    ) throws -> TinykastTapRouter.Outcome {
        let session = try #require(sessions.last)
        let event = try Self.key(code, down: down, flags: flags, isRepeat: isRepeat, tag: tag)
        return session.router.receive(type: down ? .keyDown : .keyUp, event: event)
    }
}
