import Foundation

/// A copied secret's time on the clipboard: cleared at the user's deadline or on a lock, and only
/// while the board still holds it.
@MainActor
final class BitwardenClipboardLease {
    private let context: TinykastContext
    private let system: BitwardenSystem
    private var policy = ClipboardClearPolicy()
    private var timer: Task<Void, Never>?

    init(context: TinykastContext, system: BitwardenSystem) {
        self.context = context
        self.system = system
    }

    /// False when the board refused the write, so nothing was leased.
    func copy(_ text: String) -> Bool {
        let board = system.pasteboard()
        guard let changeCount = SecretPasteboard.copy(text, to: board, services: context.services) else { return false }
        timer?.cancel()
        timer = nil
        let seconds = ClipboardClearPolicy.seconds(stored: context.values.string(ClipboardClearPolicy.settingKey))
        if let deadline = policy.arm(changeCount: changeCount, now: system.now(), seconds: seconds) {
            let sleep = system.sleep
            timer = Task { [weak self] in
                do {
                    try await sleep(deadline)
                } catch {
                    return
                }
                self?.clear(force: false)
            }
        }
        return true
    }

    /// A lock ends the lease at once, whatever deadline it had.
    func end() {
        clear(force: true)
        timer?.cancel()
        timer = nil
    }

    /// A newer copy by any app is left alone.
    private func clear(force: Bool) {
        defer {
            if policy.armed == nil {
                timer?.cancel()
                timer = nil
            }
        }
        guard policy.armed != nil else { return }
        let board = system.pasteboard()
        guard policy.shouldClear(changeCount: board.changeCount, now: system.now(), force: force) else { return }
        context.services.prepareClipboardWrite()
        board.clearContents()
        context.services.didWriteClipboard(board.changeCount)
    }
}
