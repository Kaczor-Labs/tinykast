import AppKit
import SwiftUI

/// Keeps the picker's window out of screen sharing and capture, set the moment the view joins it.
struct BitwardenWindowGuard: NSViewRepresentable {
    var onClose: @MainActor () -> Void = {}

    func makeNSView(context: Context) -> BitwardenWindowGuardView {
        let view = BitwardenWindowGuardView()
        view.onClose = onClose
        return view
    }

    func updateNSView(_ view: BitwardenWindowGuardView, context: Context) { view.onClose = onClose }
}

/// Defence in depth only: a capture tool that ignores `sharingType` still sees the window.
final class BitwardenWindowGuardView: NSView {
    /// Runs as the window closes, so the module drops the code it showed.
    var onClose: @MainActor () -> Void = {}
    private var closing: NotificationToken?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil, closing != nil {
            closing = nil
            return onClose()
        }
        window?.sharingType = .none
        closing = window.map { window in
            let token = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: window, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.onClose() }
            }
            return NotificationToken(token, center: .default)
        }
    }
}
