import Foundation
import Observation

/// Claims the default torrent app once per Torrents switch-on and hands it back at switch-off.
@MainActor
@Observable
final class TorrentDefaultHandler {
    /// Launch Services as the handler sees it; suites hand in a fake, never the real defaults.
    struct System {
        var own: String
        var holder: @MainActor (TorrentDefaultKind) -> TorrentDefaultPolicy.Holder
        var setDefault: @MainActor (_ app: String, _ kind: TorrentDefaultKind) async -> (any Error)?
        var hasAria2c: @MainActor () async -> Bool
        var name: @MainActor (_ app: String) -> String?
    }

    nonisolated static let recordKey = "downloads.torrentDefaultApps"
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let system: System
    @ObservationIgnored private let report: @MainActor (String) -> Void
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var busy = false
    /// The last change, so a suite can wait for it.
    @ObservationIgnored private(set) var change: Task<Void, Never>?
    /// Bumped after each change, so a reader sees the new default.
    private var revision = 0

    init(defaults: UserDefaults, system: System, report: @escaping @MainActor (String) -> Void) {
        self.defaults = defaults
        self.system = system
        self.report = report
    }

    /// The switch as it is now; a hand-back still finishes after the module that asked has stopped.
    func follow(enabled: Bool) {
        wanted = enabled
        apply()
    }

    /// The apps that open magnet links and `.torrent` files now, each named once.
    var defaultAppNames: [String] {
        _ = revision
        var names: [String] = []
        for kind in TorrentDefaultKind.allCases {
            guard let app = system.holder(kind).current else { continue }
            let name = system.name(app) ?? app
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    private var record: TorrentDefaultPolicy.Record? {
        get {
            (defaults.dictionary(forKey: Self.recordKey) as? [String: String]).map { saved in
                Dictionary(uniqueKeysWithValues: saved.compactMap { key, app in
                    TorrentDefaultKind(rawValue: key).map { ($0, app) }
                })
            }
        }
        set {
            guard let newValue else { return defaults.removeObject(forKey: Self.recordKey) }
            defaults.set(
                Dictionary(uniqueKeysWithValues: newValue.map { ($0.key.rawValue, $0.value) }), forKey: Self.recordKey)
        }
    }

    /// One change at a time; the switch is reread after each wait, so quick toggles end on the last.
    private func apply() {
        guard !busy else { return }
        let enabled = wanted
        let holders = Dictionary(uniqueKeysWithValues: TorrentDefaultKind.allCases.map { ($0, system.holder($0)) })
        let step = TorrentDefaultPolicy.step(
            enabled: enabled, hasAria2c: true, own: system.own, holders: holders, record: record)
        guard step != .none else { return }
        busy = true
        change = Task {
            // Only a claim needs aria2c, so the login shell is never asked for a switch that is off.
            if case .claim = step, await !system.hasAria2c() {
                busy = false
                return
            }
            await run(step)
            busy = false
            revision += 1
            if wanted != enabled { apply() }
        }
    }

    private func run(_ step: TorrentDefaultPolicy.Step) async {
        switch step {
        case .none:
            return
        case .claim(let previous):
            record = previous
            var refused = false
            for kind in TorrentDefaultKind.allCases where previous[kind] != nil {
                if await system.setDefault(system.own, kind) != nil { refused = true }
            }
            if refused {
                report(String(localized: "Could not become the default torrent app.", table: "Tinykast"))
            }
        case .handBack(let targets):
            for kind in TorrentDefaultKind.allCases {
                if let app = targets[kind] { _ = await system.setDefault(app, kind) }
            }
            record = nil
        }
    }
}
