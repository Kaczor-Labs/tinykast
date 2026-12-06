import AppKit
import Carbon.HIToolbox
import Synchronization

@MainActor
final class QuitProtectionModule: TinykastModule {
    static let tickInterval = Duration.milliseconds(50)

    private struct Action: Sendable {
        let target: QuitProtectionEngine.Target
        let keyCode: UInt16
    }

    private struct Snapshot: Sendable {
        let actions: [Action]
        let deadline: TimeInterval?
    }

    private struct Session: Sendable {
        var engine = QuitProtectionEngine()
        var target: QuitProtectionEngine.Target?
        var characters: [UInt16: String] = [:]
        var keyCode: UInt16 = 12
        var actions: [Action] = []

        /// Whether to swallow the event, and whether main has something new to do.
        mutating func consume(_ event: QuitProtectionEngine.Event, at time: TimeInterval) -> (Bool, Bool) {
            let deadline = engine.deadline
            let decision = engine.consume(event, at: time, target: target)
            if case .quit(let target) = decision { actions.append(Action(target: target, keyCode: keyCode)) }
            return (decision != .pass, !actions.isEmpty || engine.deadline != deadline)
        }

        mutating func drain(at time: TimeInterval) -> Snapshot {
            _ = consume(.tick, at: time)
            defer { actions = [] }
            return Snapshot(actions: actions, deadline: engine.deadline)
        }
    }

    private final class SharedSession: Sendable {
        let value = Mutex(Session())
    }

    private let context: TinykastContext
    private let system: QuitProtectionSystem
    private let session = SharedSession()
    private var subscription: UUID?
    private var valuesToken: UUID?
    private var generation = UUID()
    private var observers: [NotificationToken] = []
    private var ticker: Task<Void, Never>?

    init(context: TinykastContext, system: QuitProtectionSystem) {
        self.context = context
        self.system = system
    }

    func start() {
        guard subscription == nil else { return }
        reloadMode()
        relayout()
        refreshTarget()
        let generation = generation
        subscription = context.subscribe(TinykastTap(
            switchID: QuitProtectionAddon.switchID,
            mask: TinykastTapPolicy.mask(for: [.keyDown, .keyUp, .flagsChanged]),
            handler: .synchronous { [session, uptime = system.uptime, weak self] type, event in
                let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                let modifiers = Self.modifiers(event.flags)
                let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
                let (swallow, changed) = session.value.withLock { session in
                    let key = QuitProtectionEngine.Key(code: code, commandCharacter: session.characters[code])
                    switch type {
                    case .keyDown:
                        session.keyCode = code
                        return session.consume(.keyDown(key, modifiers, isRepeat: isRepeat), at: uptime())
                    case .keyUp: return session.consume(.keyUp(key), at: uptime())
                    case .flagsChanged: return session.consume(.modifiersChanged(modifiers), at: uptime())
                    default: return (false, false)
                    }
                }
                if changed { Task { @MainActor [weak self] in self?.update(generation: generation) } }
                return swallow ? .swallow : .pass
            },
            reset: { [weak self] in self?.resetSession() }
        ))
        valuesToken = context.values.observe { [weak self] in
            self?.reloadMode()
            self?.update(generation: generation)
        }
        let workspace = system.workspaceNotifications()
        let inputSources = DistributedNotificationCenter.default()
        observers = [
            NotificationToken(
                workspace.addObserver(
                    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.appActivated() }
                }, center: workspace),
            NotificationToken(
                inputSources.addObserver(
                    forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                    object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.relayout() }
                }, center: inputSources),
        ]
    }

    func stop() {
        generation = UUID()
        ticker?.cancel()
        ticker = nil
        if let subscription { context.unsubscribe(subscription) }
        subscription = nil
        if let valuesToken { context.values.removeObserver(valuesToken) }
        valuesToken = nil
        observers = []
        session.value.withLock { $0 = Session() }
    }

    private nonisolated static func modifiers(_ flags: CGEventFlags) -> QuitProtectionEngine.Modifiers {
        let pairs: [(CGEventFlags, QuitProtectionEngine.Modifiers)] = [
            (.maskCommand, .command), (.maskShift, .shift), (.maskAlternate, .option), (.maskControl, .control),
        ]
        return pairs.reduce(into: []) { if flags.contains($1.0) { $0.insert($1.1) } }
    }

    private func reloadMode() {
        let mode = QuitProtectionAddon.mode(in: context.values)
        session.value.withLock { $0.engine.mode = mode }
    }

    private func relayout() {
        let characters = (0..<128).reduce(into: [UInt16: String]()) { result, code in
            result[UInt16(code)] = system.commandCharacter(code)
        }
        session.value.withLock { $0.characters = characters }
    }

    private func refreshTarget() {
        let target = system.frontmost().flatMap {
            QuitProtectionPolicy.protects(bundleIdentifier: $0.bundleIdentifier) ? $0 : nil
        }
        session.value.withLock { $0.target = target }
    }

    func appActivated() {
        refreshTarget()
        let now = system.uptime()
        session.value.withLock { _ = $0.consume(.appActivated, at: now) }
        update(generation: generation)
    }

    private func resetSession() {
        session.value.withLock { session in
            session.engine.reset()
            session.actions = []
        }
        refreshTarget()
        update(generation: generation)
    }

    func update(generation: UUID? = nil) {
        guard generation ?? self.generation == self.generation else { return }
        let generation = self.generation
        let now = system.uptime()
        let snapshot = session.value.withLock { $0.drain(at: now) }
        for action in snapshot.actions { perform(action) }
        if snapshot.deadline == nil {
            ticker?.cancel()
            ticker = nil
        } else if ticker == nil {
            ticker = Task { [weak self, sleep = system.sleep] in
                while !Task.isCancelled {
                    try? await sleep(Self.tickInterval)
                    guard !Task.isCancelled, let self else { return }
                    self.update(generation: generation)
                }
            }
        }
    }

    private func perform(_ action: Action) {
        let pid = action.target.processIdentifier
        guard action.target == system.frontmost() else { return }
        switch QuitProtectionPolicy.route(bundleIdentifier: action.target.bundleIdentifier) {
        case .replay: system.replay(pid, action.keyCode)
        case .terminate: if !system.terminate(pid) { system.replay(pid, action.keyCode) }
        }
    }
}
