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
    /// The same question with a destructive confirm button, for an answer that loses work.
    var confirmDestructive: @MainActor (_ title: String, _ message: String?, _ confirmTitle: String) async -> Bool =
        { _, _, _ in false }
    var reportFailure: @MainActor (_ title: String, _ message: String, _ symbol: String) async -> Void =
        { _, _, _ in }
    /// One line of text from the user; nil when the dialog was dismissed.
    var ask: @MainActor (_ title: String, _ confirmTitle: String) async -> String? = { _, _ in nil }
    /// The index of the option picked; nil when the dialog was dismissed.
    var choose: @MainActor (_ title: String, _ message: String?, _ options: [String]) async -> Int? =
        { _, _, _ in nil }
}
