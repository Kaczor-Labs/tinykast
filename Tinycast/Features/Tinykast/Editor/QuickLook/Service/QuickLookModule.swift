import Foundation

/// Runs nothing of its own: turning the switch on or off changes one election in macOS.
@MainActor
final class QuickLookModule: TinykastModule {
    private let context: TinykastContext
    private(set) var pending: Task<Void, Never>?

    init(context: TinykastContext) {
        self.context = context
    }

    func start() { elect() }

    /// A quit leaves the switch on, and then the preview keeps working with the app closed.
    func stop(reason: TinykastStopReason) { elect() }

    private func elect() {
        pending = QuickLookAddon.election(context).apply(
            isOn: context.isEnabled(QuickLookAddon.switchID), after: pending)
    }
}
