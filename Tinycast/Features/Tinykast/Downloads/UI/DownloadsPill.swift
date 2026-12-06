import SwiftUI

/// The Downloads pill on a presenter of its own, so its progress never replaces another feature's message.
@MainActor
final class DownloadsPill: DownloadsPillPresenting {
    struct Actions {
        var cancel: @MainActor (DownloadsPillModel.Target) -> Void = { _ in }
        var reveal: @MainActor ([String]) -> Void = { _ in }
        var open: @MainActor () -> Void = {}
    }

    /// Longer than a message's, since a result carries a button to reach.
    static let resultDwell: TimeInterval = 5

    var actions = Actions()
    private let presenter: HUDPresenter

    init(presenter: HUDPresenter) { self.presenter = presenter }

    func show(_ content: DownloadsPillContent) {
        var dwells = false
        if case .result = content { dwells = true }
        presenter.show(DownloadsPillView(content: content, actions: actions), dwells: dwells, interactive: true)
    }

    func dismiss() { presenter.dismiss() }
}
