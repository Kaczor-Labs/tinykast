import AppKit
import Observation

/// One open picker: the state the view draws, and the single answer it ends with.
@MainActor
@Observable
final class TailnetPickerSession {
    private(set) var state: TailnetPickerState
    let fileCount: Int
    @ObservationIgnored private var done: (@MainActor (TailnetPeer?) -> Void)?

    init(peers: [TailnetPeer], fileCount: Int, done: @escaping @MainActor (TailnetPeer?) -> Void) {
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
    static let size = CGSize(width: 380, height: 340)

    private let makeWindow: (@MainActor (_ title: String, _ size: CGSize, _ autosaveName: String) -> AppWindowController)?
    private var window: AppWindowController?
    private var session: TailnetPickerSession?

    init(makeWindow: (@MainActor (String, CGSize, String) -> AppWindowController)?) {
        self.makeWindow = makeWindow
    }

    /// Nil when the picker was closed, or where no app provides a window.
    func pick(from peers: [TailnetPeer], fileCount: Int) async -> TailnetPeer? {
        close()
        guard let makeWindow else { return nil }
        let window = window ?? makeWindow(
            String(localized: "Send to Device", table: "Tinykast"), Self.size, "TinykastTailnetPicker")
        self.window = window
        return await withCheckedContinuation { continuation in
            let session = TailnetPickerSession(peers: peers, fileCount: fileCount) { [weak self] peer in
                continuation.resume(returning: peer)
                self?.session = nil
                self?.window?.close()
            }
            self.session = session
            window.show { TailnetPickerView(session: session) }
        }
    }

    func close() { session?.finish(nil) }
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
