import SwiftUI

/// The Tailnet pill on a presenter in its own slot, so it covers no message and no other pill.
@MainActor
final class TailnetPill: TailnetPillPresenting {
    static let resultDwell: TimeInterval = 5

    var cancel: @MainActor () -> Void = {}
    private let presenter: HUDPresenter

    init(presenter: HUDPresenter) { self.presenter = presenter }

    func show(_ content: TailnetPillContent) {
        let running = content.takesClicks
        presenter.show(TailnetPillView(content: content, cancel: cancel), dwells: !running, interactive: running)
    }

    func dismiss() { presenter.dismiss() }
}
