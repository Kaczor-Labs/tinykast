import AppKit
import Carbon.HIToolbox
import Synchronization

/// Finder's ⌘X then ⌘V as a move, and ⌘V with a copied image saved as a file: two taps.
@MainActor
final class FinderToolsModule: TinykastModule {
    private final class SharedPolicy: Sendable {
        let value = Mutex(FinderToolsPolicy())
    }

    /// Long enough for Finder's own ⌘C to land before the cut is checked against the clipboard.
    static let cutConfirmDelay: Duration = .milliseconds(250)

    let images: PasteImageController
    private let context: TinykastContext
    private let system: FinderToolsSystem
    private let policy = SharedPolicy()
    private var subscriptions: [UUID] = []
    private var observers: [NotificationToken] = []
    private var generation = UUID()
    private var queue: [FinderToolsPolicy.Request] = []
    private(set) var worker: Task<Void, Never>?
    private(set) var confirmation: Task<Void, Never>?

    init(context: TinykastContext, system: FinderToolsSystem, images: PasteImageSystem) {
        self.context = context
        self.system = system
        self.images = PasteImageController(context: context, system: images)
    }

    var hasPendingCut: Bool { policy.value.withLock { $0.hasPendingCut } }

    func start() {
        guard subscriptions.isEmpty else { return }
        relayout()
        refreshFrontmost()
        // Cut and paste subscribes first, so its handler has taken a ⌘V before the image handler asks.
        subscriptions = [
            context.subscribe(TinykastTap(
                switchID: FinderToolsAddon.cutPasteSwitchID, mask: TinykastTapPolicy.mask(for: [.keyDown, .keyUp]),
                handler: .synchronous(handler()), reset: { [policy] in policy.value.withLock { $0.reset() } })),
            context.subscribe(images.start(cutHolds: { [policy] code in policy.value.withLock { $0.holds(code) } })),
        ]
        observers = [
            observe(NSWorkspace.didActivateApplicationNotification, in: NSWorkspace.shared.notificationCenter) {
                $0.applicationActivated()
            },
            observe(
                Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                in: DistributedNotificationCenter.default()
            ) { $0.relayout() },
        ]
    }

    func stop() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        confirmation?.cancel()
        confirmation = nil
        queue = []
        subscriptions.forEach(context.unsubscribe)
        subscriptions = []
        observers = []
        policy.value.withLock { $0 = FinderToolsPolicy() }
        images.stop()
    }

    private func observe(
        _ name: Notification.Name, in center: NotificationCenter,
        _ action: @escaping @MainActor @Sendable (FinderToolsModule) -> Void
    ) -> NotificationToken {
        NotificationToken(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }, center: center)
    }

    /// Moves the tap's requests onto the main queue and works through them one at a time.
    func pump() {
        queue += policy.value.withLock { $0.takeRequests() }
        guard worker == nil, !queue.isEmpty else { return }
        let generation = generation
        worker = Task { [weak self] in await self?.drain(generation: generation) }
    }

    private func drain(generation: UUID) async {
        while generation == self.generation, !queue.isEmpty {
            let request = queue.removeFirst()
            let chain = await system.focus(request.pid)
            guard generation == self.generation else { return }
            apply(request, focus: system.frontmostFinderPID() == request.pid ? FinderToolsFocus(chain: chain) : nil)
        }
        if generation == self.generation { worker = nil }
    }

    private func apply(_ request: FinderToolsPolicy.Request, focus: FinderToolsFocus?) {
        let trusted = context.isAccessibilityTrusted
        let changeCount = system.changeCount()
        let hasFiles = request.action == .paste && system.fileCount() > 0
        let (outcome, keys, epoch) = policy.value.withLock { policy in
            if !trusted { policy.forget() }
            let outcome = policy.resolve(
                request, focus: trusted ? focus : nil, changeCount: changeCount, hasFiles: hasFiles)
            return (outcome, (c: policy.keyCode(for: "c"), v: policy.keyCode(for: "v")), policy.epoch)
        }
        switch outcome {
        case .copy:
            system.post(request.pid, keys.c, .command)
            confirmCut(epoch: epoch)
        case .move: system.post(request.pid, keys.v, [.command, .option])
        case .replay: if let keyCode = request.keyCode { system.post(request.pid, keyCode, request.modifiers) }
        case .forward:
            if let keyCode = request.keyCode, let pid = system.frontmostPID() {
                system.post(pid, keyCode, request.modifiers)
            }
        case .drop: break
        }
    }

    /// The cut stands only once Finder's copy holds files at the predicted clipboard count.
    private func confirmCut(epoch: Int) {
        confirmation?.cancel()
        let generation = generation
        confirmation = Task { [weak self, system] in
            await system.sleep(Self.cutConfirmDelay)
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            confirmation = nil
            let (changeCount, files) = (system.changeCount(), system.fileCount())
            guard let count = policy.value.withLock({
                $0.confirmCut(epoch: epoch, changeCount: changeCount, fileCount: files)
            }) else { return }
            context.feedback.message(String(localized: "Items to move: \(count)", table: "Tinykast"), .neutral)
        }
    }

    private func handler() -> TinykastTap.Synchronous {
        { [policy, tag = system.syntheticTag, weak self] type, event in
            let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            let (verdict, queued) = policy.value.withLock { policy in
                let verdict: FinderToolsPolicy.Verdict = switch type {
                case .keyDown:
                    policy.keyDown(
                        code, Self.modifiers(event.flags),
                        isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
                        isSynthetic: event.getIntegerValueField(.eventSourceUserData) == tag)
                case .keyUp: policy.keyUp(code)
                default: .pass
                }
                return (verdict, policy.hasRequests)
            }
            if queued { Task { @MainActor [weak self] in self?.pump() } }
            return verdict == .swallow ? .swallow : .pass
        }
    }

    private nonisolated static func modifiers(_ flags: CGEventFlags) -> FinderToolsPolicy.Modifiers {
        var modifiers: FinderToolsPolicy.Modifiers = []
        if flags.contains(.maskCommand) { modifiers.insert(.command) }
        if flags.contains(.maskShift) { modifiers.insert(.shift) }
        if flags.contains(.maskAlternate) { modifiers.insert(.option) }
        if flags.contains(.maskControl) { modifiers.insert(.control) }
        return modifiers
    }

    func applicationActivated() {
        refreshFrontmost()
        images.refreshFinder()
        if !context.isAccessibilityTrusted { policy.value.withLock { $0.forget() } }
    }

    private func refreshFrontmost() {
        let pid = system.frontmostFinderPID()
        policy.value.withLock { $0.finderPID = pid }
    }

    private func relayout() {
        let characters = (0..<128).reduce(into: [UInt16: String]()) { result, code in
            result[UInt16(code)] = system.commandCharacter(code)
        }
        policy.value.withLock { $0.characters = characters }
        images.relayout()
    }
}
