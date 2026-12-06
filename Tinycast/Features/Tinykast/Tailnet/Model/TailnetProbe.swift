import Foundation

/// Which Tailscale this Mac has for receiving, decided in a fixed order from injected facts.
enum TailnetProbe: Sendable, Equatable {
    /// No `tailscale` CLI, so nothing can run.
    case unavailable
    /// The open source daemon answers on its socket and keeps an inbox to collect.
    case inbox
    /// Tailscale's own app saves received files by itself.
    case inert
    case notRunning

    /// The socket is asked before the app, so a Mac with both uses the inbox while the daemon runs.
    static func resolve(
        hasCLI: Bool, socketConnects: @Sendable () -> Bool, hasApp: @Sendable () async -> Bool,
        statusAnswers: @Sendable () async -> Bool
    ) async -> TailnetProbe {
        guard hasCLI else { return .unavailable }
        if socketConnects() { return .inbox }
        if await hasApp(), await statusAnswers() { return .inert }
        return .notRunning
    }
}
