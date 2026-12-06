import Foundation
import Observation

/// The only door from an add-on to the app: one per add-on, owned by the host.
@MainActor
@Observable
final class TinykastContext {
    let switchStore: TinykastSwitchStore
    let values: TinykastValueStore
    let feedback: TinykastFeedback
    let services: TinykastServices
    let windows: TinykastWindowHooks
    let runTool: TinykastToolRunner
    let now: @MainActor () -> Date
    @ObservationIgnored private let hub: TinykastTapHub
    @ObservationIgnored private let onTapsChanged: @MainActor () -> Void
    @ObservationIgnored private let onCommandsChanged: @MainActor () -> Void
    @ObservationIgnored private(set) var wantedTaps: [(token: UUID, tap: TinykastTap)] = []
    private(set) var module: (any TinykastModule)?
    /// Entry ids the module cannot run right now: the launcher drops them, shortcuts still run.
    private(set) var unavailableCommands: Set<String> = []
    /// Returns true to claim a link from the add-on corner of the app's scheme.
    @ObservationIgnored private(set) var openLink: (@MainActor (URL) -> Bool)?
    /// Returns true to take a link or file the add-on declared through `switchID(opening:)`.
    @ObservationIgnored private(set) var openURL: (@MainActor (URL) -> Bool)?
    /// Returns true to claim files the system asked the app to open.
    @ObservationIgnored private(set) var openFiles: (@MainActor ([URL]) -> Bool)?
    /// Returns true when the add-on raised a window of its own instead of the palette.
    @ObservationIgnored private(set) var focusExisting: (@MainActor () -> Bool)?
    /// Awaited before the app quits; it may save, and it can no longer stop the quit.
    @ObservationIgnored private(set) var terminate: (@MainActor () async -> Void)?

    init(
        switchStore: TinykastSwitchStore, values: TinykastValueStore, feedback: TinykastFeedback,
        services: TinykastServices = TinykastServices(), hub: TinykastTapHub,
        windows: TinykastWindowHooks = TinykastWindowHooks(),
        runTool: @escaping TinykastToolRunner = TinykastTool.none, now: @escaping @MainActor () -> Date,
        onTapsChanged: @escaping @MainActor () -> Void, onCommandsChanged: @escaping @MainActor () -> Void
    ) {
        self.switchStore = switchStore
        self.values = values
        self.hub = hub
        self.onTapsChanged = onTapsChanged
        self.feedback = feedback
        self.services = services
        self.windows = windows
        self.runTool = runTool
        self.now = now
        self.onCommandsChanged = onCommandsChanged
    }

    func isEnabled(_ switchID: String) -> Bool { switchStore.isEnabled(switchID) }

    var isAccessibilityTrusted: Bool { hub.isTrusted }

    /// The shared tap is installed and enabled; observable, so a module can follow it.
    var isTapLive: Bool { hub.isLive }

    /// Installed while the tap's switch is enabled and the module runs; the token removes it.
    @discardableResult
    func subscribe(_ tap: TinykastTap) -> UUID {
        let token = UUID()
        wantedTaps.append((token, tap))
        onTapsChanged()
        return token
    }

    func unsubscribe(_ token: UUID) {
        guard let index = wantedTaps.firstIndex(where: { $0.token == token }) else { return }
        wantedTaps.remove(at: index)
        onTapsChanged()
    }

    func module<M: TinykastModule>(_: M.Type) -> M? { module as? M }

    func setUnavailable(_ entryIDs: Set<String>) {
        guard entryIDs != unavailableCommands else { return }
        unavailableCommands = entryIDs
        onCommandsChanged()
    }

    func handleLinks(_ handler: (@MainActor (URL) -> Bool)?) { openLink = handler }

    func handleOpenURL(_ handler: (@MainActor (URL) -> Bool)?) { openURL = handler }

    func handleFiles(_ handler: (@MainActor ([URL]) -> Bool)?) { openFiles = handler }

    func onFocusExisting(_ handler: (@MainActor () -> Bool)?) { focusExisting = handler }

    func onTermination(_ handler: (@MainActor () async -> Void)?) { terminate = handler }

    func attach(_ module: any TinykastModule) { self.module = module }

    /// Called after the module stopped: everything it claimed goes with it.
    func detach() {
        module = nil
        wantedTaps.removeAll()
        unavailableCommands = []
        openLink = nil
        openURL = nil
        openFiles = nil
        focusExisting = nil
        terminate = nil
    }
}
