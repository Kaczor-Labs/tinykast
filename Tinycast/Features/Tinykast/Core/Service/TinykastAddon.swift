import Foundation

/// One add-on folder's whole declaration; the host wires every part of it.
@MainActor
protocol TinykastAddon: Sendable {
    /// Heads the add-on's section in Settings.
    static var title: String { get }
    static var switches: [TinykastSwitch] { get }
    static var commands: [TinykastCommand] { get }
    static var settings: [TinykastSettingsRow] { get }
    /// The switch that must be on for the add-on to take a link or file opened with the app; nil for any other.
    static func switchID(opening url: URL) -> String?
    /// Built when any of the add-on's switches turns on, stopped when the last goes off.
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)?
    /// Runs once when the host starts, switches on or off: for state macOS keeps for the add-on.
    static func hostStarted(_ context: TinykastContext)
}

extension TinykastAddon {
    static var commands: [TinykastCommand] { [] }
    static var settings: [TinykastSettingsRow] { [] }
    static func switchID(opening url: URL) -> String? { nil }
    static func makeModule(_ context: TinykastContext) -> (any TinykastModule)? { nil }
    static func hostStarted(_ context: TinykastContext) {}
}
