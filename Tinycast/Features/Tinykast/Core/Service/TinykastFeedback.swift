import Foundation

/// The app's own HUD and dialogs, inert where no app runs, as in a suite.
@MainActor
struct TinykastFeedback {
    var message: @MainActor (String, DialogTone) -> Void = { _, _ in }
    /// The HUD pill with a spinner, up until `endProgress` or the next message.
    var progress: @MainActor (String, (() -> Void)?) -> Void = { _, _ in }
    var endProgress: @MainActor () -> Void = {}
    var confirm: @MainActor (_ title: String, _ message: String?, _ confirmTitle: String) async -> Bool =
        { _, _, _ in false }
    /// A question with several answers; the last option cancels, and nil is no answer at all.
    var choose: @MainActor (_ title: String, _ message: String?, _ options: [String]) async -> Int? =
        { _, _, _ in nil }
    var reportFailure: @MainActor (_ title: String, _ message: String, _ symbol: String) async -> Void =
        { _, _, _ in }
}
