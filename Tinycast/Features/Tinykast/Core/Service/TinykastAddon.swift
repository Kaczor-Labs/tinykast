import Foundation

/// One add-on folder's whole declaration; the host wires every part of it.
@MainActor
protocol TinykastAddon: Sendable {
    /// Heads the add-on's section in Settings.
    static var title: String { get }
    static var switches: [TinykastSwitch] { get }
    static var commands: [TinykastCommand] { get }
    static var settings: [TinykastSettingsRow] { get }
    /// Built when any of the add-on's switches turns on, stopped when the last goes off.
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)?
}

extension TinykastAddon {
    static var commands: [TinykastCommand] { [] }
    static var settings: [TinykastSettingsRow] { [] }
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { nil }
}
