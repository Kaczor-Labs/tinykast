import AppKit
import Observation

/// One open picker: the state the view draws, and the single answer it ends with.
@MainActor
@Observable
final class TailnetPickerSession {
    private(set) var state: TailnetPickerState
    let fileCount: Int
    @ObservationIgnored fileprivate var done: (@MainActor (TailnetPeer?) -> Void)?

    init(peers: [TailnetPeer], fileCount: Int, done: (@MainActor (TailnetPeer?) -> Void)? = nil) {
        state = TailnetPickerState(peers: peers)
        self.fileCount = fileCount
        self.done = done
    }

    func handle(_ key: TailnetPickerState.Key) { apply(state.handle(key)) }

    func click(_ id: TailnetPeer.ID) { apply(state.pick(id)) }

    /// Answers once; a second end, such as the window closing after a pick, changes nothing.
    func finish(_ peer: TailnetPeer?) {
        guard let done else { return }
        self.done = nil
        done(peer)
    }

    private func apply(_ outcome: TailnetPickerState.Outcome) {
        switch outcome {
        case .open: break
        case .picked(let peer): finish(peer)
        case .cancelled: finish(nil)
        }
    }
}

/// The add-on's own device picker: a small window with arrow keys, Return, Escape and a list.
@MainActor
final class TailnetPicker {
    typealias MakeWindow = @MainActor (_ title: String, _ size: CGSize, _ autosaveName: String) -> AppWindowController

    static let size = CGSize(width: 380, height: 340)

    private let show: (@MainActor (TailnetPickerSession) -> Void)?
    private let hide: @MainActor () -> Void
    private var session: TailnetPickerSession?

    /// `show` puts a session on screen and `hide` takes it off; nil `show` means no window.
    init(show: (@MainActor (TailnetPickerSession) -> Void)?, hide: @escaping @MainActor () -> Void = {}) {
        self.show = show
        self.hide = hide
    }

    convenience init(makeWindow: MakeWindow?) {
        guard let makeWindow else {
            self.init(show: nil)
            return
        }
        let window = TailnetPickerWindow(make: makeWindow)
        self.init(show: { window.show($0) }, hide: { window.hide() })
    }

    /// Nil when the picker was closed, its task was cancelled, or no app provides a window.
    func pick(from peers: [TailnetPeer], fileCount: Int) async -> TailnetPeer? {
        close()
        guard let show, !Task.isCancelled else { return nil }
        let session = TailnetPickerSession(peers: peers, fileCount: fileCount)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                session.done = { [weak self] peer in
                    continuation.resume(returning: peer)
                    self?.session = nil
                    self?.hide()
                }
                self.session = session
                show(session)
            }
        } onCancel: {
            // Ends its own session only, so a cancel that lands late never closes a newer picker.
            Task { @MainActor in session.finish(nil) }
        }
    }

    func close() { session?.finish(nil) }
}

/// The picker's window, built when a picker first opens.
@MainActor
private final class TailnetPickerWindow {
    private let make: TailnetPicker.MakeWindow
    private var controller: AppWindowController?

    init(make: @escaping TailnetPicker.MakeWindow) { self.make = make }

    func show(_ session: TailnetPickerSession) {
        let controller = controller ?? make(
            String(localized: "Send to Device", table: "Tinykast"), TailnetPicker.size, "TinykastTailnetPicker")
        self.controller = controller
        controller.show { TailnetPickerView(session: session) }
    }

    func hide() { controller?.close() }
}

/// Takes the picker window's key-downs as first responder, and hears the window close.
final class TailnetPickerKeyView: NSView {
    private let session: TailnetPickerSession
    private var closing: NotificationToken?

    init(session: TailnetPickerSession) {
        self.session = session
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        closing = nil
        guard let window else { return }
        window.makeFirstResponder(self)
        let center = NotificationCenter.default
        let token = center.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.session.finish(nil) }
        }
        closing = NotificationToken(token, center: center)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control]),
              let key = TailnetPickerState.Key(keyCode: event.keyCode, characters: event.characters)
        else { return super.keyDown(with: event) }
        session.handle(key)
    }
}
