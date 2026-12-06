import Foundation

/// The one owner of the add-on system: built by `AppCore` on first use, run by `start()`.
@MainActor
final class TinykastCore {
    let host: TinykastHost
    private weak var core: AppCore?
    private let domain: String

    init(core: AppCore, addons: [any TinykastAddon.Type] = TinykastRegistry.addons) {
        self.core = core
        domain = TinykastSwitchStore.suiteName(bundleID: Bundle.main.bundleIdentifier ?? "Tinykast")
        host = TinykastHost(
            addons: addons, defaults: UserDefaults(suiteName: domain) ?? .standard,
            feedback: TinykastFeedback(core: core), services: TinykastServices(core: core), tapHub: .live(),
            windows: TinykastWindowHooks(
                willOpen: { [weak core] in core?.activationPolicy.windowWillOpen() },
                didOpen: { [weak core] in core?.activationPolicy.windowDidOpen($0) },
                didClose: { [weak core] in core?.activationPolicy.windowDidClose($0) }),
            runTool: TinykastTool.live)
    }

    /// The main app's half: Settings' own process lists the add-ons and runs none.
    func start() {
        guard let core else { return }
        host.onLauncherCommandsChanged = { [weak core] commands in
            core?.appIndex.tinykastEntries = commands.map { AppEntry($0) }
        }
        core.hotKeys.onRunTinykastCommand = { [host] in host.press(entryID: $0) }
        host.start()
    }

    func stop() { host.stop() }

    /// False when the row is no add-on command, so the launcher runs it as its own.
    func launch(_ entry: AppEntry) -> Bool {
        guard TinykastCommand.owns(entryID: entry.id) else { return false }
        core?.paletteCoordinator.hidePalette(restoreFocus: true)
        host.press(entryID: entry.id)
        return true
    }

    func open(_ url: URL) -> Bool { host.open(url, scheme: AppURLScheme.current) }

    func focusExisting() -> Bool { host.focusExisting() }

    func prepareForTermination() async { await host.prepareForTermination() }

    /// A pane's toggle lands in Settings' process; this is how the main app's host hears of it.
    var sharedDomain: SharedStateMirror.Domain {
        .init(
            observe: { [host] in _ = (host.switchStore.stored, host.values.revision) },
            reload: { [host, domain] in
                _ = CFPreferencesAppSynchronize(domain as CFString)
                host.switchStore.reload()
                host.values.reload()
            },
            settle: { [domain] in _ = CFPreferencesAppSynchronize(domain as CFString) })
    }
}
