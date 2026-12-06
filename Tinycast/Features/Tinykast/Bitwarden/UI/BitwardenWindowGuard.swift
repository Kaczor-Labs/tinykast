import AppKit
import SwiftUI

/// Keeps the picker's window out of screen sharing and capture, set the moment the view joins it.
struct BitwardenWindowGuard: NSViewRepresentable {
    func makeNSView(context: Context) -> BitwardenWindowGuardView { BitwardenWindowGuardView() }

    func updateNSView(_ view: BitwardenWindowGuardView, context: Context) {}
}

/// Defence in depth only: a capture tool that ignores `sharingType` still sees the window.
final class BitwardenWindowGuardView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.sharingType = .none
    }
}
