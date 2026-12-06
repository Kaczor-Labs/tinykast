import CoreGraphics
import Foundation
import Observation

/// What the hub asks its session factory for; the live factory is `TinykastTapThread`.
struct TinykastTapSessionRequest {
    let mask: CGEventMask
    let options: CGEventTapOptions
    let router: TinykastTapRouter
}

/// One installed tap. The hub creates a new session whenever its mask or options change.
protocol TinykastTapSession: AnyObject {
    var mask: CGEventMask { get }
    var options: CGEventTapOptions { get }
    var router: TinykastTapRouter { get }
    var isRunning: Bool { get }
    func stop()
}

/// The observers the hub keeps while it has subscribers, and the login session as first read.
struct TinykastTapWatch {
    let token: AnyObject?
    let sessionActive: Bool
}

/// The one shared event tap: installed only while something subscribes, gone with the last.
@MainActor
@Observable
final class TinykastTapHub {
    struct Environment {
        let syntheticTag: Int64
        let isTrusted: @MainActor () -> Bool
        let makeSession: @MainActor (TinykastTapSessionRequest) -> any TinykastTapSession
        var watch: @MainActor (TinykastTapHub) -> TinykastTapWatch = { _ in .init(token: nil, sessionActive: true) }
        var uptime: @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var schedule: @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated(work) }
        }
    }

    /// Trust as last read; macOS announces no change, so `refreshPermission` rereads it.
    private(set) var isTrusted = false
    /// The tap is installed and enabled; when it drops on its own, each tap's `reset` runs.
    private(set) var isLive = false
    @ObservationIgnored private(set) var isWatching = false
    @ObservationIgnored private var watchToken: AnyObject?
    @ObservationIgnored private var sessionActive = true
    @ObservationIgnored private var taps: [UUID: TinykastTap] = [:]
    @ObservationIgnored private var activations: [UUID: UUID] = [:]
    @ObservationIgnored private var order: [UUID] = []
    @ObservationIgnored private var session: (any TinykastTapSession)?
    @ObservationIgnored private var sessionStarted: TimeInterval = 0
    @ObservationIgnored private var rebuildAttempt = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let environment: Environment

    init(_ environment: Environment) {
        self.environment = environment
    }

    /// Never trusted, so it never installs: what a host gets where no app runs, as in a suite.
    static var unavailable: TinykastTapHub {
        TinykastTapHub(Environment(syntheticTag: 0, isTrusted: { false }, makeSession: { InertSession($0) }))
    }

    var subscriberCount: Int { order.count }
    var eventMask: CGEventMask { order.reduce(0) { $0 | (taps[$1]?.mask ?? 0) } }

    /// The whole ordered list each time: synchronous handlers run in this order.
    func setSubscribers(_ subscribers: [(id: UUID, tap: TinykastTap)]) {
        // A returning caller id gets a new activation, so nothing queued for the old one lands.
        let previous = activations
        let active = subscribers.filter { $0.tap.mask != 0 }
            .map { (caller: $0.id, activation: previous[$0.id] ?? UUID(), tap: $0.tap) }
        activations = Dictionary(active.map { ($0.caller, $0.activation) }, uniquingKeysWith: { first, _ in first })
        taps = Dictionary(active.map { ($0.activation, $0.tap) }, uniquingKeysWith: { first, _ in first })
        order = active.map(\.activation)
        rebuildAttempt = 0
        reconcile()
    }

    func stop() { setSubscribers([]) }

    /// Restarts a tap that could not start for lack of trust; reading trust never prompts.
    func refreshPermission() {
        rebuildAttempt = 0
        reconcile()
    }

    func setSessionActive(_ active: Bool) {
        guard active != sessionActive else { return }
        sessionActive = active
        guard active else {
            // Its events are gone with the session, so every held key and click is forgotten.
            let ids = order
            endSession()
            resetSubscribers(ids)
            return
        }
        rebuildAttempt = 0
        reconcile()
    }

    private func reconcile() {
        let trusted = environment.isTrusted()
        if isTrusted != trusted { isTrusted = trusted }
        if order.isEmpty {
            watchToken = nil
            isWatching = false
            sessionActive = true
        } else if !isWatching {
            let watch = environment.watch(self)
            watchToken = watch.token
            sessionActive = watch.sessionActive
            isWatching = true
        }
        guard
            TinykastTapPolicy.shouldRun(hasSubscribers: !order.isEmpty, trusted: trusted, sessionActive: sessionActive)
        else {
            endSession()
            return
        }
        let consumers = order.compactMap { id -> TinykastTapRouter.Consumer? in
            guard let tap = taps[id] else { return nil }
            if case .synchronous(let handler) = tap.handler {
                return .init(id: id, mask: tap.mask, skipsSynthetic: tap.skipsSynthetic, synchronous: handler)
            }
            return .init(id: id, mask: tap.mask, skipsSynthetic: tap.skipsSynthetic, synchronous: nil)
        }
        let options = TinykastTapPolicy.options(hasSynchronousConsumers: consumers.contains { $0.synchronous != nil })
        let mask = eventMask
        if let session, session.mask == mask, session.options == options, session.router.isActive {
            session.router.update(consumers)
            return
        }
        endSession()
        generation += 1
        let current = generation
        let router = TinykastTapRouter(
            consumers: consumers, syntheticTag: environment.syntheticTag,
            onLost: { [weak self] ids, ended in
                DispatchQueue.main.async { [weak self] in self?.lost(ids, ended: ended, generation: current) }
            },
            onEvent: { [weak self] event, ids in
                // One FIFO keeps event order without moving a CGEvent across isolation.
                DispatchQueue.main.async { [weak self] in self?.deliver(event, to: ids, generation: current) }
            })
        sessionStarted = environment.uptime()
        session = environment.makeSession(TinykastTapSessionRequest(mask: mask, options: options, router: router))
        updateLive()
    }

    private func endSession() {
        session?.router.deactivate()
        session?.stop()
        session = nil
        updateLive()
    }

    private func updateLive() {
        let live = session?.isRunning == true
        if isLive != live { isLive = live }
    }

    private func deliver(_ event: TinykastTapEvent, to ids: [UUID], generation: Int) {
        guard generation == self.generation else { return }
        for id in ids {
            if case .observe(let handler) = taps[id]?.handler { handler(event) }
        }
    }

    private func lost(_ ids: [UUID], ended: Bool, generation: Int) {
        guard ended, generation == self.generation, session != nil else {
            resetSubscribers(ids)
            return
        }
        let lifetime = environment.uptime() - sessionStarted
        endSession()
        resetSubscribers(ids)
        if lifetime >= TinykastTapPolicy.stableLifetime { rebuildAttempt = 0 }
        guard let delay = TinykastTapPolicy.rebuildDelay(attempt: rebuildAttempt) else { return }
        rebuildAttempt += 1
        environment.schedule(delay) { [weak self] in
            // Anything that reconciled in between already decided, so this rebuild stands down.
            guard let self, self.generation == generation, self.session == nil else { return }
            self.reconcile()
        }
    }

    // By activation, not generation: a restart in between must not cost a survivor its reset.
    private func resetSubscribers(_ ids: [UUID]) {
        for id in ids { taps[id]?.reset?() }
    }
}

private final class InertSession: TinykastTapSession {
    let mask: CGEventMask
    let options: CGEventTapOptions
    let router: TinykastTapRouter
    let isRunning = false

    init(_ request: TinykastTapSessionRequest) {
        mask = request.mask
        options = request.options
        router = request.router
    }

    func stop() {}
}
