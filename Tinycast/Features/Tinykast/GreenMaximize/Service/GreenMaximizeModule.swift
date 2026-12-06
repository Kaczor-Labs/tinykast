import AppKit
@preconcurrency import ApplicationServices
import Synchronization

@MainActor
final class GreenMaximizeModule: TinykastModule {
    /// What the module reads from the system; a suite swaps in its own.
    struct Environment {
        typealias Focused = @Sendable (pid_t, AXUIElement?, AXObserverCallback, UInt) -> GreenMaximizeRefresh.Result?
        var notifications = NSWorkspace.shared.notificationCenter
        var frontmost: @MainActor () -> (pid: pid_t, bundleID: String?)? = {
            NSWorkspace.shared.frontmostApplication.map { ($0.processIdentifier, $0.bundleIdentifier) }
        }
        var bundleID: @MainActor (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        var mouse: @MainActor () -> CGPoint = {
            let mouse = NSEvent.mouseLocation
            return CGPoint(x: mouse.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - mouse.y)
        }
        var windows: @Sendable () -> [GreenMaximizeClick.Window] = GreenMaximizeRefresh.windows
        var focused: Focused = { GreenMaximizeRefresh.read(pid: $0, observed: $1, callback: $2, context: $3) }
        var underPointer: @Sendable (CGPoint) -> (pid_t, GreenMaximizeRefresh.Result)? =
            GreenMaximizeRefresh.underPointer
        var refreshQueue = DispatchQueue(label: "tinykast.green-maximize.refresh")
        var pointerQueue = DispatchQueue(label: "tinykast.green-maximize.pointer")
    }

    private struct Snapshot: Sendable {
        let rect: CGRect
        let pid: pid_t
        let bundleID: String
        let generation: UUID
        let target: GreenMaximizeRefresh.Result
    }

    private struct TapState: Sendable {
        var snapshot: Snapshot?
        var pointerSnapshot: Snapshot?
        var pointerGate = GreenMaximizeClick.PointerGate()
        var exclusions: Set<String> = []
        var click = GreenMaximizeClick.Session()
    }

    private final class SharedState: Sendable {
        let value = Mutex(TapState())
    }

    private let context: TinykastContext
    private let environment: Environment
    private let shared = SharedState()
    private var subscription: UUID?
    private var valuesToken: UUID?
    private var observers: [NotificationToken] = []
    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var window: AXUIElement?
    private var memory: GreenMaximizeEngine.Memory?
    private var memoryWindow: AXUIElement?
    private var generation = UUID()
    private var exclusions: Set<String> = []
    private var refreshID: UUID?
    private var refreshAgain = false
    private var pointerID: UUID?
    private var pointerPoint: CGPoint?

    nonisolated private static let observerCallback: AXObserverCallback = { _, _, _, context in
        guard let context else { return }
        let owner = Unmanaged<GreenMaximizeModule>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.refresh() }
    }

    init(context: TinykastContext, environment: Environment = Environment()) {
        self.context = context
        self.environment = environment
    }

    func start() {
        guard subscription == nil else { return }
        let workspace = environment.notifications
        observers = [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification]
            .map { name in
                NotificationToken(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.refresh() }
                }, center: workspace)
            }
        valuesToken = context.values.observe { [weak self] in self?.refresh() }
        subscription = context.subscribe(TinykastTap(
            switchID: GreenMaximizeAddon.switchID,
            mask: TinykastTapPolicy.mask(for: [.leftMouseDown, .leftMouseUp, .mouseMoved, .leftMouseDragged]),
            handler: .synchronous { [shared, windows = environment.windows, weak self] type, event in
                let point = event.location
                if type == .mouseMoved || type == .leftMouseUp {
                    // A drag that ends may have moved a window, so its corner is located again.
                    let changed = shared.value.withLock { value in
                        let changed = value.pointerGate.moved(to: point)
                        if changed { value.pointerSnapshot = nil }
                        return changed || type == .leftMouseUp
                    }
                    if changed { DispatchQueue.main.async { [weak self] in self?.refreshPointer(point) } }
                }
                let kind: GreenMaximizeClick.Event =
                    switch type {
                    case .leftMouseDown: .down
                    case .leftMouseUp: .up
                    case .leftMouseDragged: .drag
                    default: .move
                    }
                var snapshot: Snapshot?
                if kind == .down || kind == .move {
                    let (pointer, frontmost, exclusions) = shared.value.withLock {
                        ($0.pointerSnapshot, $0.snapshot, $0.exclusions)
                    }
                    var onScreen: [GreenMaximizeClick.Window]?
                    snapshot = GreenMaximizeClick.target(pointer: pointer, frontmost: frontmost) {
                        guard
                            GreenMaximizeClick.intercept(
                                point: point, rect: $0.rect, option: event.flags.contains(.maskAlternate),
                                bundleID: $0.bundleID, exclusions: exclusions)
                        else { return false }
                        let list = onScreen ?? windows()
                        onScreen = list
                        return GreenMaximizeClick.unobstructed(
                            point: point, pid: $0.pid, frame: $0.target.frame, windows: list)
                    }
                }
                let decision = shared.value.withLock { $0.click.decide(kind, hit: snapshot != nil) }
                if decision.maximize, let snapshot {
                    DispatchQueue.main.async { [weak self] in self?.maximize(snapshot) }
                }
                return decision.swallow ? .swallow : .pass
            },
            reset: { [shared] in shared.value.withLock { $0.click = GreenMaximizeClick.Session() } }))
        refresh()
    }

    func stop() {
        guard let subscription else { return }
        context.unsubscribe(subscription)
        self.subscription = nil
        if let valuesToken { context.values.removeObserver(valuesToken) }
        valuesToken = nil
        shared.value.withLock { $0 = TapState() }
        observers = []
        clearObserver()
        window = nil
        memory = nil
        memoryWindow = nil
        generation = UUID()
        refreshID = nil
        refreshAgain = false
        pointerID = nil
        pointerPoint = nil
    }

    private func clearObserver() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        observedPID = nil
    }

    private func refresh() {
        guard subscription != nil else { return }
        refreshPointer(environment.mouse())
        guard refreshID == nil else {
            refreshAgain = true
            return
        }
        exclusions = GreenMaximizeAddon.exclusions(in: context.values)
        shared.value.withLock { $0.exclusions = exclusions }
        guard context.isAccessibilityTrusted, let app = environment.frontmost(),
            let bundleID = app.bundleID, !exclusions.contains(bundleID)
        else {
            shared.value.withLock { $0.snapshot = nil }
            return
        }
        let id = UUID()
        refreshID = id
        let pid = app.pid
        let observed = observer != nil && observedPID == pid ? window : nil
        let owner = UInt(bitPattern: Unmanaged.passUnretained(self).toOpaque())
        let focused = environment.focused
        environment.refreshQueue.async { [weak self, observed = observed.map(Handle.init)] in
            let result = focused(pid, observed?.element, Self.observerCallback, owner)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.refreshID == id else { return }
                self.refreshID = nil
                if self.environment.frontmost()?.pid == pid {
                    self.publish(result, pid: pid, bundleID: bundleID)
                } else {
                    self.shared.value.withLock { $0.snapshot = nil }
                }
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refresh()
                }
            }
        }
    }

    // An AX handle is a CF value; this one is only compared on the worker, never messaged.
    private struct Handle: @unchecked Sendable {
        let element: AXUIElement
    }

    private func publish(_ result: GreenMaximizeRefresh.Result?, pid: pid_t, bundleID: String) {
        guard let result else {
            shared.value.withLock { $0.snapshot = nil }
            return
        }
        let focused = result.window
        if window.map({ !CFEqual($0, focused) }) ?? true || observedPID != pid { clearObserver() }
        window = focused
        if observer == nil, let newObserver = result.observer {
            observer = newObserver
            observedPID = pid
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
        }
        let snapshot = Snapshot(
            rect: result.rect, pid: pid, bundleID: bundleID, generation: generation, target: result)
        shared.value.withLock { $0.snapshot = snapshot }
    }

    private func maximize(_ snapshot: Snapshot) {
        guard subscription != nil, snapshot.generation == generation, !exclusions.contains(snapshot.bundleID)
        else { return }
        let window = snapshot.target.window
        guard !AXWindowAccess.isFullScreen(window), let current = AXWindowAccess.frame(of: window) else { return }
        if memoryWindow.map({ !CFEqual($0, window) }) ?? true { memory = nil }
        memoryWindow = window
        let screens = NSScreen.screens
        let geometry = AXGeometry(screens: screens)
        let overlap = { (screen: NSScreen) -> CGFloat in
            let shared = geometry.flip(screen.frame).intersection(current)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        guard let screen = screens.max(by: { overlap($0) < overlap($1) }) else { return }
        let visible = geometry.flip(screen.visibleFrame)
        let gap = CGFloat(UserDefaults.standard.integer(forKey: AppSettingsKey.windowGap.rawValue))
        let canvas = WindowPlacementEngine.canvas(visible, gap: WindowPlacementEngine.sanitizedGap(gap, in: visible))
        guard let target = GreenMaximizeEngine.target(current: current, visible: canvas, memory: memory)
        else { return }
        let restore = AXWindowAccess.suppressEnhancedUserInterface(
            on: AXWindowAccess.application(for: snapshot.pid, timeout: GreenMaximizeRefresh.timeout))
        defer {
            restore()
            refresh()
        }
        guard
            let applied = AXWindowAccess.write(
                target, anchor: .centered, to: window, current: current, canResize: true, canvas: nil)
        else { return }
        memory = GreenMaximizeEngine.memory(original: current, requested: target, applied: applied)
    }

    private func refreshPointer(_ point: CGPoint) {
        guard subscription != nil else { return }
        pointerPoint = point
        let (inside, changed) = refreshPointerZones(at: point)
        // A query in flight read the old zone; its rect may belong to a window that has since moved.
        if changed { pointerID = nil }
        guard inside else {
            shared.value.withLock { $0.pointerSnapshot = nil }
            return
        }
        guard pointerID == nil, context.isAccessibilityTrusted else { return }
        let id = UUID()
        pointerID = id
        environment.pointerQueue.async { [weak self, underPointer = environment.underPointer] in
            let result = underPointer(point)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pointerID == id else { return }
                self.pointerID = nil
                var snapshot: Snapshot?
                let stillInside = self.shared.value.withLock { $0.pointerGate.zone != nil }
                if stillInside, self.pointerPoint == point, let (pid, result) = result,
                    let bundleID = self.environment.bundleID(pid),
                    !self.exclusions.contains(bundleID)
                {
                    snapshot = Snapshot(
                        rect: result.rect, pid: pid, bundleID: bundleID, generation: self.generation,
                        target: result)
                }
                self.shared.value.withLock { $0.pointerSnapshot = snapshot }
                if let latest = self.pointerPoint, latest != point { self.refreshPointer(latest) }
            }
        }
    }

    private func refreshPointerZones(at point: CGPoint) -> (inside: Bool, changed: Bool) {
        let zones = environment.windows().compactMap {
            GreenMaximizeClick.PointerGate.zone(bounds: $0.bounds, layer: $0.layer)
        }
        return shared.value.withLock { value in
            let changed = value.pointerGate.replace(zones: zones, at: point)
            if changed { value.pointerSnapshot = nil }
            return (value.pointerGate.zone != nil, changed)
        }
    }
}
