import Foundation

/// What the Downloads pill's buttons do; the module fills them in when it starts.
@MainActor
final class DownloadsPillActions {
    /// Longer than a message's, since a result carries a button to reach.
    static let resultDwell: TimeInterval = 5

    var cancel: @MainActor (DownloadsPillModel.Target) -> Void = { _ in }
    var reveal: @MainActor ([String]) -> Void = { _ in }
    var open: @MainActor () -> Void = {}
}
