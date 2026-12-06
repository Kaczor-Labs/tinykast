import AppKit

/// The vault's own window, built when it first opens and closed by every lock.
@MainActor
final class BitwardenPicker {
    typealias MakeWindow = @MainActor (_ title: String, _ size: CGSize, _ autosaveName: String) -> AppWindowController

    static let size = CGSize(width: 460, height: 420)

    private let make: MakeWindow
    private weak var module: BitwardenModule?
    private var controller: AppWindowController?

    init(module: BitwardenModule, makeWindow: @escaping MakeWindow) {
        self.module = module
        make = makeWindow
    }

    func show() {
        guard let module else { return }
        let controller = controller ?? make(
            String(localized: "Bitwarden", table: "Tinykast"), Self.size, "TinykastBitwardenPicker")
        self.controller = controller
        controller.show { BitwardenPickerView(module: module) }
    }

    func close() { controller?.close() }
}
