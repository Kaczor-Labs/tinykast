import AppKit
import SwiftUI

/// A pill as its add-on sees it; a suite records what would be shown.
@MainActor
protocol TinykastPillPresenting<Content>: AnyObject {
    associatedtype Content
    func show(_ content: Content)
    func dismiss()
}

/// What one pill draws for one content: its view, whether it fades on its own, whether it takes clicks.
struct TinykastPillFace {
    let view: AnyView
    var dwells = false
    var interactive = false
}

/// The rows above the app's message pill: a showing pill holds the lowest free row, so no pill covers
/// a message or another pill, and the row is free again as soon as its pill goes.
@MainActor
final class TinykastHUDStack {
    static let rowHeight: CGFloat = 52

    private let makePresenter: @MainActor (_ inset: CGFloat) -> HUDPresenter
    private var taken: Set<Int> = []

    init(makePresenter: @escaping @MainActor (_ inset: CGFloat) -> HUDPresenter) {
        self.makePresenter = makePresenter
    }

    static func inset(row: Int) -> CGFloat { Theme.Size.hudEdgeOffset + rowHeight * CGFloat(row) }

    var takenRows: Set<Int> { taken }

    /// A pill that fades `dwell` seconds after a content whose face dwells.
    func pill<Content>(
        dwell: TimeInterval, render: @escaping @MainActor (Content) -> TinykastPillFace
    ) -> TinykastHUDPill<Content> {
        TinykastHUDPill(stack: self, dwell: dwell, render: render)
    }

    fileprivate func take() -> (row: Int, presenter: HUDPresenter) {
        let row = (1...).first { !taken.contains($0) } ?? 1
        taken.insert(row)
        return (row, makePresenter(Self.inset(row: row)))
    }

    fileprivate func free(_ row: Int) { taken.remove(row) }

    /// Keeps `presenter` until its panel faded out, then lets it go: the fade holds its panel weakly.
    static func retire(_ presenter: HUDPresenter) {
        presenter.dismiss()
        guard presenter.isShowing else { return }
        _ = TinykastRetirement(holding: presenter) { !presenter.isShowing }
    }
}

/// One add-on's pill: a row and a presenter exist only from its `show` until it is dismissed.
@MainActor
final class TinykastHUDPill<Content>: TinykastPillPresenting {
    private weak var stack: TinykastHUDStack?
    private let dwell: TimeInterval
    private let render: @MainActor (Content) -> TinykastPillFace
    private var held: (row: Int, presenter: HUDPresenter)?
    private var expiry: Task<Void, Never>?

    fileprivate init(
        stack: TinykastHUDStack, dwell: TimeInterval, render: @escaping @MainActor (Content) -> TinykastPillFace
    ) {
        self.stack = stack
        self.dwell = dwell
        self.render = render
    }

    var row: Int? { held?.row }

    func show(_ content: Content) {
        expiry?.cancel()
        expiry = nil
        guard let held = held ?? stack?.take() else { return }
        self.held = held
        let face = render(content)
        held.presenter.show(face.view, dwells: false, interactive: face.interactive)
        guard face.dwells else { return }
        expiry = Task { [weak self, dwell] in
            try? await Task.sleep(for: .seconds(dwell))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }

    func dismiss() {
        expiry?.cancel()
        expiry = nil
        guard let held else { return }
        self.held = nil
        stack?.free(held.row)
        TinykastHUDStack.retire(held.presenter)
    }
}

/// Holds a fading presenter until its panel is gone, or until `bound` for a fade nobody reports.
@MainActor
final class TinykastRetirement {
    static let bound = Duration.seconds(1)

    private var held: AnyObject?
    private var token: (any NSObjectProtocol)?
    private(set) var expiry: Task<Void, Never>?

    init(
        holding: AnyObject, sleep: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: bound) },
        isGone: @escaping @MainActor () -> Bool
    ) {
        held = holding
        token = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { [self] _ in
            MainActor.assumeIsolated { if isGone() { finish() } }
        }
        expiry = Task { [self] in
            try? await sleep()
            finish()
        }
    }

    var isHolding: Bool { held != nil }

    private func finish() {
        guard held != nil else { return }
        held = nil
        if let token { NotificationCenter.default.removeObserver(token) }
        token = nil
        expiry?.cancel()
    }
}
