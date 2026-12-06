import Foundation
import Observation

/// The only door from an add-on to the app: one per add-on, owned by the host.
@MainActor
@Observable
final class TinykastContext {
    let switchStore: TinykastSwitchStore
    let preferences: TinykastPreferences
    let feedback: TinykastFeedback
    let now: @MainActor () -> Date
    @ObservationIgnored private let onCommandsChanged: @MainActor () -> Void
    private(set) var module: (any TinykastModule)?
    /// Entry ids the module cannot run right now: the launcher drops them, shortcuts still run.
    private(set) var unavailableCommands: Set<String> = []
    /// Returns true to claim a link from the add-on corner of the app's scheme.
    @ObservationIgnored private(set) var openLink: (@MainActor (URL) -> Bool)?

    init(
        switchStore: TinykastSwitchStore, preferences: TinykastPreferences, feedback: TinykastFeedback,
        now: @escaping @MainActor () -> Date = { Date() }, onCommandsChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.switchStore = switchStore
        self.preferences = preferences
        self.feedback = feedback
        self.now = now
        self.onCommandsChanged = onCommandsChanged
    }

    func isEnabled(_ switchID: String) -> Bool { switchStore.isEnabled(switchID) }

    func module<M: TinykastModule>(_: M.Type) -> M? { module as? M }

    func setUnavailable(_ entryIDs: Set<String>) {
        guard entryIDs != unavailableCommands else { return }
        unavailableCommands = entryIDs
        onCommandsChanged()
    }

    func handleLinks(_ handler: (@MainActor (URL) -> Bool)?) { openLink = handler }

    func attach(_ module: any TinykastModule) { self.module = module }

    /// Called after the module stopped: everything it claimed goes with it.
    func detach() {
        module = nil
        unavailableCommands = []
        openLink = nil
    }
}
