import Foundation

/// One add-on folder's whole declaration; the host wires every part of it.
@MainActor
protocol TinykastAddon: Sendable {
    static var section: TinykastSection { get }
    static var switches: [TinykastSwitch] { get }
    static var commands: [TinykastCommand] { get }
    static var settings: [TinykastSettingsRow] { get }
    /// What a Settings search matches to the add-ons pane for this add-on.
    nonisolated static var searchKeywords: [String] { get }
    /// The switch that must be on for the add-on to take a link or file opened with the app; nil for any other.
    static func claim(_ url: URL) -> String?
    /// Built when any of the add-on's switches turns on, stopped when the last goes off.
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)?
    /// Runs once when the host starts, switches on or off: for state macOS keeps for the add-on.
    static func hostStarted(_ context: TinykastContext)
}

extension TinykastAddon {
    static var commands: [TinykastCommand] { [] }
    static var settings: [TinykastSettingsRow] { [] }
    nonisolated static var searchKeywords: [String] { [] }
    static func claim(_ url: URL) -> String? { nil }
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { nil }
    static func hostStarted(_ context: TinykastContext) {}
}
