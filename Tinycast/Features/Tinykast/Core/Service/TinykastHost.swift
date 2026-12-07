import Foundation
import Observation

/// Turns the registered add-ons plus the switch state into running modules and live commands.
@MainActor
@Observable
final class TinykastHost {
    /// One registered add-on and the context the host keeps for it.
    struct Slot: Identifiable {
        let addon: any TinykastAddon.Type
        let context: TinykastContext

        var id: ObjectIdentifier { ObjectIdentifier(addon) }
    }

    let switchStore: TinykastSwitchStore
    let values: TinykastValueStore
    let tapHub: TinykastTapHub
    private(set) var slots: [Slot] = []
    /// The enabled commands the launcher lists; an unavailable one keeps only its shortcut.
    private(set) var launcherCommands: [TinykastCommand] = []
    @ObservationIgnored var onLauncherCommandsChanged: (([TinykastCommand]) -> Void)?
    @ObservationIgnored private let feedback: TinykastFeedback
    @ObservationIgnored private var enabled: Set<String> = []
    @ObservationIgnored private var isRunning = false

    init(
        addons: [any TinykastAddon.Type], defaults: UserDefaults,
        feedback: TinykastFeedback = TinykastFeedback(), services: TinykastServices = TinykastServices(),
        tapHub: TinykastTapHub? = nil, windows: TinykastWindowHooks = TinykastWindowHooks(),
        runTool: @escaping TinykastToolRunner = ToolLocator.noTool,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        let store = TinykastSwitchStore(defaults: defaults, switches: addons.flatMap { $0.switches })
        let values = TinykastValueStore(defaults: defaults)
        let hub = tapHub ?? .unavailable
        switchStore = store
        self.values = values
        self.tapHub = hub
        self.feedback = feedback
        slots = addons.map { addon in
            Slot(
                addon: addon,
                context: TinykastContext(
                    switchStore: store, values: values, feedback: feedback, services: services, hub: hub,
                    windows: windows, runTool: runTool, now: now,
                    onTapsChanged: { [weak self] in self?.applyTaps() },
                    onCommandsChanged: { [weak self] in self?.publishCommands() }))
        }
        store.onChange = { [weak self] in self?.reconcile() }
    }

    var switches: [TinykastSwitch] { slots.flatMap { $0.addon.switches } }
    var commands: [TinykastCommand] { slots.flatMap { $0.addon.commands } }

    func name(ofCommand entryID: String) -> String? { commands.first { $0.id == entryID }?.name }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        for slot in slots { slot.addon.hostStarted(slot.context) }
        reconcile()
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        apply([], reason: .terminating)
    }

    /// False when the id is no enabled add-on command.
    @discardableResult
    func run(entryID: String) -> Bool {
        for slot in slots {
            guard let command = slot.addon.commands.first(where: { $0.id == entryID }) else { continue }
            guard enabled.contains(command.switchID) else { return false }
            command.run(slot.context)
            return true
        }
        return false
    }

    /// A shortcut's or a link's run: an off command says so rather than doing nothing.
    func press(entryID: String) {
        guard !run(entryID: entryID), let name = name(ofCommand: entryID) else { return }
        feedback.message(String(localized: "\(name) is off", table: "Tinykast"), .neutral)
    }

    /// False for a link outside the add-on corner, which the app's own handling then takes.
    func open(_ url: URL, scheme: String) -> Bool {
        let foreign = url.scheme?.lowercased() != scheme
        let corner = url.host(percentEncoded: false)?.lowercased() == TinykastLink.host
        guard foreign ? !corner : TinykastLink.claims(url, scheme: scheme) else { return false }
        guard let (slot, switchID) = slots.lazy.compactMap({ slot in slot.addon.claim(url).map { (slot, $0) } }).first
        else {
            guard url.isFileURL || !foreign else { return false }
            feedback.message(String(localized: "No add-on opens this link", table: "Tinykast"), .danger)
            return true
        }
        guard enabled.contains(switchID), let module = slot.context.module else {
            let title = switches.first { $0.id == switchID }?.title ?? slot.addon.section.title
            feedback.message(String(localized: "\(title) is off", table: "Tinykast"), .neutral)
            return true
        }
        if !module.open(url) {
            feedback.message(String(localized: "No add-on opens this link", table: "Tinykast"), .danger)
        }
        return true
    }

    /// True when an add-on brought a window of its own forward, so the palette stays away.
    func focusExisting() -> Bool {
        slots.contains { $0.context.module?.focusExisting() == true }
    }

    func prepareForTermination() async {
        for slot in slots { await slot.context.module?.prepareForTermination() }
    }

    private func reconcile() {
        guard isRunning else { return }
        apply(Set(switches.map(\.id).filter(switchStore.isEnabled)), reason: .disabled)
    }

    private func apply(_ now: Set<String>, reason: TinykastStopReason) {
        let changed = now != enabled
        enabled = now
        var started: Set<ObjectIdentifier> = []
        for slot in slots {
            let wanted = slot.addon.switches.contains { now.contains($0.id) }
            if !wanted, let module = slot.context.module {
                module.stop(reason: reason)
                slot.context.detach()
            } else if wanted, slot.context.module == nil, let module = slot.addon.makeModule(slot.context) {
                slot.context.attach(module)
                module.start()
                started.insert(slot.id)
            }
        }
        applyTaps()
        publishCommands()
        guard changed else { return }
        for slot in slots where !started.contains(slot.id) { slot.context.module?.switchesChanged() }
    }

    private func applyTaps() {
        let wanted = slots.flatMap { $0.context.wantedTaps }.filter { enabled.contains($0.tap.switchID) }
        tapHub.setSubscribers(wanted.map { (id: $0.token, tap: $0.tap) })
    }

    private func publishCommands() {
        let unavailable = slots.reduce(into: Set<String>()) { $0.formUnion($1.context.unavailableCommands) }
        let listed = commands.filter { enabled.contains($0.switchID) && !unavailable.contains($0.id) }
        guard listed.map(\.id) != launcherCommands.map(\.id) else { return }
        launcherCommands = listed
        onLauncherCommandsChanged?(listed)
    }
}
