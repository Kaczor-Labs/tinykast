import SwiftUI

/// The Tailnet pill on a presenter in its own slot, so it covers no message and no other pill.
@MainActor
final class TailnetPill: TailnetPillPresenting {
    static let resultDwell: TimeInterval = 5

    var cancel: @MainActor () -> Void = {}
    var reveal: @MainActor ([URL]) -> Void = { _ in }
    var open: @MainActor (URL) -> Void = { _ in }
    private let presenter: HUDPresenter

    init(presenter: HUDPresenter) { self.presenter = presenter }

    func show(_ content: TailnetPillContent) {
        let view = TailnetPillView(
            content: content, cancel: cancel,
            reveal: { [weak self] in
                self?.reveal($0)
                self?.dismiss()
            },
            open: { [weak self] in
                self?.open($0)
                self?.dismiss()
            })
        presenter.show(view, dwells: !content.isRunning, interactive: content.takesClicks)
    }

    func dismiss() { presenter.dismiss() }
}
