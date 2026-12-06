import Foundation

/// Screen Recording access as the commands see it: macOS prompts once, so the ask is remembered.
struct CapturePermission: Equatable, Sendable {
    enum Step: Equatable, Sendable {
        case proceed
        /// Raise the system prompt; this is the only time it can appear.
        case request
        /// The prompt is spent: offer System Settings in our own dialog.
        case explain
        /// The system prompt is on screen now, so nothing of ours goes on top of it.
        case wait
    }

    private(set) var requested: Bool

    mutating func check(granted: Bool) -> Step {
        if granted { return .proceed }
        guard !requested else { return .explain }
        requested = true
        return .request
    }

    func afterRequest(granted: Bool) -> Step { granted ? .proceed : .wait }

    /// What still works without the grant: a colour through the system sampler.
    static func worksWithoutAccess(_ tool: CaptureTool) -> Bool { tool == .color }
}
